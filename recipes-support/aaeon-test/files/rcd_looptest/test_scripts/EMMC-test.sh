#!/bin/bash
# Shared non-destructive filesystem test; existing mountpoints are never unmounted.
set -o pipefail
DIR=$(cd -- "$(dirname -- "$0")" && pwd) || exit 2
loop=${1:-1}; [[ $loop =~ ^[0-9]+$ ]] || loop=1
config=${2:-defconfig.json}
mkdir -p output/emmc || exit 1
log="output/emmc/loop_${loop}_emmc.log"
if [[ $EUID == 0 ]]; then runner=(python3); else runner=(sudo python3); fi
"${runner[@]}" "$DIR/storage_test.py" EMMC "$config" 2>&1 | tee -a "$log"
rc=${PIPESTATUS[0]}
case $rc in
 0) result=PASS;; 1) result=TXT_CREATE_FAIL;; 2) result=DEV_NOT_FOUND;; 3) result=MOUNT_FAIL;;
 4) result=CP_FAIL;; 5) result=UMOUNT_FAIL;; 6) result=TXT_DIFF_ERROR;; *) result=FAIL;;
esac
if (( rc != 0 )); then printf '[ERROR] %s: EMMC_FAIL - %s\n' "$(date +%Y-%m-%d_%H-%M-%S)" "$result" | tee -a "$log"; fi
printf "EMMC [%s]\n" "$result" | tee -a "$log"
exit "$rc"
