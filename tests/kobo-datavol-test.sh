#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Static checks for the optional Kobo ext4 data volume (4GB + 4GB).
set -eu
TOP=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
FAIL=0
ok() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
has() { grep -q "$2" "$TOP/$1"; }

for f in host/kobo/boot/lib/datavol.sh host/kobo/boot/setup-datavol.sh \
         host/kobo/boot/lib/common.sh host/kobo/boot/lib/container.sh \
         host/kobo/boot/veradroid.sh host/kobo/boot/stop.sh host/kobo/boot/resize.sh; do
    sh -n "$TOP/$f" && ok "sh -n $f" || fail "sh -n $f"
done

has host/kobo/boot/lib/datavol.sh 'DATA_VOLUMES=1' \
    && ok "data volume is opt-in via datavol.conf" || fail "opt-in switch missing"
has host/kobo/boot/setup-datavol.sh '4095' \
    && ok "setup caps image at FAT32 limit" || fail "FAT32 cap missing in setup"
has host/kobo/boot/setup-datavol.sh 'cp -a "$SRC"/. "$DV_MP"/' \
    && ok "setup migrates existing shared storage" || fail "migration missing"
has host/kobo/boot/lib/common.sh 'dv_mount' \
    && has host/kobo/boot/lib/common.sh 'dv_umount' \
    && ok "storage mount/umount handle data volume" || fail "common.sh wiring missing"
has host/kobo/boot/lib/container.sh 'mount --bind "$DV_MP" "$R/data/media/0"' \
    && ok "container binds data volume over /data/media/0" || fail "container bind missing"
has host/kobo/boot/veradroid.sh 'storage datavol webadmin' \
    && has host/kobo/boot/stop.sh 'input network datavol' \
    && ok "launcher and stop load datavol module" || fail "module loading missing"
has host/kobo/boot/lib/datavol.sh 'refusing to start' \
    && ok "enabled-but-missing volume fails closed" || fail "fail-closed guard missing"
has host/kobo/boot/lib/datavol.sh 'mount --bind "$DV_MP" "$DV_MEDIA0"' \
    && ok "host media path bind-mounted to volume" || fail "host media bind missing"
has host/kobo/boot/setup-datavol.sh 'DV_HOST_BIND=0' \
    && ok "setup migrates without host bind hiding source" || fail "setup host-bind guard missing"
has host/kobo/boot/lib/datavol.sh 'chmod 777 "$DV_MP" "$DV_MP/Books" "$DV_MP/Android"' \
    && ok "Android/data parents writable on volume" || fail "Android/data chmod missing"
has host/kobo/boot/setup-datavol.sh 'migration copy failed; not enabling' \
    && ok "failed migration does not enable volume" || fail "migration failure guard missing"

[ "$FAIL" -eq 0 ] || exit 1
echo "All datavol checks passed."
