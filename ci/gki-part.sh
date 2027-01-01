#!/usr/bin/env bash
# Build real Kbuild subtrees, leaving the complete build, modpost and link to kernel.
set -eo pipefail
part=${1:?gki-part: a section is required}
start=$SECONDS
case $part in
  net|fs|base|arch|devices|platform) ;;
  *) echo "gki-part: unknown part $part" >&2; exit 1 ;;
esac
source scripts/env.sh
bash "$ROOT/tools/prep_common.sh"
bash "$ROOT/tools/config_gki.sh" "$C" "$O"
optional() {
  if grep -Eq "^CONFIG_$1=[ym]$" "$O/.config"; then targets+=("$2"); fi
}
case $part in
  net) targets=(net/) ;;
  fs)
    targets=(fs/ block/ sound/)
    optional IO_URING io_uring/ ;;
  base)
    targets=(kernel/ mm/ crypto/ drivers/virtio/ drivers/irqchip/)
    optional THERMAL drivers/thermal/
    optional OF drivers/of/ ;;
  arch) targets=(arch/arm64/ lib/ security/) ;;
  devices)
    targets=(drivers/usb/ drivers/gpu/ drivers/net/ drivers/media/ drivers/tty/
             drivers/scsi/ drivers/ufs/ drivers/iommu/)
    optional INPUT drivers/input/
    optional HID_SUPPORT drivers/hid/ ;;
  platform)
    targets=(drivers/firmware/ drivers/clk/ drivers/base/ drivers/pci/ drivers/kernelsu/
             drivers/mmc/ drivers/soc/ drivers/android/ drivers/char/ drivers/block/
             drivers/power/ drivers/i2c/ drivers/nvme/)
    optional MD drivers/md/
    optional DMA_SHARED_BUFFER drivers/dma-buf/ ;;
esac
log="$ROOT/out/gki-$part.log"
# KernelSU depends on SELinux's generated headers, just as in build_gki.sh.
{ "${KMAKE[@]}" "${AFDO[@]}" -j"$J" security/selinux/ &&
  "${KMAKE[@]}" "${AFDO[@]}" -j"$J" "${targets[@]}"; } > "$log" 2>&1 || {
  tail -n 60 "$log"
  exit 1
}
{
  echo "GKI $part: $((SECONDS - start)) seconds on $J CPUs"
  ccache --show-stats
} | tee -a "$GITHUB_STEP_SUMMARY"
