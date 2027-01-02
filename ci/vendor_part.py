"""Compile one weighted shard of op13 vendor pass-1 Kbuild targets into ccache."""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import os
from pathlib import Path
import re
import subprocess
import time

OBJ_RE = re.compile(r'[^\s=]+\.o\b')


def target_weight(tree: Path, pkg: str, base: str) -> int:
    kbuild = tree / pkg / f'Kbuild.{base}'
    if not kbuild.is_file():
        return 1
    text = kbuild.read_text(encoding='utf-8', errors='replace')
    return max(1, len(OBJ_RE.findall(text)))


def assign_shards(plan: list[tuple[str, str, str, int]], total: int) -> list[list[tuple[str, str, str, int]]]:
    buckets: list[list[tuple[str, str, str, int]]] = [[] for _ in range(total)]
    loads = [0] * total
    for item in sorted(plan, key=lambda x: (-x[3], x[0])):
        idx = min(range(total), key=lambda i: (loads[i], i))
        buckets[idx].append(item)
        loads[idx] += item[3]
    return buckets


def compile_one(args, name: str, pkg: str, base: str, per_target_jobs: int) -> tuple[str, int]:
    mo = args.pass_dir / 'obj' / name
    mo.mkdir(parents=True, exist_ok=True)
    cmd = [
        'make', '-C', str(args.common), f'O={args.out_gki}',
        'ARCH=arm64', 'LLVM=1', 'LLVM_IAS=1', 'LOCALVERSION=',
        'KCPPFLAGS=-D__ANDROID_COMMON_KERNEL__', '-k',
        f'-j{per_target_jobs}',
        f'M={args.tree / pkg}', f'MO={mo}', f'OPMOD={base}',
        'modules.order',
        f'NOSTDINC_FLAGS=-nostdinc -I{args.pass_dir / "inc"} -I{args.soc / "include"} '
        f'-I{args.soc / "include/uapi"} -idirafter {args.work / "inc8750"} '
        f'-idirafter {args.common} -idirafter {args.soc}',
        f'KCFLAGS=-Wno-error -include {args.conf}',
    ]
    proc = subprocess.run(cmd, stdin=subprocess.DEVNULL,
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return name, proc.returncode


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--plan', required=True, type=Path)
    parser.add_argument('--tree', required=True, type=Path)
    parser.add_argument('--pass-dir', required=True, type=Path)
    parser.add_argument('--work', required=True, type=Path)
    parser.add_argument('--common', required=True, type=Path)
    parser.add_argument('--soc', required=True, type=Path)
    parser.add_argument('--out-gki', required=True, type=Path)
    parser.add_argument('--conf', required=True, type=Path)
    parser.add_argument('--shard', required=True, type=int)
    parser.add_argument('--total', required=True, type=int)
    parser.add_argument('--jobs', required=True, type=int)
    parser.add_argument('--jobserver', default='')
    args = parser.parse_args()

    if not (0 <= args.shard < args.total):
        raise ValueError(f'bad shard {args.shard}/{args.total}')

    plan = []
    for line in args.plan.read_text(encoding='utf-8').splitlines():
        if not line.strip():
            continue
        name, pkg, base = line.split('|')[:3]
        plan.append((name, pkg, base, target_weight(args.tree, pkg, base)))

    mine = assign_shards(plan, args.total)[args.shard]
    weight = sum(x[3] for x in mine)
    start = time.monotonic()
    ok = fail = 0
    jobs = max(1, args.jobs)
    if len(mine) <= 1:
        workers, per_target_jobs = 1, jobs
    else:
        per_target_jobs = 2 if jobs >= 2 else 1
        workers = max(1, jobs // per_target_jobs)
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futs = [pool.submit(compile_one, args, name, pkg, base, per_target_jobs)
                for name, pkg, base, _ in mine]
        for fut in as_completed(futs):
            _, rc = fut.result()
            if rc == 0:
                ok += 1
            else:
                fail += 1
    elapsed = int(time.monotonic() - start)
    summary = f'Vendor seed shard {args.shard}/{args.total}: {len(mine)} targets (weight {weight}), {ok} ok / {fail} failed in {elapsed}s\n'
    print(summary, end='')
    summary_path = os.environ.get('GITHUB_STEP_SUMMARY')
    if summary_path:
        with open(summary_path, 'a', encoding='utf-8') as f:
            f.write(summary)


if __name__ == '__main__':
    main()
