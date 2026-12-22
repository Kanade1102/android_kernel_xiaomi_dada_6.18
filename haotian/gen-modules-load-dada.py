#!/usr/bin/env python3
"""Generate dada (SM8750) ACK 6.18 module staging and modules.{load,dep,alias,softdep}.

Adapted from aricluto/haotian-ack-6.18 meta/scripts/gen-modules-load-618.py:
  * All hardcoded /home/aric/* paths replaced with CLI arguments.
  * Auto-detects llvm-strip (llvm-strip, llvm-strip-22, llvm-strip-18).
  * Optional /etc skeleton copy from --dlkm-skeleton or extracted from
    --stock-dir/{vendor_dlkm,system_dlkm}_a.img via fsck.erofs.
  * Optional --recovery-load (or <golden>/recovery.modules.load) emits
    vendor_ramdisk/lib/modules/modules.load.recovery and includes its closure
    in vendor_ramdisk.
"""
import argparse
import glob
import heapq
import os
import re
import shutil
import subprocess
import sys
import tempfile

DEFAULT_EXCLUDE_MODULES = {
    "coresight.ko",
    "coresight-funnel.ko",
    "coresight-replicator.ko",
    "coresight-etm4x.ko",
    "coresight-trbe.ko",
}
DEFAULT_FORCE_VENDOR_RAMDISK = {
    "ashmem.ko",
}

PARTITIONS = ("vendor_ramdisk", "system_dlkm", "vendor_dlkm")
PREFIX = {
    "vendor_ramdisk": "/lib/modules",
    "system_dlkm": "/system_dlkm/lib/modules",
    "vendor_dlkm": "/vendor/lib/modules",
}


def norm(name):
    return name.replace("-", "_")


def die(msg):
    print("ERROR: " + msg, file=sys.stderr)
    sys.exit(1)


def read_lines(path):
    with open(path, errors="replace") as f:
        return [l.rstrip("\n") for l in f]


def find_tool(explicit, candidates):
    if explicit:
        return explicit if os.path.isfile(explicit) else shutil.which(explicit)
    for c in candidates:
        p = shutil.which(c)
        if p:
            return p
    return None


def load_module_list(path):
    if not os.path.isfile(path):
        die("missing module list: " + path)
    items = []
    for line in read_lines(path):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if not line.endswith(".ko"):
            line += ".ko"
        items.append(line)
    return items


def parse_config_m(path):
    if not os.path.isfile(path):
        die("missing config file: " + path)
    syms = set()
    for line in read_lines(path):
        m = re.match(r"^CONFIG_([A-Za-z0-9_]+)=m$", line)
        if m:
            syms.add(m.group(1))
    return syms


def parse_symvers(path):
    if not os.path.isfile(path):
        die("missing Module.symvers: " + path)
    syms = 0
    providers = set()
    with open(path, errors="replace") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3:
                continue
            syms += 1
            providers.add(norm(os.path.basename(parts[2])))
    return syms, providers


def modinfo_field(path, field):
    try:
        return subprocess.check_output(
            ["modinfo", "-F", field, path],
            stderr=subprocess.DEVNULL, text=True).strip()
    except subprocess.CalledProcessError:
        return ""


def parse_softdep_pre(value):
    deps = []
    for line in value.splitlines():
        line = line.strip()
        if not line:
            continue
        parts = re.split(r"\b(pre|post):", line)
        for i in range(1, len(parts) - 1, 2):
            if parts[i] != "pre":
                continue
            for tok in parts[i + 1].split():
                tok = tok.strip()
                if tok:
                    deps.append(tok)
    return deps


def join_continues(text):
    lines = []
    cur = ""
    for raw in text.splitlines():
        s = raw.rstrip()
        if s.endswith("\\"):
            cur += s[:-1] + " "
            continue
        cur += s
        lines.append(cur)
        cur = ""
    if cur:
        lines.append(cur)
    return lines


class SourceConfigMapper:
    def __init__(self, src_root):
        self.src_root = src_root
        self._mf_cache = {}

    def _makefile(self, reldir):
        if reldir in self._mf_cache:
            return self._mf_cache[reldir]
        path = os.path.join(self.src_root, reldir, "Makefile")
        if os.path.isfile(path):
            with open(path, errors="replace") as f:
                lines = join_continues(f.read())
        else:
            lines = []
        self._mf_cache[reldir] = lines
        return lines

    def configs_for_ko(self, out_root, ko_path):
        rel = os.path.relpath(ko_path, out_root)
        reldir = os.path.dirname(rel)
        base = os.path.basename(rel)[:-3]
        syms = set()
        pattern = re.compile(r"(?<![\w.-])" + re.escape(base) + r"\.o\b")
        for line in self._makefile(reldir):
            if pattern.search(line):
                syms.update(re.findall(r"CONFIG_([A-Za-z0-9_]+)", line))
        if syms:
            return syms

        cur = reldir
        while cur and cur != ".":
            parent = os.path.dirname(cur)
            sub = os.path.basename(cur)
            subpat = re.compile(r"(?<![\w.-])" + re.escape(sub) + r"/")
            for line in self._makefile(parent):
                if subpat.search(line):
                    syms.update(re.findall(r"CONFIG_([A-Za-z0-9_]+)", line))
            if syms:
                return syms
            cur = parent
        return syms


def kahn_topo(modules, edges, priority):
    modset = set(modules)
    indeg = {m: 0 for m in modset}
    dependents = {m: set() for m in modset}
    for m in modset:
        for d in edges.get(m, ()):
            if d in modset:
                indeg[m] += 1
                dependents[d].add(m)
    heap = []
    for m in modset:
        if indeg[m] == 0:
            heapq.heappush(heap, (priority(m), m))
    out = []
    while heap:
        _, m = heapq.heappop(heap)
        out.append(m)
        for dep in dependents[m]:
            indeg[dep] -= 1
            if indeg[dep] == 0:
                heapq.heappush(heap, (priority(dep), dep))
    if len(out) != len(modset):
        return out, sorted(m for m in modset if indeg[m] > 0)
    return out, []


def copy_dlkm_etc(staging, dlkm_skeleton, stock_dir):
    if dlkm_skeleton:
        for part in ("vendor_dlkm", "system_dlkm"):
            src_etc = os.path.join(dlkm_skeleton, part, "etc")
            if not os.path.isdir(src_etc):
                die("missing dlkm etc skeleton: " + src_etc)
            shutil.copytree(src_etc, os.path.join(staging, part, "etc"),
                            dirs_exist_ok=True)
        return

    if stock_dir:
        fsck = find_tool(None, ("fsck.erofs",))
        if not fsck:
            die("fsck.erofs not found (required to extract /etc from --stock-dir)")
        with tempfile.TemporaryDirectory(prefix=".stock-etc-") as tmp:
            for part in ("vendor_dlkm", "system_dlkm"):
                img = os.path.join(stock_dir, part + "_a.img")
                if not os.path.isfile(img):
                    img = os.path.join(stock_dir, part + ".img")
                if not os.path.isfile(img):
                    print(f"WARN: stock image for {part} not found in {stock_dir}; skipping /etc",
                          file=sys.stderr)
                    continue
                ext = os.path.join(tmp, part)
                os.makedirs(ext, exist_ok=True)
                r = subprocess.run([fsck, "--extract=" + ext, img],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                if r.returncode != 0:
                    die(f"fsck.erofs failed extracting {img}: {r.stderr.strip()}")
                src_etc = os.path.join(ext, "etc")
                if os.path.isdir(src_etc):
                    shutil.copytree(src_etc, os.path.join(staging, part, "etc"),
                                    dirs_exist_ok=True)
        return

    print("WARN: neither --dlkm-skeleton nor --stock-dir supplied; dlkm /etc will be empty",
          file=sys.stderr)


def find_golden_file(golden, candidates):
    for rel in candidates:
        p = os.path.join(golden, rel)
        if os.path.isfile(p):
            return p
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True, help="GKI build output dir (contains Module.symvers, .ko)")
    ap.add_argument("--staging", required=True, help="Output staging directory")
    ap.add_argument("--golden", required=True, help="Stock dada modules.load directory")
    ap.add_argument("--src", required=True, help="kernel-6.18 source directory")
    ap.add_argument("--oot-dir", default="", help="Out-of-tree modules staging dir")
    ap.add_argument("--dlkm-skeleton", default="", help="Optional dir with {vendor_dlkm,system_dlkm}/etc")
    ap.add_argument("--stock-dir", default="", help="Optional stock images dir to extract /etc via fsck.erofs")
    ap.add_argument("--llvm-strip", default="", help="Path to llvm-strip (auto-detected if omitted)")
    ap.add_argument("--recovery-load", default="", help="Optional recovery modules.load path")
    ap.add_argument("--exclude", action="append", default=[], help="Extra .ko filename to exclude")
    ap.add_argument("--force-vendor-ramdisk", action="append", default=[], help="Extra .ko forced into vendor_ramdisk")
    ap.add_argument("--no-strip", action="store_true")
    ags = ap.parse_args()

    out = os.path.abspath(ags.out)
    staging = os.path.abspath(ags.staging)
    golden = os.path.abspath(ags.golden)
    src = os.path.abspath(ags.src)
    exclude_modules = set(DEFAULT_EXCLUDE_MODULES) | set(ags.exclude)
    force_vr = set(DEFAULT_FORCE_VENDOR_RAMDISK) | set(ags.force_vendor_ramdisk)
    llvm_strip = None if ags.no_strip else find_tool(
        ags.llvm_strip, ("llvm-strip", "llvm-strip-22", "llvm-strip-18"))

    for p in (out, golden, src):
        if not os.path.isdir(p):
            die("directory not found: " + p)
    if not os.path.isfile(os.path.join(out, "Module.symvers")):
        die("Module.symvers not found under " + out)

    release = read_lines(os.path.join(out, "include/config/kernel.release"))[0].strip()
    if not release:
        die("empty kernel release")
    base_cfg = os.path.join(out, ".config.gki-defconfig-base")
    if not os.path.isfile(base_cfg):
        die("missing pristine gki_defconfig snapshot: " + base_cfg)
    base_m = parse_config_m(base_cfg)
    if not base_m:
        die("no =m symbols found in " + base_cfg)

    vr_load_path = find_golden_file(golden, ("vendor_ramdisk/modules.load", "vendor_boot.modules.load"))
    sd_load_path = find_golden_file(golden, ("system_dlkm/modules.load", "system_dlkm.modules.load"))
    vd_load_path = find_golden_file(golden, ("vendor_dlkm/modules.load", "vendor_dlkm.modules.load"))
    if not vr_load_path or not sd_load_path or not vd_load_path:
        die(f"missing golden modules.load under {golden}")


    # ---- discover all built modules ----
    ko_paths = sorted(glob.glob(os.path.join(out, "**", "*.ko"), recursive=True))
    if not ko_paths:
        die("no .ko files found under " + out)
    built = {}
    excluded_seen = []
    for p in ko_paths:
        f = os.path.basename(p)
        if f in exclude_modules:
            excluded_seen.append(f)
            continue
        if f in built:
            die("duplicate .ko basename: %s (%s and %s)" % (f, built[f], p))
        built[f] = p

    oot_set = set()
    oot_dir = os.path.abspath(ags.oot_dir) if ags.oot_dir else ""
    if oot_dir and os.path.isdir(oot_dir):
        for p in sorted(glob.glob(os.path.join(oot_dir, "**", "*.ko"), recursive=True)):
            f = os.path.basename(p)
            if f in exclude_modules:
                excluded_seen.append(f)
                continue
            if f in built:
                die("duplicate .ko basename between in-tree and OOT: %s (%s and %s)" %
                    (f, built[f], p))
            built[f] = p
            oot_set.add(f)

    built_set = set(built)
    # Android stock lists and Kbuild may spell the same module with '-' or '_'.
    filenames = {norm(f): f for f in built}
    if len(filenames) != len(built):
        die('ambiguous module names after dash/underscore normalization')

    def resolve(path):
        return [filenames.get(norm(f), f) for f in load_module_list(path)]

    golden_vr = resolve(vr_load_path)
    golden_sd = resolve(sd_load_path)
    golden_vd = resolve(vd_load_path)
    golden_orders = {p: {m: i for i, m in enumerate(names)}
                     for p, names in zip(PARTITIONS, (golden_vr, golden_sd, golden_vd))}
    golden_sets = {p: set(order) for p, order in golden_orders.items()}
    recovery_load_path = ags.recovery_load or find_golden_file(
        golden, ('vendor_ramdisk/modules.load.recovery', 'recovery.modules.load'))
    golden_rec = resolve(recovery_load_path) if recovery_load_path else []
    # DLKM partitions are inaccessible until the UFS host has probed.
    if 'CONFIG_SCSI_UFS_QCOM=y' not in read_lines(os.path.join(out, '.config')):
        host = filenames.get('ufs_qcom.ko')
        if not host or host not in golden_sets['vendor_ramdisk']:
            die('dada UFS host missing from first-stage modules.load')
        if golden_rec and host not in golden_rec:
            die('dada UFS host missing from recovery modules.load')

    symvers_count, symvers_providers = parse_symvers(os.path.join(out, "Module.symvers"))
    if oot_dir and os.path.isdir(oot_dir):
        for sv in sorted(glob.glob(os.path.join(oot_dir, "**", "Module.symvers"), recursive=True)):
            c, provs = parse_symvers(sv)
            symvers_count += c
            symvers_providers |= provs

    # ---- parse modinfo ----
    hard_deps = {}
    all_deps = {}
    missing_ko = []
    softdep_missing = []
    vermagic_bad = []
    symver_bad = []
    total_hard_edges = 0
    total_pre_edges = 0
    target_vermagic_prefix = release + " "
    for f in sorted(built):
        p = built[f]
        vmagic = modinfo_field(p, "vermagic")
        if not vmagic.startswith(target_vermagic_prefix):
            vermagic_bad.append((f, vmagic))
        hdeps = []
        for d in modinfo_field(p, "depends").split(","):
            d = d.strip()
            if not d:
                continue
            dnorm = norm(d)
            matches = [bf for bf in built_set if norm(bf[:-3]) == dnorm]
            if not matches:
                missing_ko.append((f, d))
                continue
            if dnorm not in symvers_providers:
                symver_bad.append((f, d))
            hdeps.append(matches[0])
        hdeps = sorted(set(hdeps))
        pdeps = []
        for d in parse_softdep_pre(modinfo_field(p, "softdep")):
            if d.endswith(".ko"):
                d = d[:-3]
            dnorm = norm(d)
            matches = [bf for bf in built_set if norm(bf[:-3]) == dnorm]
            if not matches:
                softdep_missing.append((f, d))
                continue
            pdeps.append(matches[0])
        pdeps = sorted(set(pdeps))
        hard_deps[f] = hdeps
        all_deps[f] = sorted(set(hdeps) | set(pdeps))
        total_hard_edges += len(hdeps)
        total_pre_edges += len(pdeps)

    if missing_ko:
        die("missing .ko references: %s" % missing_ko[:20])
    if symver_bad:
        die("deps without Module.symvers provider: %s" % symver_bad[:20])
    if vermagic_bad:
        die("vermagic mismatches: %s" % vermagic_bad[:20])

    # ---- partition 1: vendor_ramdisk (golden + recovery + forced + closure) ----
    vr_set = {f for f in built_set if f in golden_sets["vendor_ramdisk"]}
    if golden_rec:
        vr_set |= {f for f in built_set if f in set(golden_rec)}
    for f in sorted(force_vr):
        if f not in built_set:
            if f == "ashmem.ko":
                print("INFO: ashmem.ko not built (built into vmlinux); skipping force_vr")
                continue
            die("required vendor_ramdisk module not built: " + f)
        vr_set.add(f)

    def close_deps(seed_set, already):
        filled = []
        changed = True
        while changed:
            changed = False
            for f in sorted(seed_set):
                for d in all_deps[f]:
                    if d in already or d in seed_set:
                        continue
                    seed_set.add(d)
                    filled.append((f, d))
                    changed = True
        filled.sort()
        return filled

    vr_fill = close_deps(vr_set, set())

    # ---- partition 2: system_dlkm (golden + GKI =m, minus vr + closure) ----
    mapper = SourceConfigMapper(src)
    gki_core = set()
    unmapped_cfg = []
    for f in sorted(built_set):
        if f in oot_set:
            continue
        syms = mapper.configs_for_ko(out, built[f])
        if not syms:
            unmapped_cfg.append(f)
        if syms & base_m:
            gki_core.add(f)
    if unmapped_cfg:
        die("could not map controlling CONFIG for: %s" % unmapped_cfg[:20])

    sd_set = ((golden_sets["system_dlkm"] & built_set) | gki_core) - vr_set
    sd_fill = close_deps(sd_set, vr_set)

    # ---- partition 3: vendor_dlkm (remaining + closure) ----
    vd_set = built_set - vr_set - sd_set
    vd_fill = close_deps(vd_set, vr_set | sd_set)

    sets = {
        "vendor_ramdisk": vr_set,
        "system_dlkm": sd_set,
        "vendor_dlkm": vd_set,
    }

    part_of = {m: p for p in PARTITIONS for m in sets[p]}
    if set(part_of) != built_set:
        die("partition union mismatch")

    orders = {}
    for p in PARTITIONS:
        gorder = golden_orders[p]
        fallback = len(gorder) + 1
        edges = {m: set(all_deps[m]) & sets[p] for m in sets[p]}
        ordered, cyc = kahn_topo(sets[p], edges, lambda m, go=gorder, fb=fallback: (go.get(m, fb), m))
        if cyc:
            die(f"dependency cycles in {p}: {cyc[:10]}")
        orders[p] = ordered

    # Recovery subset ordered within vendor_ramdisk
    rec_order = []
    if golden_rec:
        rec_set = {m for m in golden_rec if m in vr_set}
        rec_fill = close_deps(rec_set, set())
        del rec_fill
        rec_gorder = {m: i for i, m in enumerate(golden_rec)}
        rec_fb = len(rec_gorder) + 1
        rec_edges = {m: set(all_deps[m]) & rec_set for m in rec_set}
        rec_order, rec_cyc = kahn_topo(rec_set, rec_edges,
                                       lambda m: (rec_gorder.get(m, rec_fb), m))
        if rec_cyc:
            die(f"dependency cycles in recovery: {rec_cyc[:10]}")

    # ---- hard ordering assertion ----
    load_pos = {m: (PARTITIONS.index(p), idx)
                for p in PARTITIONS for idx, m in enumerate(orders[p])}
    for p in PARTITIONS:
        pidx = PARTITIONS.index(p)
        for idx, m in enumerate(orders[p]):
            for d in all_deps[m]:
                dpidx, didx = load_pos[d]
                if dpidx > pidx or (dpidx == pidx and didx >= idx):
                    die(f"order violation: {m} ({p}@{idx}) depends on {d} ({PARTITIONS[dpidx]}@{didx})")

    # ---- generate staging tree ----
    if staging in ("/", "") or not os.path.basename(staging):
        die("refusing unsafe staging path: " + staging)
    if os.path.isdir(staging):
        shutil.rmtree(staging)
    os.makedirs(staging)

    vrdir = os.path.join(staging, "vendor_ramdisk", "lib", "modules")
    vddir = os.path.join(staging, "vendor_dlkm", "lib", "modules")
    sddir = os.path.join(staging, "system_dlkm", "lib", "modules")
    sdver = os.path.join(sddir, release)
    for d in (vrdir, vddir, sddir, sdver):
        os.makedirs(d, exist_ok=True)

    copy_dlkm_etc(staging, ags.dlkm_skeleton, ags.stock_dir)

    dir_for = {
        "vendor_ramdisk": vrdir,
        "vendor_dlkm": vddir,
        "system_dlkm": sdver,
    }
    for p in PARTITIONS:
        for m in orders[p]:
            shutil.copy2(built[m], os.path.join(dir_for[p], m))
        if llvm_strip and orders[p]:
            staged_kos = [os.path.join(dir_for[p], m) for m in orders[p]]
            r = subprocess.run([llvm_strip, "--strip-debug"] + staged_kos,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if r.returncode != 0:
                die("llvm-strip failed in %s (%d): %s" % (p, r.returncode, r.stderr.strip()))

    with open(os.path.join(vrdir, "modules.load"), "w") as f:
        f.write("".join(m + "\n" for m in orders["vendor_ramdisk"]))
    if rec_order:
        with open(os.path.join(vrdir, "modules.load.recovery"), "w") as f:
            f.write("".join(m + "\n" for m in rec_order))
    with open(os.path.join(vddir, "modules.load"), "w") as f:
        f.write("".join(m + "\n" for m in orders["vendor_dlkm"]))
    with open(os.path.join(sddir, "modules.load"), "w") as f:
        f.write("".join(m + "\n" for m in orders["system_dlkm"]))
    with open(os.path.join(sdver, "modules.load"), "w") as f:
        f.write("".join(m + "\n" for m in orders["system_dlkm"]))

    golden_blocklist = find_golden_file(golden, ("vendor_dlkm/modules.blocklist", "modules.blocklist"))
    if golden_blocklist:
        shutil.copy2(golden_blocklist, os.path.join(vddir, "modules.blocklist"))

    # ---- depmod metadata ----
    tmp_root = tempfile.mkdtemp(prefix=".depmod-618-", dir=os.path.dirname(staging))
    try:
        tmp_mods = os.path.join(tmp_root, "lib", "modules", release)
        os.makedirs(tmp_mods)
        for m in sorted(built_set):
            shutil.copy2(built[m], os.path.join(tmp_mods, m))
        for fn in ("modules.order", "modules.builtin", "modules.builtin.modinfo"):
            open(os.path.join(tmp_mods, fn), "w").close()
        r = subprocess.run(["depmod", "-b", tmp_root, "-a", release],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if r.returncode != 0:
            die("depmod failed (%d): %s" % (r.returncode, r.stderr.strip()))
        dep_lines = read_lines(os.path.join(tmp_mods, "modules.dep"))
        alias_lines = read_lines(os.path.join(tmp_mods, "modules.alias"))
        softdep_lines = read_lines(os.path.join(tmp_mods, "modules.softdep"))
    finally:
        shutil.rmtree(tmp_root, ignore_errors=True)

    depmap = {}
    for line in dep_lines:
        if not line.strip():
            continue
        target, _, rest = line.partition(":")
        target = target.strip()
        if target.endswith(".ko"):
            depmap[target] = [t.strip() for t in rest.split() if t.strip()]

    if set(depmap) != built_set:
        die("depmod modules.dep coverage mismatch")

    md_header = alias_lines[0] if alias_lines and alias_lines[0].startswith("#") else "# Aliases"
    sd_header = softdep_lines[0] if softdep_lines and softdep_lines[0].startswith("#") else "# Soft dependencies"

    for p in PARTITIONS:
        pdir = dir_for[p]
        relative_paths = (p == "system_dlkm")
        out_dep = []
        for target in sorted(sets[p]):
            toks = [d if relative_paths else PREFIX[p] + "/" + d
                    for d in depmap[target] if part_of[d] == p]
            target_tok = target if relative_paths else PREFIX[p] + "/" + target
            out_dep.append("%s:%s" % (target_tok, (" " + " ".join(toks)) if toks else ""))
        with open(os.path.join(pdir, "modules.dep"), "w") as f:
            f.write("\n".join(out_dep) + ("\n" if out_dep else ""))

        norm_set = {norm(bf[:-3]) for bf in sets[p]}
        with open(os.path.join(pdir, "modules.alias"), "w") as f:
            f.write(md_header + "\n")
            for line in alias_lines:
                m = re.match(r"^alias\s+(\S+)\s+(\S+)\s*$", line)
                if m and norm(m.group(2)) in norm_set:
                    f.write(line + "\n")

        with open(os.path.join(pdir, "modules.softdep"), "w") as f:
            f.write(sd_header + "\n")
            for line in softdep_lines:
                m = re.match(r"^softdep\s+(\S+)\s+", line)
                if m and norm(m.group(1)) in norm_set:
                    f.write(line + "\n")

    print("=== dada ACK 6.18 module staging ===")
    print(f"utsrelease      : {release}")
    print(f"built .ko       : {len(built_set)} (oot={len(oot_set)}, excluded={len(excluded_seen)}, stripped={bool(llvm_strip)})")
    print(f"symvers         : {symvers_count} symbols, {len(symvers_providers)} providers")
    print(f"edges           : hard={total_hard_edges} pre-softdep={total_pre_edges}")
    print(f"vendor_ramdisk  : {len(orders['vendor_ramdisk'])} (fill={len(vr_fill)}, recovery={len(rec_order)})")
    print(f"system_dlkm     : {len(orders['system_dlkm'])} (fill={len(sd_fill)})")
    print(f"vendor_dlkm     : {len(orders['vendor_dlkm'])} (fill={len(vd_fill)})")
    if softdep_missing:
        print(f"optional pre-softdep absent: {len(softdep_missing)}")
    print("RESULT: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
