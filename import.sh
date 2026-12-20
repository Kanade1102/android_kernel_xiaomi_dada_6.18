#!/usr/bin/env bash
set -euo pipefail
# Only run in the disposable Actions checkout. Keep Windows worktrees small.
[[ ${GITHUB_ACTIONS:-} == true && $PWD == "$GITHUB_WORKSPACE" ]]
for tree in port mi xiaomi devicetree; do
    printf '%s\t%s\t%s\n' "$tree" "$(git -C "$tree" remote get-url origin)" "$(git -C "$tree" rev-parse HEAD)" >> sources.lock
done
# These options are disabled for dada. Do not import their unused repositories.
sed -e '/^# KernelSU: the official one/,/^nomount_pid=/d' -e '/"src\/fgetpriority|/d' -e 's/ "\$ksu_pid" "\$nomount_pid"//' port/scripts/fetch.sh > port/scripts/import-inputs.sh
bash port/scripts/import-inputs.sh
rm port/scripts/import-inputs.sh
sed -i '/^# KernelSU built in:/,/^echo "KernelSU:/d; /^# NoMount built in/,/^echo "fgetpriority:/d' port/tools/prep_common.sh
bash -n port/tools/prep_common.sh
cat port/src/pins.lock >> sources.lock
test -s port/src/common/Makefile
test -s port/src/soc/Makefile
test -d devicetree/qcom
# Plain tracked files, not gitlinks. Push in batches below GitHub's pack limit.
find port mi xiaomi devicetree -name .git -prune -exec rm -rf -- {} +
git config user.name github-actions[bot]
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
git switch --orphan kernel-source
git config core.autocrlf false
for tree in port/src/common port/src/soc port/src/mods8850 port/src/mods8750 port/ref_8550 .; do
    git add -f -- "$tree"
    git commit -q -m "Import pinned kernel inputs: $tree"
    git push origin HEAD:refs/heads/kernel-source
done
