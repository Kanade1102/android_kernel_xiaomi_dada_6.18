"""Preserve Kbuild incremental builds across CI runners by normalizing mtimes of unchanged sources."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path

OLD_TS = 1577836800  # 2020-01-01T00:00:00Z, strictly older than any cached out/gki/*.o


def walk_files(roots: list[Path]) -> list[tuple[str, Path]]:
    items = []
    for idx, root in enumerate(roots):
        if not root.is_dir():
            continue
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [d for d in dirnames if d != '.git']
            base = Path(dirpath)
            for fn in filenames:
                p = base / fn
                if not p.is_symlink():
                    rel = p.relative_to(root).as_posix()
                    items.append((f'{idx}/{rel}', p))
    return items


def hash_item(item: tuple[str, Path]) -> tuple[str, Path, str]:
    key, path = item
    with path.open('rb') as f:
        digest = hashlib.file_digest(f, 'sha256').hexdigest()
    return key, path, digest


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('cmd', choices=('save', 'apply'))
    parser.add_argument('--manifest', required=True, type=Path)
    parser.add_argument('--root', action='append', required=True, type=Path)
    args = parser.parse_args()

    items = walk_files(args.root)
    workers = min(16, (os.cpu_count() or 4) * 2)

    if args.cmd == 'save':
        with ThreadPoolExecutor(max_workers=workers) as pool:
            rows = sorted(pool.map(hash_item, items), key=lambda r: r[0])
        args.manifest.parent.mkdir(parents=True, exist_ok=True)
        args.manifest.write_text(''.join(f'{d} {k}\n' for k, _, d in rows), encoding='utf-8')
        print(f'sync_src_mtimes: saved {len(rows)} hashes to {args.manifest}')
        return

    if not args.manifest.is_file():
        print(f'sync_src_mtimes: no manifest at {args.manifest}, skipping')
        return

    saved = {}
    for line in args.manifest.read_text(encoding='utf-8').splitlines():
        if ' ' in line:
            d, k = line.split(' ', 1)
            saved[k] = d

    unchanged = changed = 0
    with ThreadPoolExecutor(max_workers=workers) as pool:
        for key, path, digest in pool.map(hash_item, items):
            if saved.get(key) == digest:
                os.utime(path, (OLD_TS, OLD_TS))
                unchanged += 1
            else:
                changed += 1
    print(f'sync_src_mtimes: unchanged={unchanged} (mtime reset), changed/new={changed}')


if __name__ == '__main__':
    main()
