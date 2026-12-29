#!/bin/bash
# uCOM-IMX95: SD -> eMMC, fresh partition table + dd boot + rsync rootfs.
# Default devices deliberately fixed to this board's Linux enumeration.
set -Eeuo pipefail
export LC_ALL=C
SRC=/dev/mmcblk1
DST=/dev/mmcblk0
S1=${SRC}p1; S2=${SRC}p2
D1=${DST}p1; D2=${DST}p2
OFFSET=64                         # 512-byte sectors = 32 KiB
DEFAULT_IMAGE=/usr/share/aaeon/bootloader/imx-boot.bin
ALLOW_LIVE=1; YES=0; PLAN=0; IMAGE=$DEFAULT_IMAGE; RAW_COPY=0; WORK=''
PHASE=preflight

usage() {
    cat <<'HELP'
Usage: bash imx95-sd-to-emmc.sh [options]
  --dry-run           Read-only preflight; show proposed layout and exit.
  --allow-live        Permit copying a writable SD rootfs (default; not a snapshot).
  --require-ro        Require the SD rootfs to be mounted read-only.
  --imx-boot FILE     Override the default eMMC-user-area-compatible image:
                      /usr/share/aaeon/bootloader/imx-boot.bin
  --copy-sd-raw       Explicitly copy SD raw area [32 KiB, partition 1)
                      instead of using an image (may include old environment).
  --yes               Skip the interactive destructive-operation prompt.
  -h, --help          Show help.
Source /dev/mmcblk1 (SD); destination /dev/mmcblk0 (eMMC).
Bootloader is written to the eMMC user area at 32 KiB, not boot0/boot1.
Requires root, GNU dd, util-linux tools, rsync with ACL/xattr support,
e2fsprogs, dosfstools, mmc-utils. Run from Debug UART.
HELP
}
log() { printf '\n[%s] %s\n' "$PHASE" "$*"; }
die() { printf 'ERROR [%s]: %s\n' "$PHASE" "$*" >&2; exit 1; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
cleanup() {
    local rc=$?
    trap - EXIT
    if [[ -n $WORK ]]; then
        for p in "$WORK/boot" "$WORK/root"; do
            if mountpoint -q "$p"; then
                umount "$p" || { warn "Could not unmount $p"; rc=1; }
            fi
        done
        # Never recursively remove a directory that might still be mounted.
        rmdir "$WORK/boot" "$WORK/root" "$WORK" 2>/dev/null || true
    fi
    if (( rc != 0 )); then
        if [[ $PHASE == preflight ]]; then
            warn 'Preflight failed; no destination disk data was modified by this run.'
        else
            warn "Migration failed at $PHASE; do not boot the incomplete eMMC."
        fi
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'printf "ERROR: line %s, status %s\n" "$LINENO" "$?" >&2' ERR
while (( $# )); do
    case $1 in
        --dry-run) PLAN=1;;
        --allow-live) ALLOW_LIVE=1;;
        --require-ro) ALLOW_LIVE=0;;
        --yes) YES=1;;
        --imx-boot) [[ $# -ge 2 && -n ${2:-} && $2 != --* ]] || die 'Missing imx-boot path'; IMAGE=$2; RAW_COPY=0; shift;;
        --copy-sd-raw) RAW_COPY=1; IMAGE='';;
        -h|--help) usage; exit 0;;
        *) die "Unknown option: $1";;
    esac
    shift
done
[[ $EUID == 0 ]] || die 'Run as root.'
for c in awk blkid blockdev cat chmod cmp cp dd df e2fsck findmnt fsck.vfat grep lsblk mkdir mkfs.ext4 mmc mount mountpoint mktemp readlink rm rmdir rsync sfdisk sleep stat sync umount wipefs; do
    command -v "$c" >/dev/null || die "Missing command: $c"
done
DD_VERSION=$(dd --version 2>/dev/null) || die 'GNU coreutils dd required.'
[[ $DD_VERSION == *coreutils* ]] || die 'GNU coreutils dd required.'
RSYNC_VERSION=$(rsync --version)
[[ $RSYNC_VERSION != *'no ACLs'* && $RSYNC_VERSION != *'no xattrs'* ]] || die 'rsync must support ACLs and xattrs.'
RSYNC_HELP=$(rsync --help)
[[ $RSYNC_HELP == *--acls* && $RSYNC_HELP == *--xattrs* ]] || die 'rsync must support -A and -X.'
for d in "$SRC" "$DST" "$S1" "$S2"; do [[ -b $d ]] || die "Not a block device: $d"; done
[[ $(cat /sys/class/block/mmcblk1/device/type) == SD ]] || die "$SRC is not an SD card."
[[ $(cat /sys/class/block/mmcblk0/device/type) == MMC ]] || die "$DST is not MMC."
[[ -b ${DST}boot0 && -b ${DST}boot1 ]] || die 'eMMC hardware boot partitions not found.'
[[ $(blockdev --getro "$DST") == 0 ]] || die 'eMMC is read-only.'
[[ $(blockdev --getss "$SRC") == 512 && $(blockdev --getss "$DST") == 512 ]] || die 'Only 512-byte logical sectors supported.'
# Match kernel mount records by major:minor, never by display-formatted findmnt
# output, UUID, label, or /dev/root aliases. mountinfo fields are whitespace
# delimited, with spaces in path names escaped by the kernel.
mm() { cat "/sys/class/block/${1##*/}/dev"; }
mount_field() {
    local target=$1 field=$2
    awk -v t="$target" -v f="$field" '
        $5==t { n++; value=$f }
        END { if (n != 1) exit 1; print value }
    ' /proc/self/mountinfo
}
mounts_of() { awk -v m="$(mm "$1")" '$3==m {print $5}' /proc/self/mountinfo; }
assert_mount_device() {
    local target=$1 device=$2 actual expected
    actual=$(mount_field "$target" 3) || die "Cannot uniquely identify mount at $target."
    expected=$(mm "$device") || die "Cannot read device number for $device."
    [[ $actual == "$expected" ]] || die "Mount $target is not $device (actual $actual, expected $expected)."
}
root_options() { mount_field / 6; }
assert_unmounted() { [[ -z $(mounts_of "$1") ]] || die "$1 is mounted; disable automount and retry."; }
unmount_device() {
    local d=$1 targets t
    targets=$(mounts_of "$d")
    while IFS= read -r t; do
        [[ -n $t ]] || continue
        [[ $t != / && $t != *\\* ]] || die "Refusing unsafe mount target: $t"
        umount -- "$t" || die "Cannot unmount $t"
    done <<< "$targets"
    assert_unmounted "$d"
}
assert_mount_device / "$S2"
[[ $(mount_field / 4) == / ]] || die 'Root must be the full SD filesystem.'
log "Rootfs verified: $S2 (major:minor $(mm "$S2"))"
ROOT_OPTS=$(root_options)
if [[ ,$ROOT_OPTS, != *,ro,* ]]; then
    if (( PLAN || ALLOW_LIVE )); then warn 'SD rootfs is writable; live rsync is not a consistent snapshot.'
    else die 'SD rootfs is writable and --require-ro is active. Remount / read-only or use the default live-copy mode.'; fi
fi
[[ $(blkid -p -s TYPE -o value "$S1") == vfat ]] || die 'Source boot partition must be vfat.'
[[ $(blkid -p -s TYPE -o value "$S2") == ext4 ]] || die 'Source root partition must be ext4.'
shopt -s nullglob
source_parts=(/sys/class/block/mmcblk1p*)
[[ ${#source_parts[@]} == 2 ]] || die 'Source must have exactly two partitions.'
PTTYPE=$(blkid -p -s PTTYPE -o value "$SRC")
[[ $PTTYPE == dos || $PTTYPE == gpt ]] || die "Unsupported partition table: $PTTYPE"
P1_START=$(cat /sys/class/block/mmcblk1p1/start)
P1_SIZE=$(cat /sys/class/block/mmcblk1p1/size)
P2_START=$(cat /sys/class/block/mmcblk1p2/start)
P2_SIZE=$(cat /sys/class/block/mmcblk1p2/size)
DST_SIZE=$(blockdev --getsz "$DST")
# util-linux sfdisk prints DOS types with %2x: e.g. " c" for FAT32 LBA.
# Normalize display padding and optional 0x prefix without guessing the type.
normalize_part_type() {
    local table=$1 raw=$2 value
    case $table in
        dos)
            [[ $raw =~ ^[[:space:]]*(0[xX])?([[:xdigit:]]{1,2})[[:space:]]*$ ]] || return 1
            value=${BASH_REMATCH[2]}
            # Exactly two hex digits avoids ambiguity with sfdisk type shortcuts.
            printf '%02x\n' "$((16#$value))"
            ;;
        gpt)
            [[ $raw =~ ^[[:space:]]*([[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12})[[:space:]]*$ ]] || return 1
            printf '%s\n' "${BASH_REMATCH[1],,}"
            ;;
        *) return 1;;
    esac
}
P1_TYPE_RAW=$(sfdisk --part-type "$SRC" 1) || die "Cannot read partition type for $S1."
P2_TYPE_RAW=$(sfdisk --part-type "$SRC" 2) || die "Cannot read partition type for $S2."
P1_TYPE=$(normalize_part_type "$PTTYPE" "$P1_TYPE_RAW") || die "Unexpected partition type for $S1 (table=$PTTYPE, raw=$(printf '%q' "$P1_TYPE_RAW"))."
P2_TYPE=$(normalize_part_type "$PTTYPE" "$P2_TYPE_RAW") || die "Unexpected partition type for $S2 (table=$PTTYPE, raw=$(printf '%q' "$P2_TYPE_RAW"))."
log "Partition table: $PTTYPE; $S1 type=$P1_TYPE; $S2 type=$P2_TYPE"
(( P1_START > OFFSET && P1_START + P1_SIZE <= P2_START )) || die 'Invalid source layout.'
# Conservative size requirement: destination must fit original partition 2 plus GPT margin.
(( DST_SIZE >= P2_START + P2_SIZE + 2048 )) || die 'Destination too small for this migration policy.'
RAW_COUNT=$((P1_START - OFFSET))
if (( ! RAW_COPY )); then
    [[ -f $IMAGE && -r $IMAGE ]] || die "imx-boot file is not readable: $IMAGE. Install the BSP bootloader package first."
    IMAGE=$(readlink -f "$IMAGE") || die 'Cannot resolve imx-boot path.'
    IMAGE_SIZE=$(stat -c %s "$IMAGE")
    (( IMAGE_SIZE > 0 && IMAGE_SIZE <= RAW_COUNT * 512 )) || die 'imx-boot does not fit reserved raw area.'
    [[ $(findmnt -rn -o MAJ:MIN -T "$IMAGE") == "$(mm "$S2")" || $(findmnt -rn -o FSTYPE -T "$IMAGE") == tmpfs ]] || die 'Place imx-boot on SD rootfs or tmpfs, not on the boot partition or destination.'
else
    command -v sha256sum >/dev/null || die 'Missing sha256sum for raw-copy verification.'
    warn 'Explicit raw-copy mode: SD reserved area may contain old bootloader data or U-Boot environment.'
fi
OLD_BOOT_UUID=$(blkid -p -s UUID -o value "$S1")
OLD_ROOT_UUID=$(blkid -p -s UUID -o value "$S2")
OLD_BOOT_PARTUUID=$(blkid -s PARTUUID -o value "$S1")
OLD_ROOT_PARTUUID=$(blkid -s PARTUUID -o value "$S2")
OLD_BOOT_LABEL=$(blkid -p -s LABEL -o value "$S1" || true)
OLD_ROOT_LABEL=$(blkid -p -s LABEL -o value "$S2" || true)
BOOTFLAG=''
SRC_DUMP=$(sfdisk -d "$SRC")
if [[ $PTTYPE == dos ]] && grep -Eq '^/dev/mmcblk1p1[[:space:]]*:.*bootable' <<< "$SRC_DUMP"; then BOOTFLAG=', bootable'; fi
# The default new GPT has 128 entries: sectors 0..33, safely before sector 64.
LAYOUT=$(printf 'label: %s\nunit: sectors\n\nstart=%s, size=%s, type=%s%s\nstart=%s, type=%s\n' "$PTTYPE" "$P1_START" "$P1_SIZE" "$P1_TYPE" "$BOOTFLAG" "$P2_START" "$P2_TYPE")
log 'Source and destination (read-only inspection)'
lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS "$SRC" "$DST"
printf '\nProposed sfdisk input for %s:\n%s\n' "$DST" "$LAYOUT"
printf 'Raw area: sector %s through %s (%s bytes)\n' "$OFFSET" "$((P1_START-1))" "$((RAW_COUNT*512))"
printf 'Boot partition: %s bytes; root partition: remaining space.\n' "$((P1_SIZE*512))"
if (( RAW_COPY )); then
    printf 'Bootloader source: SD raw area (%s bytes)\n' "$((RAW_COUNT*512))"
else
    printf 'Bootloader source: %s (%s bytes)\n' "$IMAGE" "$IMAGE_SIZE"
fi
printf 'Bootloader target: %s (User Area, offset %s bytes)\n' "$DST" "$((OFFSET*512))"
if (( PLAN )); then log 'Dry run complete. No disk data changed.'; exit 0; fi
if (( ! YES )); then
    invalid_attempts=0
    max_invalid_attempts=3
    while :; do
        printf '\nALL DATA ON %s WILL BE DESTROYED. Continue? [Y/n]: ' "$DST"
        # EOF is not an affirmative empty line. Preserve whitespace as input.
        IFS= read -r answer || die 'No confirmation (EOF or read error).'
        case "$answer" in
            ''|y|Y) break ;;
            n|N) die 'Cancelled.' ;;
            *)
                invalid_attempts=$((invalid_attempts + 1))
                remaining=$((max_invalid_attempts - invalid_attempts))
                if (( remaining == 0 )); then
                    die 'Too many invalid inputs (3). Cancelled.'
                fi
                printf 'Invalid input. Enter y, n, or press Enter. %s attempt(s) remaining.\n' "$remaining" >&2
                ;;
        esac
    done
fi

# Work under /run so a read-only source root is supported.
PHASE=prepare
[[ $(findmnt -rn -o FSTYPE -T /run) == tmpfs ]] || die '/run must be tmpfs.'
WORK=$(mktemp -d /run/imx95-migrate.XXXXXX)
mkdir "$WORK/root" "$WORK/boot"
# Refuse active swap and mapped-device holders on eMMC before any destructive write.
for p in "$DST" /dev/mmcblk0p* "${DST}boot0" "${DST}boot1"; do
    [[ -b $p ]] || continue
    holders=(/sys/class/block/${p##*/}/holders/*)
    (( ${#holders[@]} == 0 )) || die "$p has active device-mapper/other holders."
    while read -r swapdev _; do
        [[ $swapdev != Filename && -b $swapdev ]] || continue
        [[ $(readlink -f "$swapdev") != "$p" ]] || die "Active swap on $p. Run swapoff first."
    done < /proc/swaps
    unmount_device "$p"
done
unmount_device "$S1"
sync

PHASE=partition
log "Creating fresh $PTTYPE partition table on $DST"
assert_unmounted "$DST"
for p in /dev/mmcblk0p*; do [[ ! -b $p ]] || assert_unmounted "$p"; done
wipefs -a "$DST"
# Explicit start sectors retain the bootloader reservation. Last size omitted = remaining space.
printf '%s\n' "$LAYOUT" | sfdisk --wipe always --wipe-partitions always "$DST"
if command -v udevadm >/dev/null; then udevadm settle; fi
for ((i=0; i<15; i++)); do [[ ! -b $D1 || ! -b $D2 ]] || break; sleep 1; done
[[ -b $D1 && -b $D2 ]] || die 'New partitions did not appear.'
[[ $(cat /sys/class/block/mmcblk0p1/start) == "$P1_START" && $(cat /sys/class/block/mmcblk0p1/size) == "$P1_SIZE" && $(cat /sys/class/block/mmcblk0p2/start) == "$P2_START" ]] || die 'Kernel partition geometry does not match requested layout.'
(( $(blockdev --getsz "$D2") >= P2_SIZE )) || die 'New root partition is too small.'
sfdisk --verify "$DST"
D1_TYPE_RAW=$(sfdisk --part-type "$DST" 1) || die "Cannot read partition type for $D1."
D2_TYPE_RAW=$(sfdisk --part-type "$DST" 2) || die "Cannot read partition type for $D2."
D1_TYPE=$(normalize_part_type "$PTTYPE" "$D1_TYPE_RAW") || die "Invalid destination partition type for $D1."
D2_TYPE=$(normalize_part_type "$PTTYPE" "$D2_TYPE_RAW") || die "Invalid destination partition type for $D2."
[[ $D1_TYPE == "$P1_TYPE" && $D2_TYPE == "$P2_TYPE" ]] || die 'Destination partition types do not match source.'
unmount_device "$D1"; unmount_device "$D2"

PHASE=boot
log "Copying $S1 -> $D1"
unmount_device "$S1"; unmount_device "$D1"
[[ $(blockdev --getsize64 "$S1") == "$(blockdev --getsize64 "$D1")" ]] || die 'Boot partition sizes differ.'
dd if="$S1" of="$D1" bs=4M conv=fsync status=progress
cmp "$S1" "$D1"
assert_unmounted "$D1"
fsck.vfat -n "$D1"

PHASE=rootfs
log "Formatting $D2 and copying SD rootfs"
unmount_device "$D2"
mkfs.ext4 -F -L emmc-rootfs "$D2"
if command -v udevadm >/dev/null; then udevadm settle; fi
unmount_device "$D2"
mount "$D2" "$WORK/root"
assert_mount_device "$WORK/root" "$D2"
ROOT=$WORK/root
# Recheck source state immediately before copying, not only during preflight.
assert_mount_device / "$S2"
ROOT_OPTS=$(root_options)
if [[ ,$ROOT_OPTS, != *,ro,* ]] && (( ! ALLOW_LIVE )); then
    die 'Source rootfs became writable; refusing to copy.'
fi
RSYNC_ARGS=(-aHAXx --numeric-ids --info=progress2
    '--exclude=/dev/*' '--exclude=/proc/*' '--exclude=/sys/*'
    '--exclude=/run/*' '--exclude=/tmp/*' '--exclude=/lost+found')
rsync "${RSYNC_ARGS[@]}" / "$ROOT/"
# Second pass catches most changes during a live copy, but cannot make it atomic.
if [[ ,$ROOT_OPTS, != *,ro,* ]]; then
    log 'Live rootfs: second synchronization pass'
    sync
    rsync "${RSYNC_ARGS[@]}" --delete / "$ROOT/"
fi
mkdir -p "$ROOT"/{dev,proc,sys,run,tmp}
chmod 1777 "$ROOT/tmp"
[[ -d $ROOT/etc && ! -L $ROOT/etc && -d $ROOT/usr ]] || die 'Copied rootfs is incomplete.'

PHASE=configuration
log 'Updating copied fstab and text boot configuration'
NEW_BOOT_PARTUUID=$(blkid -c /dev/null -s PARTUUID -o value "$D1")
NEW_ROOT_PARTUUID=$(blkid -c /dev/null -s PARTUUID -o value "$D2")
[[ -n $NEW_BOOT_PARTUUID && -n $NEW_ROOT_PARTUUID && $NEW_BOOT_PARTUUID != "$OLD_BOOT_PARTUUID" && $NEW_ROOT_PARTUUID != "$OLD_ROOT_PARTUUID" ]] || die 'Destination PARTUUIDs must be new.'
# Preserve comments/other mounts; only change the root/boot entries or exact source identifiers.
# Never edit a symlink that might refer back to the running SD root.
FSTAB=$ROOT/etc/fstab
if [[ -f $FSTAB && ! -L $FSTAB ]]; then
    cp -p "$FSTAB" "$FSTAB.sd-backup"
    awk -v b="PARTUUID=$NEW_BOOT_PARTUUID" -v r="PARTUUID=$NEW_ROOT_PARTUUID" \
        -v bu="$OLD_BOOT_UUID" -v ru="$OLD_ROOT_UUID" -v bp="$OLD_BOOT_PARTUUID" -v rp="$OLD_ROOT_PARTUUID" '
        /^[[:space:]]*#/ || NF<2 {print; next}
        $2=="/" && ($3=="ext4" || $3=="auto") {$1=r; print; next}
        $1=="/dev/mmcblk1p1" || $1=="UUID="bu || $1=="PARTUUID="bp || ($2=="/boot" && $3=="vfat") {$1=b; print; next}
        $1=="/dev/mmcblk1p2" || $1=="UUID="ru || $1=="PARTUUID="rp {$1=r; print; next}
        {print}' "$FSTAB.sd-backup" > "$FSTAB"
else
    warn 'No regular /etc/fstab found; inspect target manually.'
fi
unmount_device "$D1"
mount "$D1" "$WORK/boot"
assert_mount_device "$WORK/boot" "$D1"
# Change only known source root= values; preserve unrelated recovery entries.
patch_boot_text() {
    local f=$1 tmp=$WORK/boot-text.tmp
    [[ -f $f && ! -L $f ]] || return 0
    awk -v new="root=PARTUUID=$NEW_ROOT_PARTUUID" -v uuid="$OLD_ROOT_UUID" \
        -v part="$OLD_ROOT_PARTUUID" -v label="$OLD_ROOT_LABEL" '
        /^[[:space:]]*#/ {print; next}
        { match($0,/^[[:space:]]*/); indent=substr($0,1,RLENGTH); changed=0; for(i=1;i<=NF;i++) if($i=="root=/dev/mmcblk1p2" || $i=="root=UUID="uuid || $i=="root=PARTUUID="part || (label!="" && $i=="root=LABEL="label)) {$i=new;changed=1}; if(changed) print indent $0; else print }
        ' "$f" > "$tmp"
    if ! cmp -s "$f" "$tmp"; then
        cp "$f" "$f.sd-backup"
        cat "$tmp" > "$f"
        printf 'Updated %s\n' "$f"
    fi
    rm -f "$tmp"
}
# Only known extlinux configurations. Binary boot.scr and custom environment are not patched.
for base in "$WORK/boot" "$ROOT/boot"; do
    [[ -d $base && ! -L $base && ! -L $base/extlinux ]] || continue
    patch_boot_text "$base/extlinux/extlinux.conf"
    patch_boot_text "$base/extlinux.conf"
    if [[ -f $base/boot.scr || -f $base/uEnv.txt ]]; then warn "Inspect custom boot configuration under $base before booting."; fi
done
printf 'Target boot PARTUUID: %s\nTarget root PARTUUID: %s\n' "$NEW_BOOT_PARTUUID" "$NEW_ROOT_PARTUUID"
[[ ! -f $FSTAB || -L $FSTAB ]] || cat "$FSTAB"
df -h "$ROOT"

PHASE=verify
log 'Unmounting and checking filesystems'
sync
umount "$WORK/boot"; umount "$ROOT"
assert_unmounted "$D1"; assert_unmounted "$D2"
fsck.vfat -n "$D1"
rc=0; e2fsck -f -n "$D2" || rc=$?
(( rc == 0 )) || die "e2fsck returned $rc; inspect target filesystem."
sfdisk --verify "$DST"

PHASE=imx-boot
log 'Flashing bootloader to eMMC user area at 32 KiB'
assert_mount_device / "$S2"
assert_unmounted "$DST"; assert_unmounted "$D1"; assert_unmounted "$D2"
[[ $(cat /sys/class/block/mmcblk0p1/start) == "$P1_START" ]] || die 'Destination boot partition start changed.'
if (( RAW_COPY )); then
    dd if="$SRC" of="$DST" bs=512 skip="$OFFSET" seek="$OFFSET" count="$RAW_COUNT" conv=fsync status=progress
    # Compare only the copied byte range, without writing temporary files.
    # cmp supports stdin; use bounded hashes for two device streams.
    SRC_HASH=$(dd if="$SRC" bs=512 skip="$OFFSET" count="$RAW_COUNT" status=none | sha256sum)
    DST_HASH=$(dd if="$DST" bs=512 skip="$OFFSET" count="$RAW_COUNT" status=none | sha256sum)
    [[ $SRC_HASH == "$DST_HASH" ]] || die 'Raw bootloader read-back verification failed.'
else
    [[ -f $IMAGE && -r $IMAGE ]] || die 'imx-boot disappeared before flashing.'
    [[ $(stat -c %s "$IMAGE") == "$IMAGE_SIZE" ]] || die 'imx-boot size changed after preflight.'
    (( OFFSET * 512 + IMAGE_SIZE <= P1_START * 512 )) || die 'imx-boot overlaps the first partition.'
    dd if="$IMAGE" of="$DST" bs=512 seek="$OFFSET" conv=fsync status=progress
    # Read exactly IMAGE_SIZE bytes starting at the bootloader offset.
    dd if="$DST" bs=512 skip="$OFFSET" iflag=count_bytes count="$IMAGE_SIZE" status=none | cmp "$IMAGE" - || die 'Bootloader read-back verification failed.'
fi
sync
sfdisk --verify "$DST"
log 'Bootloader read-back verification passed.'

PHASE=emmc-boot
log 'Selecting eMMC User Area boot (EXT_CSD PARTITION_CONFIG)'
mmc bootpart enable 7 0 "$DST"
mmc extcsd read "$DST" | grep -i -A 5 PARTITION_CONFIG
sync
PHASE=complete
lsblk -o NAME,SIZE,FSTYPE,UUID,PARTUUID,MOUNTPOINTS "$DST"
log 'Migration completed. No automatic reboot.'
printf 'Target Linux root: root=PARTUUID=%s rootwait rw\n' "$NEW_ROOT_PARTUUID"
printf 'Check U-Boot mmcdev/mmcroot/bootcmd and any boot.scr or uEnv.txt.\n'
printf 'Power off, remove SD, select hardware eMMC boot mode, then power on.\n'
if [[ ,$ROOT_OPTS, != *,ro,* ]]; then warn 'Live copy completed; filesystem integrity is checked, application consistency is not guaranteed.'; fi
