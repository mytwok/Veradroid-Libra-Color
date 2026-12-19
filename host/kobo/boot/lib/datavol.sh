# SPDX-License-Identifier: GPL-3.0-or-later
# Optional ext4 data volume for Kobo.
#
# The system image lives on the FAT32 onboard partition, so it can never
# exceed the FAT32 single-file limit (4095 MiB in storage.sh).  A second
# ext4 image, also below that limit, is mounted over Android's shared
# storage (/data/media/0).  This gives a 4 GiB system volume plus a
# 4 GiB data volume without repartitioning the device.
#
# Disabled unless $VD/datavol.conf contains DATA_VOLUMES=1.  Create and
# enable it with boot/setup-datavol.sh while Android is stopped.

DV_CONF=${DV_CONF:-$VD/datavol.conf}
DV_IMG=${DV_IMG:-$VD/veradroid-data1.img}
DV_MP=${DV_MP:-$VD/.data1}
# Host-side path of Android shared storage.  When the volume is enabled,
# dv_mount also bind-mounts it here (host namespace), so host helpers
# that read/write $SYS/data/media/0/... (.upload staging, Screensaver,
# appdirs, screenshots, webadmin) see the same files Android sees
# instead of the stale underlying directory in the system image.
DV_MEDIA0=${DV_MEDIA0:-$SYS/data/media/0}

dv_enabled() {
    [ -f "$DV_CONF" ] && grep -qx 'DATA_VOLUMES=1' "$DV_CONF" 2>/dev/null
}

dv_loops() {
    base=${DV_IMG##*/}
    for b in /sys/block/loop*/loop/backing_file; do
        case "$(cat "$b" 2>/dev/null)" in
            *"$base") d=${b%/loop/backing_file}; echo "${d##*/}" ;;
        esac
    done
}

dv_mounted() {
    grep -q " $DV_MP " /proc/mounts 2>/dev/null
}

dv_host_bound() {
    grep -q " $DV_MEDIA0 " /proc/mounts 2>/dev/null
}

# Bind the mounted volume over the host media path.  setup-datavol.sh
# sets DV_HOST_BIND=0 while migrating, because there $DV_MEDIA0 is the
# migration source and must stay visible.
dv_host_bind() {
    [ "${DV_HOST_BIND:-1}" = 0 ] && return 0
    [ -d "$SYS/data" ] || return 0
    dv_host_bound && return 0
    mkdir -p "$DV_MEDIA0" 2>/dev/null || return 1
    mount --bind "$DV_MP" "$DV_MEDIA0" 2>/dev/null || return 1
    mount -o remount,bind,nosuid,nodev,noatime "$DV_MEDIA0" 2>/dev/null || true
    t "datavol: bind-mounted over host $DV_MEDIA0"
    return 0
}

# Mount the data volume on the host.  container.sh bind-mounts $DV_MP
# over $R/data/media/0 inside the Android mount namespace.
# Fail closed: if the volume is enabled but cannot be mounted, Android
# must not start and silently write to the small underlying directory.
dv_mount() {
    dv_enabled || return 0
    if [ ! -f "$DV_IMG" ]; then
        t "datavol: enabled but $DV_IMG is missing; refusing to start"
        return 1
    fi
    if dv_mounted; then
        dv_host_bind
        return $?
    fi
    mkdir -p "$DV_MP" "$VD/logs" 2>/dev/null || return 1

    # Detach stale loop devices left by an interrupted shutdown.
    i=0
    while [ -n "$(dv_loops)" ]; do
        for l in $(dv_loops); do losetup -d "$(loop_dev "$l")" 2>/dev/null; done
        [ -z "$(dv_loops)" ] && break
        i=$((i + 1))
        [ $i -ge 25 ] && { t "datavol: stale loop device still attached"; return 1; }
        usleep 200000
    done

    ef=$(e2fsck_bin 2>/dev/null || true)
    if [ -n "$ef" ]; then
        "$ef" -p "$DV_IMG" >"$VD/logs/datavol-fsck.log" 2>&1; rc=$?
        if [ $rc -ge 4 ]; then
            echo "-- e2fsck -p rc=$rc, retry with -y" >>"$VD/logs/datavol-fsck.log"
            "$ef" -y "$DV_IMG" >>"$VD/logs/datavol-fsck.log" 2>&1; rc=$?
        fi
        echo "-- $(date) e2fsck rc=$rc" >>"$VD/logs/datavol-fsck.log"
        [ $rc -lt 4 ] || { t "datavol: e2fsck failed rc=$rc"; return 1; }
    fi

    loop_mount "$DV_IMG" "$DV_MP" || { t "datavol: mount failed"; return 1; }
    mkdir -p "$DV_MP/Books" "$DV_MP/Android/data" "$DV_MP/Android/obb" \
             "$DV_MP/WeRead" "$DV_MP/Download" 2>/dev/null || true
    # Android/data must be writable or apps cannot create their external
    # dirs (WeRead offline books live there); afterboot.sh does the same
    # chmod on the system-image copy, which the volume replaces.
    chmod 777 "$DV_MP" "$DV_MP/Books" "$DV_MP/Android" "$DV_MP/Android/data" \
              "$DV_MP/Android/obb" "$DV_MP/WeRead" "$DV_MP/Download" 2>/dev/null || true
    t "datavol: mounted $DV_IMG on $DV_MP"
    dv_host_bind || { t "datavol: host bind over $DV_MEDIA0 failed"; dv_umount; return 1; }
    return 0
}

dv_umount() {
    # Host bind first, then the volume itself; either may be absent
    # (setup runs without the bind, stop.sh may have lazy-unmounted it).
    if dv_host_bound; then
        sync
        i=0
        while ! umount "$DV_MEDIA0" 2>/dev/null; do
            i=$((i + 1))
            [ $i -ge 25 ] && { t "datavol: $DV_MEDIA0 still busy, left bound"; return 1; }
            usleep 200000
        done
    fi
    dv_mounted || {
        for l in $(dv_loops); do losetup -d "$(loop_dev "$l")" 2>/dev/null || true; done
        return 0
    }
    sync
    i=0
    while ! umount "$DV_MP" 2>/dev/null; do
        i=$((i + 1))
        [ $i -ge 25 ] && { t "datavol: $DV_MP still busy, left mounted"; return 1; }
        usleep 200000
    done
    for l in $(dv_loops); do losetup -d "$(loop_dev "$l")" 2>/dev/null || true; done
    return 0
}
