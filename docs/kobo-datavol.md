# Kobo optional data volume (4GB + 4GB)

The VeraDroid system image (`veradroid-sys.img`) lives on Kobo's FAT32
onboard partition, so it cannot exceed the FAT32 single-file limit
(4095 MiB, enforced as `ST_FATCAP` in `boot/lib/storage.sh`).

The optional data volume adds a second ext4 image below the same limit:

```text
veradroid-sys.img    4095 MiB  Android system + app-private data
veradroid-data1.img  4095 MiB  mounted over /data/media/0 (shared storage)
```

WeRead offline books under `Android/data/com.tencent.weread*`, Libby
external downloads, `Books/`, and `Download/` therefore get their own
4 GiB ext4 volume. Android still reports the system volume separately;
this is not a single 8 GiB `/data`.

## Enable

Stop VeraDroid (return to Nickel/KOReader), then over SSH/telnet:

```sh
sh /mnt/onboard/.adds/Veradroid-LibraColour/boot/setup-datavol.sh --status
sh /mnt/onboard/.adds/Veradroid-LibraColour/boot/setup-datavol.sh
```

Setup refuses to run while Android is running, requires the image size
plus 256 MiB free on `/mnt/onboard`, formats the image with the bundled
`mke2fs`, migrates the existing `/data/media/0` contents into it, and
writes `DATA_VOLUMES=1` to `datavol.conf`. The original media directory
inside the system image is left untouched.

## Disable / roll back

```sh
sh /mnt/onboard/.adds/Veradroid-LibraColour/boot/setup-datavol.sh --disable
```

This only flips the config switch; the image is kept. Android then sees
the original media directory again. Re-running setup without arguments
re-enables the existing image without re-migrating.

## Boot behaviour

- `storage_mount()` mounts the data volume after the system image and
  runs `e2fsck -p` first (retrying with `-y` on serious errors).
- If the volume is enabled but missing or unmountable, boot fails closed
  instead of silently writing to the small underlying directory.
- `container.sh` bind-mounts the volume over `/data/media/0` before
  Android init starts, and `dv_mount()` also bind-mounts it over the
  host path `$SYS/data/media/0`, so host helpers (.upload staging,
  Screensaver, appdirs, screenshots, webadmin) see the same files
  Android sees instead of the stale underlying directory. Setup
  disables that host bind while migrating (`DV_HOST_BIND=0`), since
  the host path is the migration source.
- `storage_umount()` unmounts the data volume and detaches its loop
  device before the system image, so USB mass-storage export sees no
  lingering mounts.

## Future expansion

Additional volumes can follow the same pattern (for example a third
image over `/data/media/0/Books`) to reach roughly 16 GiB total across
mount points, still without repartitioning.
