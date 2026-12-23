#!/usr/bin/env python3
"""Pack dada (SM8750) ACK 6.18 boot / vendor_boot / vendor_dlkm / system_dlkm images.

Adapted from aricluto/haotian-ack-6.18 meta/scripts/pack-images-618.py:
  * Removed hardcoded /home/aric/* paths, EXPECTED_IMAGE_SIZE, and evidence checks.
  * Validates uncompressed arm64 Image magic (ARM\\x64) and partition limits.
  * Resolves host tools via PATH (overridable via environment variables).
  * Preserves stock dada boot/vendor_boot header, DTB, bootconfig, AVB props,
    and non-module ramdisk entries.
"""
import argparse
import glob
import hashlib
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

DEFAULT_EXTRA_VENDOR_CMDLINE = "sched_proxy_exec=0"
DEFAULT_EXCLUDE_MODULES = {
    "coresight.ko",
    "coresight-funnel.ko",
    "coresight-replicator.ko",
    "coresight-etm4x.ko",
    "coresight-trbe.ko",
}
LZ4_LEGACY_MAGIC = b"\x02\x21\x4c\x18"
LZ4_FRAME_MAGIC = b"\x04\x22\x4d\x18"
CPIO_MAGICS = (b"070701", b"070702")
REPLACED_METADATA = {
    "modules.load", "modules.load.recovery",
    "modules.dep", "modules.alias", "modules.softdep",
}


def die(msg):
    print("ERROR: " + msg, file=sys.stderr)
    sys.exit(1)


def log(msg):
    print(msg, flush=True)


def tool(name, env_var=None):
    override = os.environ.get(env_var) if env_var else None
    path = override or shutil.which(name)
    if not path or not os.access(path, os.X_OK):
        die(f"required tool missing/not executable: {override or name}")
    return path


def run(cmd, cwd=None, input_bytes=None, stdout_file=None, check=True):
    r = subprocess.run(cmd, cwd=cwd, input=input_bytes,
                       stdout=stdout_file if stdout_file is not None else subprocess.PIPE,
                       stderr=subprocess.PIPE)
    if check and r.returncode != 0:
        err = r.stderr.decode("utf-8", "replace") if r.stderr else ""
        die("command failed (%d): %s\n%s" % (r.returncode, " ".join(cmd), err.strip()))
    return r


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def read_text(path):
    with open(path, errors="replace") as f:
        return f.read()


def check_arm64_image(path):
    with open(path, "rb") as f:
        hdr = f.read(64)
    if len(hdr) < 64 or hdr[56:60] != b"ARM\x64":
        die(f"expected uncompressed arm64 Image (ARM\\x64 magic): {path}")


def unpack_bootimg(unpack_bin, image, outdir):
    if os.path.isdir(outdir):
        shutil.rmtree(outdir)
    os.makedirs(outdir)
    r = run([unpack_bin, "--boot_img", image, "--out", outdir, "--format=mkbootimg"])
    tokens = shlex.split(r.stdout.decode("utf-8", "replace"))
    r2 = run([unpack_bin, "--boot_img", image, "--format=info"])
    return tokens, r2.stdout.decode("utf-8", "replace")


def opt_val(tokens, opt, default=None):
    out = default
    i = 0
    while i < len(tokens):
        if tokens[i] == opt and i + 1 < len(tokens):
            out = tokens[i + 1]
            i += 2
        else:
            i += 1
    return out


def replace_opt(tokens, opt, newval):
    res = list(tokens)
    found = False
    i = 0
    while i < len(res):
        if res[i] == opt:
            if i + 1 >= len(res):
                die("malformed mkbootimg args: %s without value" % opt)
            res[i + 1] = newval
            found = True
            i += 2
        else:
            i += 1
    if not found:
        die("mkbootimg args missing option: " + opt)
    return res


def fragment_groups(tokens):
    groups = []
    cur = {}
    i = 0
    while i < len(tokens):
        opt, val = tokens[i], tokens[i + 1]
        if opt == "--vendor_ramdisk_fragment":
            groups.append((cur, val))
            cur = {}
        elif opt in ("--ramdisk_type", "--ramdisk_name") or opt.startswith("--board_id"):
            cur[opt] = val
        i += 2
    return groups


def parse_avb_info(info_text):
    res = {"props": []}
    for key, pat in (
        ("image_size", r"^Image size:\s*(\d+) bytes"),
        ("vbmeta_offset", r"VBMeta offset:\s*(\d+)"),
        ("vbmeta_size", r"VBMeta size:\s*(\d+) bytes"),
        ("algorithm", r"Algorithm:\s*(\S+)"),
        ("partition_name", r"Partition Name:\s*(\S+)"),
        ("salt", r"Salt:\s*([0-9a-fA-F]+)"),
    ):
        m = re.search(pat, info_text, re.M)
        if m:
            res[key] = m.group(1)
    for m in re.finditer(r"Prop:\s*(\S+)\s*->\s*'([^']*)'", info_text):
        res["props"].append((m.group(1), m.group(2)))
    return res


def avb_inspect(avb_bin, image):
    r = run([avb_bin, "info_image", "--image", image], check=False)
    if r.returncode != 0:
        return {"props": []}
    return parse_avb_info(r.stdout.decode("utf-8", "replace"))


def avb_verify(avb_bin, image, expected_partition):
    info = avb_inspect(avb_bin, image)
    size = os.path.getsize(image)
    if info.get("image_size") != str(size):
        die("AVB image_size %s != file size %d for %s" %
            (info.get("image_size"), size, image))
    if info.get("partition_name") != expected_partition:
        die("AVB partition_name %s != %s" %
            (info.get("partition_name"), expected_partition))
    r = run([avb_bin, "verify_image", "--image", image])
    if "Successfully verified" not in r.stdout.decode("utf-8", "replace"):
        die("avbtool verify_image did not succeed for " + image)
    return info


def ramdisk_magic(path):
    with open(path, "rb") as f:
        head = f.read(6)
    if head[:4] == LZ4_LEGACY_MAGIC:
        return "lz4-legacy"
    if head[:4] == LZ4_FRAME_MAGIC:
        return "lz4-frame"
    if head[:6] in CPIO_MAGICS:
        return "cpio"
    die("unsupported ramdisk/fragment format in " + path)


def decompress_fragment(lz4_bin, fragment, raw_out):
    magic = ramdisk_magic(fragment)
    if magic == "cpio":
        shutil.copy2(fragment, raw_out)
    else:
        with open(raw_out, "wb") as out:
            run([lz4_bin, "-dc", fragment], stdout_file=out)
    return magic


def compress_fragment(lz4_bin, raw_cpio, fragment_out, magic):
    if magic == "cpio":
        shutil.copy2(raw_cpio, fragment_out)
        return
    args = [lz4_bin]
    if magic == "lz4-legacy":
        args.append("-l")
    args += ["-9", "-c", raw_cpio]
    with open(fragment_out, "wb") as out:
        run(args, stdout_file=out)


def cpio_extract(cpio_bin, raw_cpio, dest):
    os.makedirs(dest, exist_ok=True)
    with open(raw_cpio, "rb") as f:
        r = subprocess.run([cpio_bin, "-idm", "--quiet", "--no-absolute-filenames"],
                           cwd=dest, stdin=f, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if r.returncode != 0:
        die("cpio extract failed: %s" % r.stderr.decode("utf-8", "replace"))


def cpio_pack(cpio_bin, src_root, raw_out):
    entries = []
    for root, dirs, files in os.walk(src_root):
        rel = os.path.relpath(root, src_root)
        for d in dirs:
            entries.append(d if rel == "." else os.path.join(rel, d))
        for f in files:
            entries.append(f if rel == "." else os.path.join(rel, f))
    data = b"".join(e.encode() + b"\0" for e in sorted(set(entries)))
    with open(raw_out, "wb") as out:
        r = subprocess.run([cpio_bin, "--null", "-o", "-H", "newc",
                            "--owner", "0:0", "--reproducible", "--quiet"],
                           cwd=src_root, input=data, stdout=out, stderr=subprocess.PIPE)
    if r.returncode != 0:
        die("cpio pack failed: %s" % r.stderr.decode("utf-8", "replace"))


def make_default_file_contexts(workdir, part):
    fc = os.path.join(workdir, part + ".file_contexts")
    if part == "system_dlkm":
        lines = ["/system_dlkm(/.*)? u:object_r:system_dlkm_file:s0\n"]
    else:
        lines = [
            "/vendor_dlkm(/.*)? u:object_r:vendor_file:s0\n",
            "/vendor_dlkm/etc(/.*)? u:object_r:vendor_configs_file:s0\n",
        ]
    with open(fc, "w") as f:
        f.writelines(lines)
    return fc


def add_avb_footer(avb_bin, image, part_name, part_size, orig_avb):
    cmd = [avb_bin, "add_hash_footer", "--image", image,
           "--partition_size", str(part_size),
           "--partition_name", part_name, "--algorithm", "NONE",
           "--rollback_index", "0"]
    if orig_avb.get("salt"):
        cmd += ["--salt", orig_avb["salt"]]
    for k, v in orig_avb.get("props", []):
        cmd += ["--prop", "%s:%s" % (k, v)]
    run(cmd)


def build_boot_image(tools, kernel_image, stock_boot, part_size, workdir, boot_out):
    payload = os.path.join(workdir, "boot_payload.img")
    orig_avb = avb_inspect(tools["avb"], stock_boot)
    props = dict(orig_avb["props"])
    if orig_avb.get("partition_name") != "boot" or not all(
        props.get("com.android.build.boot." + key)
        for key in ("os_version", "fingerprint", "security_patch")
    ):
        die("stock boot missing required Android build properties")
    tokens, _ = unpack_bootimg(tools["unpack"], stock_boot, os.path.join(workdir, "unp_boot"))
    if opt_val(tokens, "--header_version") != "4":
        die("stock boot header_version is not 4")
    new_tokens = replace_opt(tokens, "--kernel", kernel_image)
    run([tools["mkbootimg"]] + new_tokens + ["-o", payload])
    payload_size = os.path.getsize(payload)
    if payload_size > part_size:
        die(f"boot payload too large: {payload_size} > {part_size}")
    shutil.copy2(payload, boot_out)
    add_avb_footer(tools["avb"], boot_out, "boot", part_size, orig_avb)
    if dict(avb_inspect(tools["avb"], boot_out)["props"]) != props:
        die("boot build properties differ from stock")
    log(f"boot.img         : payload={payload_size} B, image={os.path.getsize(boot_out)} B, sha256={sha256_file(kernel_image)}")


def build_vendor_boot_image(tools, stock_vb, staging_vrdir, extra_cmdline, part_size, workdir, vb_out):
    tokens, _ = unpack_bootimg(tools["unpack"], stock_vb, os.path.join(workdir, "unp_vb"))
    if opt_val(tokens, "--header_version") != "4":
        die("stock vendor_boot header_version is not 4")
    orig_groups = fragment_groups(tokens)
    if not orig_groups:
        die("no vendor ramdisk fragments in stock vendor_boot")

    new_paths = []
    for idx, (_, frag_path) in enumerate(orig_groups):
        raw_orig = os.path.join(workdir, f"frag{idx}.orig.cpio")
        magic = decompress_fragment(tools["lz4"], frag_path, raw_orig)
        orig_root = os.path.join(workdir, f"frag{idx}.orig")
        cpio_extract(tools["cpio"], raw_orig, orig_root)
        if not os.path.isdir(os.path.join(orig_root, "lib", "modules")):
            new_paths.append(frag_path)
            continue
        new_root = os.path.join(workdir, f"frag{idx}.newroot")
        shutil.copytree(orig_root, new_root, symlinks=True)
        mdir = os.path.join(new_root, "lib", "modules")
        for fn in os.listdir(mdir):
            fp = os.path.join(mdir, fn)
            if os.path.isfile(fp) and (fn.endswith(".ko") or fn in REPLACED_METADATA):
                os.unlink(fp)
        for fn in sorted(os.listdir(staging_vrdir)):
            src = os.path.join(staging_vrdir, fn)
            if os.path.isfile(src):
                shutil.copy2(src, os.path.join(mdir, fn))
        raw_new = os.path.join(workdir, f"frag{idx}.new.cpio")
        cpio_pack(tools["cpio"], new_root, raw_new)
        new_path = os.path.join(workdir, f"frag{idx}.new.fragment")
        compress_fragment(tools["lz4"], raw_new, new_path, magic)
        new_paths.append(new_path)

    new_tokens = []
    fi = 0
    i = 0
    while i < len(tokens):
        t, v = tokens[i], tokens[i + 1]
        if t == "--vendor_ramdisk_fragment":
            new_tokens += [t, new_paths[fi]]
            fi += 1
        elif t == "--vendor_cmdline" and extra_cmdline:
            cur = (v or "").strip()
            for tok in extra_cmdline.split():
                if tok not in cur.split():
                    cur = (cur + " " + tok).strip()
            new_tokens += [t, cur]
        else:
            new_tokens += [t, v]
        i += 2

    payload = os.path.join(workdir, "vendor_boot_payload.img")
    run([tools["mkbootimg"]] + new_tokens + ["--vendor_boot", payload])
    payload_size = os.path.getsize(payload)
    if payload_size > part_size:
        die(f"vendor_boot payload too large: {payload_size} > {part_size}")
    shutil.copy2(payload, vb_out)
    orig_avb = avb_inspect(tools["avb"], stock_vb)
    add_avb_footer(tools["avb"], vb_out, "vendor_boot", part_size, orig_avb)
    log(f"vendor_boot.img  : payload={payload_size} B, image={os.path.getsize(vb_out)} B, fragments={len(new_paths)}")


def build_erofs_image(tools, src_dir, image_out, label, mount_point, fc):
    if os.path.exists(image_out):
        os.unlink(image_out)
    run([tools["mkfs_erofs"], "-d0", "-T", "0", "--all-root", "-L", label,
         "-zlz4hc", "--mount-point=" + mount_point,
         "--file-contexts=" + fc, image_out, src_dir])
    size = os.path.getsize(image_out)
    log(f"{os.path.basename(image_out):16s} : size={size} B")
    return size


def verify_all(tools, ags):
    log("\n=== --verify offline round-trip ===")
    boot_img = os.path.join(ags.out_dir, "boot.img")
    vb_img = os.path.join(ags.out_dir, "vendor_boot.img")
    vd_img = os.path.join(ags.out_dir, "vendor_dlkm.img")
    sd_img = os.path.join(ags.out_dir, "system_dlkm.img")
    with tempfile.TemporaryDirectory(prefix=".verify-", dir=ags.out_dir) as tmp:
        tokens, _ = unpack_bootimg(tools["unpack"], boot_img, os.path.join(tmp, "boot"))
        if sha256_file(opt_val(tokens, "--kernel")) != sha256_file(ags.kernel):
            die("boot.img kernel sha256 mismatch")
        avb_verify(tools["avb"], boot_img, "boot")
        log("[PASS] boot.img kernel + AVB")

        orig_vt, _ = unpack_bootimg(tools["unpack"], ags.stock_vendor_boot, os.path.join(tmp, "orig_vb"))
        new_vt, _ = unpack_bootimg(tools["unpack"], vb_img, os.path.join(tmp, "new_vb"))
        if sha256_file(opt_val(orig_vt, "--dtb")) != sha256_file(opt_val(new_vt, "--dtb")):
            die("vendor_boot dtb mismatch")
        if sha256_file(opt_val(orig_vt, "--vendor_bootconfig")) != sha256_file(opt_val(new_vt, "--vendor_bootconfig")):
            die("vendor_boot bootconfig mismatch")
        avb_verify(tools["avb"], vb_img, "vendor_boot")
        log("[PASS] vendor_boot.img dtb + bootconfig + AVB")

        for img, name in ((vd_img, "vendor_dlkm.img"), (sd_img, "system_dlkm.img")):
            run([tools["fsck_erofs"], img])
            log(f"[PASS] {name} erofs fsck")

        if ags.out_gki and os.path.isdir(ags.out_gki):
            exclude = set(DEFAULT_EXCLUDE_MODULES)
            in_tree = [p for p in glob.glob(os.path.join(ags.out_gki, "**", "*.ko"), recursive=True)
                       if os.path.basename(p) not in exclude]
            oot = ([p for p in glob.glob(os.path.join(ags.oot_dir, "**", "*.ko"), recursive=True)
                    if os.path.basename(p) not in exclude]
                   if ags.oot_dir and os.path.isdir(ags.oot_dir) else [])
            log(f"[INFO] built .ko count: in_tree={len(in_tree)} oot={len(oot)}")

    log("RESULT: PASS")


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--kernel", required=True, help="Path to uncompressed arm64 Image")
    ap.add_argument("--staging", required=True, help="Staging dir from gen-modules-load-dada.py")
    ap.add_argument("--stock-boot", required=True, help="Stock dada boot_a.img")
    ap.add_argument("--stock-vendor-boot", required=True, help="Stock dada vendor_boot_a.img")
    ap.add_argument("--out-dir", required=True, help="Output directory for packed .img files")
    ap.add_argument("--out-gki", default="", help="Optional GKI build output dir for count check")
    ap.add_argument("--oot-dir", default="", help="Optional OOT modules dir for count check")
    ap.add_argument("--file-contexts", default="", help="Optional merged SELinux file_contexts")
    ap.add_argument("--extra-vendor-cmdline", default=DEFAULT_EXTRA_VENDOR_CMDLINE)
    ap.add_argument("--boot-partition-size", type=int, default=0)
    ap.add_argument("--vendor-boot-partition-size", type=int, default=0)
    ap.add_argument("--verify", action="store_true")
    ags = ap.parse_args()

    check_arm64_image(ags.kernel)
    for p in (ags.staging, ags.stock_vendor_boot):
        if not os.path.exists(p):
            die("missing input: " + p)
    if not os.path.isfile(ags.stock_boot):
        die("missing stock boot: " + ags.stock_boot)

    tools = {
        "unpack": tool("unpack_bootimg", "UNPACK_BOOTIMG"),
        "mkbootimg": tool("mkbootimg", "MKBOOTIMG"),
        "avb": tool("avbtool", "AVBTOOL"),
        "mkfs_erofs": tool("mkfs.erofs", "MKFS_EROFS"),
        "fsck_erofs": tool("fsck.erofs", "FSCK_EROFS"),
        "lz4": tool("lz4", "LZ4"),
        "cpio": tool("cpio", "CPIO"),
    }

    stock_boot_size = os.path.getsize(ags.stock_boot)
    boot_ps = ags.boot_partition_size or max(stock_boot_size, 100663296)
    vb_ps = ags.vendor_boot_partition_size or max(os.path.getsize(ags.stock_vendor_boot), 100663296)
    os.makedirs(ags.out_dir, exist_ok=True)

    vrdir = os.path.join(ags.staging, "vendor_ramdisk", "lib", "modules")
    vddir = os.path.join(ags.staging, "vendor_dlkm")
    sddir = os.path.join(ags.staging, "system_dlkm")
    for d in (vrdir, vddir, sddir):
        if not os.path.isdir(d):
            die("missing staging directory: " + d)

    with tempfile.TemporaryDirectory(prefix=".pack-work-", dir=ags.out_dir) as work:
        build_boot_image(tools, ags.kernel, ags.stock_boot, boot_ps, work,
                         os.path.join(ags.out_dir, "boot.img"))
        build_vendor_boot_image(tools, ags.stock_vendor_boot, vrdir,
                                ags.extra_vendor_cmdline, vb_ps, work,
                                os.path.join(ags.out_dir, "vendor_boot.img"))
        vd_fc = ags.file_contexts or make_default_file_contexts(work, "vendor_dlkm")
        sd_fc = ags.file_contexts or make_default_file_contexts(work, "system_dlkm")
        build_erofs_image(tools, vddir, os.path.join(ags.out_dir, "vendor_dlkm.img"),
                          "vendor_dlkm", "/vendor_dlkm", vd_fc)
        build_erofs_image(tools, sddir, os.path.join(ags.out_dir, "system_dlkm.img"),
                          "system_dlkm", "/system_dlkm", sd_fc)

    sums = []
    for name in sorted(f for f in os.listdir(ags.out_dir) if f.endswith(".img")):
        sums.append(f"{sha256_file(os.path.join(ags.out_dir, name))}  {name}\n")
    with open(os.path.join(ags.out_dir, "SHA256SUMS"), "w") as f:
        f.writelines(sums)

    if ags.verify:
        verify_all(tools, ags)
    return 0


if __name__ == "__main__":
    sys.exit(main())
