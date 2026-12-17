#!/usr/bin/env bash
set -euo pipefail
# Pack a bootable UEFI GPT USB/SSD disk image holding one FAT32 ESP:
#   Protective MBR + Primary/Backup GPT
#   Partition 1 (1 MiB .. +ESP MiB): FAT32 ESP with /EFI/BOOT/BOOTX64.EFI
#
# This is the media.sh layout, written to a whole-disk image instead of a
# bare ESP, and it is deliberately payload-free. qwen35/pack_usb.sh is the
# other packer and it is NVIDIA/Qwen3.5-specific: it writes an ASMLGGUF
# superblock past the ESP and that superblock is only read by
# drivers/nvidia_ga10x/ga10x_qwen35.inc. A target whose firmware is linked
# into the image - amd-rdna3 embeds its 9 gfx1100 blobs, amd-polaris10 its
# microcode - has nothing to put there, and loader.asm embeds a FAT manifest
# only under %ifdef GPU_HAS_NVIDIA_DRIVER, so there is no MODEL.DAT to find.
# A GPU driver that streams no payload needs only the ESP.
#
# Usage: tests/pack_esp_usb.sh <BOOTX64.EFI> <out.img> [esp_mib]
#   esp_mib defaults to 64, which is roomy for a 2.2 MiB image and leaves the
#   stick usable for other files.
#
# Write to a stick:
#   sudo dd if=<out.img> of=/dev/sdX bs=4M status=progress conv=fsync

EFI="${1:-}"
OUT="${2:-}"
ESP_MIB="${3:-64}"
if [[ -z "$EFI" || -z "$OUT" ]]; then
    echo "Usage: $0 <BOOTX64.EFI> <out.img> [esp_mib]" >&2
    exit 1
fi
[[ -f "$EFI" ]] || { echo "no such EFI: $EFI" >&2; exit 1; }
[[ "$ESP_MIB" =~ ^[0-9]+$ && "$ESP_MIB" -ge 32 ]] || {
    echo "esp_mib must be an integer >= 32" >&2; exit 1; }

command -v mkfs.fat >/dev/null || { echo "need mkfs.fat (dosfstools)" >&2; exit 1; }
command -v mmd >/dev/null && command -v mcopy >/dev/null || {
    echo "need mmd and mcopy (mtools)" >&2; exit 1; }
command -v sfdisk >/dev/null || { echo "need sfdisk (util-linux)" >&2; exit 1; }

OUT="$(realpath -m "$OUT")"
ESP_IMG="$(mktemp -u "${TMPDIR:-/tmp}/esp-XXXXXX.img")"
trap 'rm -f "$ESP_IMG"' EXIT

# 1. FAT32 ESP with the loader at the fallback path UEFI boots unprompted.
# mkfs.fat needs the size in 512-byte sectors, so build the exact count and
# let truncate make the file that size; a sparse file is fine because mkfs
# writes its own metadata and mtools only touches the FAT and directory area.
ESP_BYTES=$((ESP_MIB * 1024 * 1024))
ESP_SECTORS=$((ESP_BYTES / 512))
truncate -s "$ESP_BYTES" "$ESP_IMG"
mkfs.fat -F 32 -n LLMASPESP "$ESP_IMG" >/dev/null
mmd -i "$ESP_IMG" ::/EFI ::/EFI/BOOT
mcopy -i "$ESP_IMG" "$EFI" ::/EFI/BOOT/BOOTX64.EFI

# 2. Whole-disk GPT. The ESP starts at LBA 2048 (1 MiB) so the partition is
# aligned for every flash page size, and 1 MiB of tail is left for the backup
# table, which is what sfdisk wants for its own last-lba.
DISK_BYTES=$((ESP_BYTES + 2 * 1024 * 1024))
rm -f "$OUT"
truncate -s "$DISK_BYTES" "$OUT"
sfdisk --quiet --force "$OUT" <<EOF
label: gpt
first-lba: 2048
start=2048, size=${ESP_MIB}M, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="LLM_ASM_ESP"
EOF

# 3. Drop the FAT image into partition 1. sfdisk wrote only the tables, so the
# partition content goes in at the same offset the table claims.
dd if="$ESP_IMG" of="$OUT" bs=1M seek=1 conv=notrunc status=none

echo "Built UEFI GPT USB image $OUT ($((DISK_BYTES / 1024 / 1024)) MiB):"
echo "  ESP: ${ESP_MIB} MiB at 1 MiB, FAT32, /EFI/BOOT/BOOTX64.EFI"
echo "  loader: $EFI ($(stat -c %s "$EFI") bytes)"
echo "  sha256: $(sha256sum "$EFI" | cut -d' ' -f1)"
echo "Write it with: sudo dd if=$OUT of=/dev/sdX bs=4M status=progress conv=fsync"
