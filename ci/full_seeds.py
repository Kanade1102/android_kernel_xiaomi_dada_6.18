"""Exchange only this run's ccache records and unchanged vendor-input hashes."""
import argparse
import hashlib
import json
import re
import shutil
import tarfile
from pathlib import Path

PARTS = ('net', 'fs', 'io', 'base', 'mem', 'arch', 'devices', 'platform')
TREES = ('mods8750', 'mods8850')
VENDOR_SHARDS = ('0', '1', '2', '3')
# The first two key characters are hex. Later ccache v4 characters use base32.
RECORD = re.compile(r'[0-9a-f]/(?:[0-9a-z]/){1,7}[0-9a-z]+[MR]')


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def sha(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def read_keys(path):
    lines = path.read_text(encoding='ascii').splitlines()
    require(all(re.fullmatch('[0-9a-f]{64}', x) for x in lines), f'invalid index {path}')
    return set(lines)


def stamp(args, name, identity, data):
    return {'name': name, 'source': args.source_sha, 'identity': identity, 'sha256': sha(data)}


def pack(args):
    args.out.mkdir(parents=True, exist_ok=True)
    if args.cmd in ('pack-gki', 'pack-vcc'):
        name = ('gki-' + args.part) if args.cmd == 'pack-gki' else ('vcc-' + args.shard)
        identity = args.digest
        data = args.out / 'cache.tar'
        results = 0
        with tarfile.open(data, 'w') as archive:
            for f in args.ccache_dir.rglob('*'):
                rel = f.relative_to(args.ccache_dir).as_posix()
                if RECORD.fullmatch(rel) and not f.is_symlink() and f.is_file():
                    archive.add(f, arcname=rel, recursive=False)
                    results += rel.endswith('R')
        require(results, f'{name}: no ccache results')
        print(f'{name}: {results} compiler results')
    else:
        name, identity = 'vendor-' + args.tree, sha(args.rules)
        data = args.out / 'index.txt'
        index = args.index / identity
        # An unknown upstream ruleset uses its serial scan and creates no index.
        keys = read_keys(index) if index.exists() else set()
        data.write_text(''.join(k + '\n' for k in sorted(keys)), encoding='ascii')
        print(f'{name}: {len(keys)} unchanged inputs')
    (args.out / 'stamp.json').write_text(json.dumps(stamp(args, name, identity, data)))


def import_cache(data, dest):
    results = 0
    with tarfile.open(data, 'r:') as archive:
        for member in archive:
            require(member.isfile() and RECORD.fullmatch(member.name), f'invalid member {member.name}')
            output = dest / member.name
            output.parent.mkdir(exist_ok=True, parents=True)
            # Common headers can produce identical keys across workers.
            with archive.extractfile(member) as src, output.open('wb') as dst:
                shutil.copyfileobj(src, dst, 1024 * 1024)
            results += member.name.endswith('R')
    require(results, f'empty results in {data}')
    return results


def merge(args):
    rules = sha(args.rules)
    names = {'gki-' + p: (args.digest, 'cache.tar') for p in PARTS}
    names.update({'vendor-' + t: (rules, 'index.txt') for t in TREES})
    require({f.name for f in args.seeds_dir.iterdir()} == {'snow-seed-' + n for n in names},
            'missing or unexpected seed')
    require(not args.ccache_dir.exists() or not any(args.ccache_dir.iterdir()),
            'full build needs a fresh compiler cache')
    inputs = []
    keys = set()
    for name, (identity, filename) in names.items():
        base = args.seeds_dir / ('snow-seed-' + name)
        data = base / filename
        metadata = json.loads((base / 'stamp.json').read_text())
        require(metadata == stamp(args, name, identity, data), f'mismatch: {name}')
        if filename == 'index.txt':
            keys.update(read_keys(data))
        else:
            inputs.append(data)
    count = sum(import_cache(data, args.ccache_dir) for data in inputs)
    args.vendor_scan_dir.mkdir(parents=True, exist_ok=True)
    (args.vendor_scan_dir / rules).write_text(''.join(k + '\n' for k in sorted(keys)), encoding='ascii')
    print(f'Imported {count} compiler results from {len(PARTS)} shards and {len(keys)} unchanged vendor inputs')


def import_vcc(args):
    names = {'vcc-' + s: (args.digest, 'cache.tar') for s in VENDOR_SHARDS}
    require({f.name for f in args.seeds_dir.iterdir()} == {'snow-seed-' + n for n in names},
            'missing or unexpected seed')
    inputs = []
    for name, (identity, filename) in names.items():
        base = args.seeds_dir / ('snow-seed-' + name)
        data = base / filename
        metadata = json.loads((base / 'stamp.json').read_text())
        require(metadata == stamp(args, name, identity, data), f'mismatch: {name}')
        inputs.append(data)
    count = sum(import_cache(data, args.ccache_dir) for data in inputs)
    print(f'Imported {count} vendor compiler results from {len(VENDOR_SHARDS)} shards')


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest='cmd', required=True)
    g = commands.add_parser('pack-gki')
    v = commands.add_parser('pack-vendor')
    m = commands.add_parser('merge')
    pv = commands.add_parser('pack-vcc')
    iv = commands.add_parser('import-vcc')
    for sub in (g, v, m, pv, iv):
        sub.add_argument('--source-sha', required=True)
    for sub in (g, m, pv, iv):
        sub.add_argument('--ccache-dir', required=True, type=Path)
        sub.add_argument('--digest', required=True)
    for sub in (g, v, pv):
        sub.add_argument('--out', required=True, type=Path)
    for sub in (v, m):
        sub.add_argument('--rules', required=True, type=Path)
    g.add_argument('--part', required=True, choices=PARTS)
    v.add_argument('--tree', required=True, choices=TREES)
    v.add_argument('--index', required=True, type=Path)
    pv.add_argument('--shard', required=True, choices=VENDOR_SHARDS)
    for sub in (m, iv):
        sub.add_argument('--seeds-dir', required=True, type=Path)
    m.add_argument('--vendor-scan-dir', required=True, type=Path)
    args = parser.parse_args()
    require(re.fullmatch('[0-9a-f]{40}', args.source_sha), 'bad source revision')
    if args.cmd != 'pack-vendor':
        require(re.fullmatch('[0-9a-f]{64}', args.digest), 'bad core fingerprint')
    if args.cmd == 'merge':
        merge(args)
    elif args.cmd == 'import-vcc':
        import_vcc(args)
    else:
        pack(args)


if __name__ == '__main__':
    main()
