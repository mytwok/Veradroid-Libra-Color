#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Create/enable or disable the optional 4 GiB ext4 data volume.
#
# Usage (run on the Kobo while VeraDroid/Android is stopped):
#   sh setup-datavol.sh              create 4095 MiB volume, migrate media, enable
#   sh setup-datavol.sh --size-mb N  create with a different size (max 4095)
#   sh setup-datavol.sh --status     show current state
#   sh setup-datavol.sh --disable    stop using the volume (image is kept)
#
# Migration copies $SYS/data/media/0 into the new volume and leaves the
# original directory untouched, so --disable is a clean rollback.
set -eu

VD=${VD:-$(cd "$(dirname "$0")/.." && pwd)}
export VD
. "$VD/boot/lib/common.sh"
. "$VD/boot/lib/datavol.sh"

SIZE_MB=4095
ACTION=enable
while [ $# -gt 0 ]; do
    case "$1" in
        --size-mb) SIZE_MB=${2:?--size-mb needs a value}; shift 2 ;;
        --status) ACTION=status; shift ;;
        --disable) ACTION=disable; shift ;;
        *) echo "usage: setup-datavol.sh [--size-mb N|--status|--disable]" >&2; exit 2 ;;
    esac
done

case "$SIZE_MB" in ''|*[!0-9]*) echo "setup-datavol: size must be a number" >&2; exit 2 ;; esac
[ "$SIZE_MB" -ge 256 ] && [ "$SIZE_MB" -le 4095 ] || {
    echo "setup-datavol: size must be 256..4095 MiB (FAT32 single-file limit)" >&2; exit 2; }

status() {
    if dv_enabled; then echo "datavol: enabled"; else echo "datavol: disabled"; fi
    if [ -f "$DV_IMG" ]; then
        ls -lh "$DV_IMG"
    else
        echo "datavol: no image at $DV_IMG"
    fi
    df -h /mnt/onboard 2>/dev/null | tail -1 || true
}

[ "$ACTION" = status ] && { status; exit 0; }

# Never touch the images while Android is running.
p=$(cat "$W/pid" 2>/dev/null || true)
if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
    echo "setup-datavol: VeraDroid is running (pid $p); return to Kobo first" >&2
    exit 1
fi

if [ "$ACTION" = disable ]; then
    dv_umount || true
    printf 'DATA_VOLUMES=0\n' > "$DV_CONF.tmp" && mv -f "$DV_CONF.tmp" "$DV_CONF"
    sync
    echo "setup-datavol: disabled; $DV_IMG kept for rollback/re-enable"
    status
    exit 0
fi

[ -f "$SYSTEM_IMG" ] || { echo "setup-datavol: no system image at $SYSTEM_IMG" >&2; exit 1; }
[ -x "$VD/bin/mke2fs" ] || { echo "setup-datavol: missing $VD/bin/mke2fs" >&2; exit 1; }
# Note: common.sh mounts the system image as a side effect of being
# sourced (storage_mount at the end of common.sh), so $SYS being mounted
# here is expected and harmless -- Android itself is checked above.
# Only a mounted data volume means a previous run is still active.
if dv_mounted; then
    echo "setup-datavol: data volume is still mounted; stop VeraDroid first" >&2
    exit 1
fi

mkdir -p "$VD/logs" "$VD/state" "$DV_MP"

if [ ! -f "$DV_IMG" ]; then
    free_mb=$(df -kP /mnt/onboard 2>/dev/null | awk 'NR==2 { printf "%d", $4 / 1024 }')
    need_mb=$((SIZE_MB + 256))
    if [ -n "$free_mb" ] && [ "$free_mb" -lt "$need_mb" ] 2>/dev/null; then
        echo "setup-datavol: insufficient space (${free_mb}MB free, need ${need_mb}MB)" >&2
        exit 21
    fi
    echo "[setup-datavol] allocating ${SIZE_MB}MB ext4 image at $DV_IMG ..."
    rm -f "$DV_IMG.tmp"
    dd if=/dev/zero of="$DV_IMG.tmp" bs=1048576 count=0 seek="$SIZE_MB" 2>/dev/null || \
        dd if=/dev/zero of="$DV_IMG.tmp" bs=1048576 count="$SIZE_MB"
    echo "[setup-datavol] formatting ext4 ..."
    # Pass the size explicitly (1K blocks): on FAT32 the seek-created file
    # can report a smaller size to mke2fs, producing a tiny filesystem.
    "$VD/bin/mke2fs" -t ext4 -F -q -L vd-data1 -O ^metadata_csum,^64bit "$DV_IMG.tmp" $((SIZE_MB * 1024))
    mv -f "$DV_IMG.tmp" "$DV_IMG"
    sync
else
    echo "[setup-datavol] reusing existing $DV_IMG"
fi

# Mount both images and migrate shared storage.  The source directory is
# kept intact; only the config switch decides which copy Android sees.
SETUP_OK=
cleanup() {
    # A failed/interrupted first setup must not leave the volume enabled
    # with a half-migrated media directory: fall back to the original.
    if [ -z "$SETUP_OK" ] && [ ! -f "$DV_MP/.veradroid-datavol" ]; then
        printf 'DATA_VOLUMES=0\n' > "$DV_CONF.tmp" 2>/dev/null && \
            mv -f "$DV_CONF.tmp" "$DV_CONF" 2>/dev/null || true
    fi
    sync
    dv_umount 2>/dev/null || true
    umount "$SYS" 2>/dev/null || umount -l "$SYS" 2>/dev/null || true
    for l in $(img_loops); do losetup -d "$(loop_dev "$l")" 2>/dev/null || true; done
}
trap cleanup EXIT

mkdir -p "$SYS"
if ! grep -q " $SYS " /proc/mounts; then
    loop_mount "$SYSTEM_IMG" "$SYS" || { echo "setup-datavol: cannot mount system image" >&2; exit 1; }
fi
# Enable temporarily so dv_mount performs its normal fsck + mount path.
# DV_HOST_BIND=0: dv_mount must not bind the volume over $SYS/data/media/0
# here, that directory is the migration source below.
printf 'DATA_VOLUMES=1\n' > "$DV_CONF.tmp" && mv -f "$DV_CONF.tmp" "$DV_CONF"
DV_HOST_BIND=0
dv_mount || { echo "setup-datavol: cannot mount data volume" >&2; exit 1; }
DV_HOST_BIND=1

SRC="$SYS/data/media/0"
mkdir -p "$SRC" "$DV_MP/Books" "$DV_MP/Android/data" "$DV_MP/Android/obb" \
         "$DV_MP/WeRead" "$DV_MP/Download"
if [ ! -f "$DV_MP/.veradroid-datavol" ]; then
    echo "[setup-datavol] migrating $SRC -> data volume ..."
    # cp -a preserves ownership/permissions/symlinks on ext4.  The trailing
    # /. copies dotfiles too.  An empty source is fine.
    if ! cp -a "$SRC"/. "$DV_MP"/; then
        echo "setup-datavol: migration copy failed; not enabling" >&2
        exit 1
    fi
    src_n=$(find "$SRC" -type f 2>/dev/null | wc -l)
    dst_n=$(find "$DV_MP" -type f 2>/dev/null | wc -l)
    echo "[setup-datavol] source $src_n files, data volume $dst_n files"
    if [ "$dst_n" -lt "$src_n" ]; then
        echo "setup-datavol: migration looks incomplete; not enabling" >&2
        printf 'DATA_VOLUMES=0\n' > "$DV_CONF.tmp" && mv -f "$DV_CONF.tmp" "$DV_CONF"
        exit 1
    fi
    date '+%F %T' > "$DV_MP/.veradroid-datavol"
fi
chmod 777 "$DV_MP" "$DV_MP/Books" "$DV_MP/Android" "$DV_MP/Android/data" \
          "$DV_MP/Android/obb" "$DV_MP/WeRead" "$DV_MP/Download" 2>/dev/null || true
sync
SETUP_OK=1

trap - EXIT
cleanup
echo "[setup-datavol] done: system 4GB + data volume ${SIZE_MB}MB enabled"
echo "[setup-datavol] original media kept in system image; run with --disable to roll back"
status
