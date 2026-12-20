"""Run as root on Linux: python3 pack_set.py KIT STOCK_SLOT_A NEW_OUTPUT.
Requires python3-pyelftools, erofs-utils, kmod, lz4, llvm-strip. No signing or flashing.
"""
import hashlib
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile

from elftools.elf.elffile import ELFFile
import vendor_boot


def key(name):
    return Path(name).name.removesuffix('.ko').replace('-', '_')


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def lines(path, values):
    path.write_text(''.join(f'{v}\n' for v in values))


def inspect(path, release):
    with path.open('rb') as f:
        elf = ELFFile(f)
        if elf['e_machine'] != 'EM_AARCH64':
            raise ValueError(path)
        info = elf.get_section_by_name('.modinfo').data().split(b'\0')
        if not any(x.startswith(b'vermagic=' + release.encode() + b' ') for x in info):
            raise ValueError(f'Wrong kernel: {path}')
        names = elf.get_section_by_name('__version_ext_names')
        if names is not None:
            symbols = names.data().rstrip(b'\0').split(b'\0')
            crcs = elf.get_section_by_name('__version_ext_crcs').data()
            imports = dict(zip(symbols, struct.unpack(f'<{len(symbols)}I', crcs), strict=True))
        else:
            data = elf.get_section_by_name('__versions').data()
            imports = {s.rstrip(b'\0'): c for c, s in struct.iter_unpack('<Q56s', data)}
        if b'module_layout' not in imports:
            raise ValueError(f'Missing module_layout: {path}')
        exports = {}
        for s in elf.get_section_by_name('.symtab').iter_symbols():
            if s.name.startswith('__crc_') and isinstance(s['st_shndx'], int):
                section = elf.get_section(s['st_shndx'])
                exports[s.name[6:].encode()] = struct.unpack_from('<I', section.data(), s['st_value'])[0]
        return imports, exports


def erofs(root, stock, out):
    name = root.name
    contexts = root.parent / (name + '.fc')
    label = 'system_dlkm_file' if name == 'system_dlkm' else 'vendor_file'
    rules = [f'/{name}(/.*)? u:object_r:{label}:s0']
    if name == 'vendor_dlkm':
        rules.append('/vendor_dlkm/etc(/.*)? u:object_r:vendor_configs_file:s0')
    lines(contexts, rules)
    image = out / (name + '.img')
    run('mkfs.erofs', '-d0', '-T1230768000', '-zlz4hc,9', '--all-root', '--mount-point=/' + name,
        '--file-contexts=' + str(contexts), image, root)
    run('fsck.erofs', '--extract', image)
    if image.stat().st_size > stock.stat().st_size:
        raise ValueError(f'{name} exceeds stock partition')


def stage(kit, stock, out, tmp):
    release = (kit / 'kernel.release').read_text().strip()
    if not re.fullmatch(r'6\.18\.[\w.+-]+', release):
        raise ValueError(release)
    image = (kit / 'boot.img').read_bytes()
    if image[:8] != b'ANDROID!' or b'Linux version ' + release.encode() + b' ' not in image[4096:]:
        raise ValueError('Kernel release mismatch')
    kernel = {s: int(c, 16) for c, s, obj, *_ in (l.split() for l in (kit / 'Module.symvers').read_bytes().splitlines()) if obj == b'vmlinux'}
    builtin = {key(n) for n in (kit / 'modules.builtin').read_text().splitlines()}
    base = tmp / 'depmod'
    tree = base / 'lib/modules' / release
    tree.mkdir(parents=True)
    shutil.copy(kit / 'modules.builtin', tree)
    paths, modules, providers = {}, {}, {}
    duplicates = []
    # Prefer final WALT/vendor outputs over intermediate SoC objects.
    roots = kit / 'modules/out'
    dirs = [roots / d for d in ('dada', 'waltmods', 'vendormods')]
    dirs += sorted(d for d in roots.glob('*mods') if d not in dirs)
    # Qualcomm clients import the SoC QMI ABI, not the generic GKI variant.
    dirs += [kit / 'modules/src/soc', roots / 'gki-staging']
    strip = shutil.which('llvm-strip') or shutil.which('llvm-strip-18')
    for directory in dirs:
        for f in sorted(directory.rglob('*.ko')):
            n = key(f.name)
            # Xiaomi MCA and SIA provide these exports. Do not ship two charger or PA stacks.
            if n in builtin or n in {'oplus_chg_v2', 'oplus_audio_sipa', 'oplus_audio_sipa_tuning'}:
                continue
            if n in paths:
                duplicates.append(f'{n}\t{paths[n]}\t{f}')
                continue
            dest = tree / f.name
            with f.open('rb') as stream:
                stream.seek(-28, 2)
                signed = stream.read().endswith(b'~Module signature appended~\n')
            if signed:
                shutil.copyfile(f, dest)
            else:
                run(strip, '--strip-debug', '-o', dest, f)
            paths[n] = dest
            imports, exports = inspect(dest, release)
            modules[n] = imports
            for sym, crc in exports.items():
                providers.setdefault(sym, []).append((n, crc))
    lines(out / 'duplicates.tsv', duplicates)
    deps = {n: [] for n in modules}
    errors = {}
    for n, symbols in modules.items():
        for sym, crc in symbols.items():
            if kernel.get(sym) == crc:
                continue
            candidates = [p for p, c in providers.get(sym, []) if c == crc]
            if len(candidates) != 1 or sym in kernel:
                errors.setdefault(n, []).append(f'{sym.decode()}:{crc:08x}')
            elif candidates[0] not in deps[n]:
                deps[n].append(candidates[0])
    lines(out / 'crc-errors.tsv', (f'{n}\t{",".join(v)}' for n, v in errors.items()))
    def order(roots):
        result, active = {}, set()
        def visit(n):
            if n in result or n in builtin:
                return
            if n in active:
                raise ValueError('Circular dependency: ' + n)
            active.add(n)
            for dep in deps[n]:
                visit(dep)
            active.remove(n)
            result[n] = None
        for n in roots:
            visit(n)
        return list(result)
    loads = {}
    for name in ('vendor_boot', 'recovery', 'system_dlkm', 'vendor_dlkm'):
        raw = (stock / (name + '.modules.load')).read_text().splitlines()
        requested = [key(l) for l in raw if l and not l.startswith('#')]
        missing = [n for n in requested if n not in paths and n not in builtin]
        lines(out / (name + '.missing'), missing)
        selected = order(n for n in requested if n in paths)
        lines(out / (name + '.invalid'), (n for n in selected if n in errors))
        loads[name] = selected
        print(name, 'closure', len(selected), 'missing', len(missing))
    selected = set().union(*loads.values())
    for sym, owners in providers.items():
        used = [n for n, _ in owners if n in selected]
        if len(used) > 1 or (used and sym in kernel):
            raise ValueError(f'Duplicate active export {sym}: {used}')
    if errors.keys() & selected:
        raise ValueError('Selected module ABI unresolved; see crc-errors.tsv')
    for n in ('ufs_qcom', 'phy_qcom_ufs', 'phy_qcom_ufs_qmp_v4_sun'):
        if n not in loads['vendor_boot'] and n not in builtin:
            raise ValueError('Missing first-stage UFS driver: ' + n)
    lines(tree / 'modules.order', (p.name for p in paths.values()))
    run('depmod', '-b', base, release)
    def populate(folder, names, prefix):
        folder.mkdir(parents=True)
        members = set(names)
        for n in names:
            os.link(paths[n], folder / paths[n].name)
        lines(folder / 'modules.load', (paths[n].name for n in names))
        def path(n):
            return prefix + paths[n].name
        lines(folder / 'modules.dep', (path(n) + ': ' + ' '.join(path(d) for d in reversed(order(deps[n]))) for n in names))
        for file in ('modules.alias', 'modules.softdep'):
            data = (tree / file).read_text().splitlines()
            lines(folder / file, (l for l in data if l.startswith(('alias ', 'softdep ')) and key(l.split()[2 if file == 'modules.alias' else 1]) in members))
    ram = tmp / 'ram'
    populate(ram, list(dict.fromkeys(loads['vendor_boot'] + loads['recovery'])), '/lib/modules/')
    for kind, filename in [('vendor_boot','modules.load'), ('recovery','modules.load.recovery')]:
        lines(ram / filename, (paths[n].name for n in loads[kind]))
    vendor_boot.pack(stock / 'vendor_boot_a.img', ram, out / 'vendor_boot.img')
    for part in ('vendor_dlkm', 'system_dlkm'):
        original = stock / (part + '_a.img')
        root = tmp / part
        run('fsck.erofs', '--extract=' + str(root), original)
        lib = root / 'lib/modules'
        block = lib / 'modules.blocklist'
        blocklist = block.read_bytes() if block.exists() else None
        shutil.rmtree(lib)
        if part == 'system_dlkm':
            flat = root / 'flatten/lib/modules'
            shutil.rmtree(flat)
            populate(flat, loads[part], '/system/lib/modules/')
            versioned = lib / release
            populate(versioned, loads[part], '')
            shutil.copy(kit / 'modules.builtin', versioned)
            shutil.copy(versioned / 'modules.load', versioned / 'modules.order')
            run('depmod', '-b', root, release)
        else:
            populate(lib, loads[part], '/vendor/lib/modules/')
            if blocklist is not None:
                block.write_bytes(blocklist)
        erofs(root, original, out)
    shutil.copyfile(kit / 'boot.img', out / 'boot.img')
    lines(out / 'SHA256SUMS', (hashlib.sha256(f.read_bytes()).hexdigest() + '  ' + f.name for f in sorted(out.glob('*.img'))))


if __name__ == '__main__':
    kit, stock, out = map(lambda p: Path(p).resolve(), sys.argv[1:])
    for directory in (kit, stock):
        run('sha256sum', '-c', '--quiet', 'SHA256SUMS', cwd=directory)
    out.mkdir()
    with tempfile.TemporaryDirectory() as tmp:
        stage(kit, stock, out, Path(tmp))
