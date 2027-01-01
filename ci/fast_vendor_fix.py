"""Run the imported vendor_fix618.fix on independent inputs in parallel.

Install next to vendor_fix618.py. Only remember inputs the upstream fixer left
byte-for-byte unchanged; never copy patched source from another kernel build.
"""
import hashlib
import multiprocessing
import os
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))  # build_vendor.sh uses python -I
import vendor_fix618 as rules

# Review file dependencies again if the upstream transformations change.
AUDITED = '4e425bbada2053fd851fde48d2b81adfc6c10e2229286291a96c889814ff62d3'


def files(roots):
    for root in roots:
        if os.path.isfile(root):
            yield root
            continue
        for directory, dirs, names in os.walk(root):
            dirs[:] = [d for d in dirs if d != '.git']
            for name in names:
                if name.endswith(('.c', '.h')):
                    yield os.path.join(directory, name)


def scan(job):
    path, key = job
    before = Path(path).read_bytes()
    rules.fix(path)
    return key if Path(path).read_bytes() == before else None


def main(roots):
    if hashlib.sha256(Path(rules.__file__).read_bytes()).hexdigest() != AUDITED:
        print('Unknown vendor rules: using upstream serial scan', file=sys.stderr)
        return rules.main([rules.__file__, *roots])

    start = time.monotonic()
    index = Path(os.environ['VENDOR_SCAN_DIR']) / AUDITED
    index.parent.mkdir(parents=True, exist_ok=True)
    unchanged = set(index.read_text().splitlines()) if index.exists() else set()
    paths = list(files(roots))
    # Preserve traversal order for aliases and the one rule reading a neighbour.
    serial = {
        os.path.realpath(p) for p in paths
        if os.path.islink(p) or os.path.basename(p) in ('wlan_hdd_cfg80211.c', 'wlan_hdd_power.h')
    }
    pending = []
    hits = 0
    for path in paths:
        if os.path.realpath(path) in serial or os.stat(path).st_nlink > 1:
            rules.fix(path)
            continue
        # The same relative filename matters: several rules test path suffixes.
        rel = path.partition('/tree/')[2] if '/tree/' in path else path
        digest = hashlib.sha256(os.fsencode(rel) + b'\0')
        digest.update(Path(path).read_bytes())
        key = digest.hexdigest()
        if key in unchanged:
            hits += 1
        else:
            pending.append((path, key))

    if pending:
        workers = min(len(pending), int(os.environ['JOBS']))
        with multiprocessing.Pool(workers) as pool:
            for key in pool.imap_unordered(scan, pending, chunksize=8):
                if key:
                    unchanged.add(key)
        index.write_text(''.join(key + '\n' for key in sorted(unchanged)))
    print(f'vendor_fix618: {len(paths)} inputs, {hits} unchanged cache hits, '
          f'{len(pending)} parallel scans in {time.monotonic() - start:.1f}s', file=sys.stderr)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
