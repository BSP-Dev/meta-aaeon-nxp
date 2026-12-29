#!/bin/bash
if [[ $EUID == 0 ]]; then sudo() { "$@"; }; fi

# --------------------------------------
# USB test
# --------------------------------------

#########
# DEBUG (if define to enabled DEBUG mode)
# DEBUG=1
#########

loop=0
TEST_MSG="USB_TEST_MSG"
TEST_FILE="usb_test.txt"

# USB parameters
WAIT_TIMEOUT=60
USB2_NUM=0
USB3_NUM=0
USB2_THRESHOLD=0
USB3_THRESHOLD=0

USB2_LIST=()
USB3_LIST=()

#return case list
USB_PASS=0
TXT_CREATE_FAIL=1
DEV_NOT_FOUND=2
MOUNT_FAIL=3
CP_FAIL=4
UMOUNT_FAIL=5
TXT_DIFF_ERROR=6
USB_FAIL=7
DEV_NUM_NOT_MATCH=8
USB_FORMAT_FAIL=9
SPEED_TEST_FAIL=10
CONFIG_PARSE_FAIL=11

USB_TEST_RESULT=$USB_PASS

return_msg_str_list=\
"USB_PASS \
TXT_CREATE_FAIL \
DEV_NOT_FOUND \
MOUNT_FAIL \
CP_FAIL \
UMOUNT_FAIL \
TXT_DIFF_ERROR \
USB_FAIL \
DEV_NUM_NOT_MATCH \
USB_FORMAT_FAIL \
SPEED_TEST_FAIL \
CONFIG_PARSE_FAIL \
"
return_msg_str_list=($return_msg_str_list)

# USB device: read from defconfig.json
CONFIG_FILE="defconfig.json"

function check_disk_mounted()
{
  local source_dev="$1"
  local mount_point="$2"

  # Match the exact source device and target mount point.
  findmnt -rn -S "$source_dev" -M "$mount_point" >/dev/null 2>&1
}

function save_error_num_log()
{
  [ $1 != 0 ] && USB_TEST_RESULT=$USB_FAIL
  ts=$(date +"%Y-%m-%d_%H-%M-%S")
  msg="[ERROR] $ts: USB_FAIL - ${return_msg_str_list[$1]}"
  echo "$msg"
  echo "$msg" >> output/usb/loop_${loop}_usb.log
}

function save_text_log()
{
  echo $@
  echo "$@" >> output/usb/loop_${loop}_usb.log
}

function max_number()
{
  local a="$1"
  local b="$2"

  awk -v a="$a" -v b="$b" 'BEGIN { if ((a + 0) >= (b + 0)) print a; else print b; }'
}

function count_usb_list_items()
{
  local item
  local devnode
  local count=0

  # Receive array elements as positional arguments.
  # This avoids treating an array as one space-separated string.
  for item in "$@"; do
    devnode="${item%%|*}"

    if [ -n "$devnode" ] && [ -b "$devnode" ]; then
      count=$((count + 1))
    fi
  done

  echo "$count"
}

function wait_for_usb_devices()
{
  local timeout="$1"
  local elapsed=0
  local u2_count u3_count

  local spinner_index=0
  local show_spinner=0
  local spinner=('\' '|' '/' '-')

  if [ -t 1 ] && [[ -z "${DEBUG:-}" ]]; then
    show_spinner=1
  fi

  while [ "$elapsed" -lt "$timeout" ]; do
    scan_usb_storage_devices
    u2_count="$(count_usb_list_items "${USB2_LIST[@]}")"
    u3_count="$(count_usb_list_items "${USB3_LIST[@]}")"

    if [ "$show_spinner" -eq 1 ]; then
      printf '\r[INFO] Waiting for USB storage devices %s | USB2.0: %s/%s | USB3.0: %s/%s' \
        "${spinner[$spinner_index]}" \
        "$u2_count" "$USB2_NUM" \
        "$u3_count" "$USB3_NUM"

      spinner_index=$(( (spinner_index + 1) % ${#spinner[@]} ))
    fi

    if [[ -n "$DEBUG" ]]; then
      echo "DEBUG - USB2.0 count:$u2_count, USB3.0 count:$u3_count"
    fi

    if [ "$u2_count" -ge "$USB2_NUM" ] &&
       [ "$u3_count" -ge "$USB3_NUM" ]; then

      if [ "$show_spinner" -eq 1 ]; then
        printf '\r[INFO] USB devices ready | USB2.0: %s/%s | USB3.0: %s/%s%*s\n' \
          "$u2_count" "$USB2_NUM" "$u3_count" "$USB3_NUM" 20 ''
      fi

      return 0
    fi

    sleep 1
    elapsed=$((elapsed + 1))
  done

  scan_usb_storage_devices
  if [ "$show_spinner" -eq 1 ]; then
    u2_count="$(count_usb_list_items "${USB2_LIST[@]}")"
    u3_count="$(count_usb_list_items "${USB3_LIST[@]}")"
    printf '\r[WARN] USB wait timeout | USB2.0: %s/%s | USB3.0: %s/%s%*s\n' \
      "$u2_count" "$USB2_NUM" "$u3_count" "$USB3_NUM" 20 ''
  fi
  return 1
}

function get_usb_port_from_sysfs()
{
  local dev="$1"
  local name path

  name=$(basename "$dev")
  path=$(readlink -f "/sys/block/$name" 2>/dev/null || true)

  while [ -n "$path" ] && [ "$path" != "/" ]; do
    if [ -f "$path/busnum" ] && [ -f "$path/devpath" ]; then
      basename "$path"
      return 0
    fi
    path=$(dirname "$path")
  done

  echo "unknown"
  return 1
}

function get_usb_speed_from_sysfs()
{
  local dev="$1"
  local name path speed

  name=$(basename "$dev")
  path=$(readlink -f "/sys/block/$name" 2>/dev/null || true)

  while [ -n "$path" ] && [ "$path" != "/" ]; do
    if [ -f "$path/speed" ]; then
      speed=$(cat "$path/speed" 2>/dev/null || true)
      speed=${speed%%.*}
      if [[ "$speed" =~ ^[0-9]+$ ]]; then
        echo "$speed"
        return 0
      fi
    fi
    path=$(dirname "$path")
  done

  echo "0"
  return 1
}

function reset_usb_lists()
{
  USB2_LIST=()
  USB3_LIST=()
}

function scan_usb_storage_devices()
{
  local devnode speed port item

  reset_usb_lists

  # Dynamically enumerate all block devices whose transport is USB.
  # No assumption is made that USB storage starts from /dev/sda.
  while IFS= read -r devnode; do
    [ -n "$devnode" ] || continue
    [ -b "$devnode" ] || continue

    speed=$(get_usb_speed_from_sysfs "$devnode")
    port=$(get_usb_port_from_sysfs "$devnode")
    item="${devnode}|${port}|${speed}"

    if [[ -n "$DEBUG" ]]; then
      echo "DEBUG - USB device found: $item"
    fi
    # USB3 SuperSpeed is normally 5000 Mbps or above.
    # USB2 High-Speed is normally 480 Mbps.
    if [ "$speed" -ge 5000 ]; then
      USB3_LIST+=("$item")
    elif [ "$speed" -ge 480 ] && [ "$speed" -lt 5000 ]; then
      USB2_LIST+=("$item")
    else
      if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - Ignore unsupported/unknown USB speed: dev=$devnode speed=${speed}M"
      fi
    fi
  done < <(
    lsblk -dnpo NAME,TYPE,TRAN 2>/dev/null |
      awk '$2 == "disk" && $3 == "usb" { print $1 }'
  )

  if [ "${#USB2_LIST[@]}" -gt 0 ]; then
    mapfile -t USB2_LIST < <(
      printf '%s\n' "${USB2_LIST[@]}" |
        sort -t '|' -k2,2 -k1,1
    )
  fi

  if [ "${#USB3_LIST[@]}" -gt 0 ]; then
    mapfile -t USB3_LIST < <(
      printf '%s\n' "${USB3_LIST[@]}" |
        sort -t '|' -k2,2 -k1,1
    )
  fi
}

function parse_fio_speed()
{
  awk '
    /READ:/ && /bw=/ {
      for (i = 1; i <= NF; i++) {

        # Prefer decimal value inside parentheses after bw=
        # Example:
        # bw=6508KiB/s (6664kB/s),
        # bw=126MiB/s (132MB/s),
        if ($i ~ /^bw=/ && (i + 1) <= NF) {
          val = $(i + 1)

          # Keep only first parenthesized token
          # (6664kB/s),              -> 6664kB/s
          # (6664kB/s)(128MiB/...)   -> 6664kB/s
          gsub(/^\(/, "", val)
          sub(/\).*/, "", val)
          gsub(/,/, "", val)

          if (val ~ /^[0-9.]+MB\/s$/) {
            gsub(/MB\/s/, "", val)
            printf "%.1f\n", val + 0
            exit
          }

          if (val ~ /^[0-9.]+kB\/s$/) {
            gsub(/kB\/s/, "", val)
            printf "%.1f\n", (val + 0) / 1000
            exit
          }
        }

        # Fallback: parse bw= value directly
        # bw=6508KiB/s -> 6.7 MB/s
        # bw=91.1MiB/s -> 95.5 MB/s
        if ($i ~ /^bw=/) {
          val = $i
          sub(/^bw=/, "", val)
          gsub(/,/, "", val)

          if (val ~ /^[0-9.]+MiB\/s$/) {
            gsub(/MiB\/s/, "", val)
            printf "%.1f\n", (val + 0) * 1.048576
            exit
          }

          if (val ~ /^[0-9.]+KiB\/s$/) {
            gsub(/KiB\/s/, "", val)
            printf "%.1f\n", (val + 0) * 1024 / 1000000
            exit
          }

          if (val ~ /^[0-9.]+MB\/s$/) {
            gsub(/MB\/s/, "", val)
            printf "%.1f\n", val + 0
            exit
          }

          if (val ~ /^[0-9.]+kB\/s$/) {
            gsub(/kB\/s/, "", val)
            printf "%.1f\n", (val + 0) / 1000
            exit
          }
        }
      }
    }'
}

function speed_pass()
{
  local speed="$1"
  local threshold="$2"

  awk -v s="$speed" -v t="$threshold" 'BEGIN { exit !((s + 0) >= (t + 0)) }'
}

RUN_SPEED="0"
RUN_RESULT="Failed"

function run_fio_test()
{
  local devnode="$1"
  local threshold="$2"
  local type="$3"
  local port="$4"
  local bus_speed="$5"
  local out speed

  RUN_SPEED="0"
  RUN_RESULT="Failed"

  local size offset

  if [ "$type" = "USB2.0" ]; then
    bs="1M"
    size="128M"
    offset="1M"
  else
    bs="5M"
    size="1G"
    offset="1G"
  fi

  save_text_log "[TEST] $type speed test: dev=$devnode, port=$port, bus=${bus_speed}M, threshold=${threshold} MB/s"

   out=$(fio \
    --name=test \
    --filename="$devnode" \
    --direct=1 \
    --rw=read \
    --bs="$bs" \
    --offset="$offset" \
    --size="$size" \
    --iodepth=4 \
    2>&1)

  speed=$(echo "$out" | parse_fio_speed)
  speed=${speed:-0}

  # while IFS= read -r line; do
  #   save_text_log "[fio] $line"
  # done <<< "$out"
  # save_text_log "[RESULT] $type speed: $speed MB/s"
  
  if speed_pass "$speed" "$threshold"; then
    result="Pass"
  else
    result="Failed"
  fi

  RUN_SPEED="$speed"
  RUN_RESULT="$result"

  save_text_log "[RESULT] $type device=$devnode port=$port bus=${bus_speed}M speed=${speed} MB/s result=$result"
  [ "$result" = "Pass" ]
}

function USB_TEST_main()
{
  local usb2_detected usb3_detected
  local item devnode port bus_speed speed result

  if [[ -n "$DEBUG" ]]; then
    echo "DEBUG - USB test time: $loop"
  fi

  # Scan USB2 and USB3 storage dynamically; device names may start at any index
  if [ ! -t 1 ] || [[ -n "${DEBUG:-}" ]]; then
    echo "[INFO] Waiting for USB storage devices ..."
  fi
  if ! wait_for_usb_devices "$WAIT_TIMEOUT"; then
    save_text_log "[WARN] USB devices did not reach expected count within ${WAIT_TIMEOUT}s. Continue testing detected devices and mark count mismatch if needed."
  fi

  usb2_detected=$(count_usb_list_items "${USB2_LIST[@]}")
  usb3_detected=$(count_usb_list_items "${USB3_LIST[@]}")
  if [[ -n "$DEBUG" ]]; then
    printf 'DEBUG - USB2 list: %s\n' "${USB2_LIST[*]}"
    printf 'DEBUG - USB3 list: %s\n' "${USB3_LIST[*]}"
  fi
  # Check USB2 and USB3 numbers match configuration
  if [ "$usb2_detected" -ne "$USB2_NUM" ] || [ "$usb3_detected" -ne "$USB3_NUM" ]; then
    save_text_log "[ERROR] USB device counts mismatch: USB2 detected=${usb2_detected}/expected=${USB2_NUM}, USB3 detected=${usb3_detected}/expected=${USB3_NUM}"
    save_error_num_log $DEV_NUM_NOT_MATCH
    return $DEV_NUM_NOT_MATCH
  fi

  save_text_log "[INFO] USB2.0 fio speed test ..."
  for item in "${USB2_LIST[@]}"; do
    IFS='|' read -r devnode port bus_speed <<< "$item"
    run_fio_test "$devnode" "$USB2_THRESHOLD" "USB2.0" "$port" "$bus_speed"
    speed="$RUN_SPEED"
    result="$RUN_RESULT"
    if [ "$result" != "Pass" ]; then
      save_text_log "[ERROR] USB2.0 speed test failed, threshold: ${USB2_THRESHOLD} MB/s, result: ${speed} MB/s"
      save_error_num_log $SPEED_TEST_FAIL
      return $SPEED_TEST_FAIL
    fi
  done

  save_text_log "[INFO] USB3.0 fio speed test ..."
  for item in "${USB3_LIST[@]}"; do
    IFS='|' read -r devnode port bus_speed <<< "$item"
    run_fio_test "$devnode" "$USB3_THRESHOLD" "USB3.0" "$port" "$bus_speed"
    speed="$RUN_SPEED"
    result="$RUN_RESULT"
    if [ "$result" != "Pass" ]; then
      save_text_log "[ERROR] USB3.0 speed test failed, threshold: ${USB3_THRESHOLD} MB/s, result: ${speed} MB/s"
      save_error_num_log $SPEED_TEST_FAIL
      return $SPEED_TEST_FAIL
    fi
  done

  # Build a plain device-node array from the detected USB2/USB3 entries.
  local -a USB_LIST=()
  for item in "${USB2_LIST[@]}" "${USB3_LIST[@]}"; do
    devnode="${item%%|*}"
    [ -z "$devnode" ] && continue
    USB_LIST+=("$devnode")
  done

  if [[ -n "$DEBUG" ]]; then
    printf 'DEBUG - All USB block devices: %s\n' "${USB_LIST[*]}"
  fi

  for dev in "${USB_LIST[@]}"; do
    sdx=$(basename "$dev")
    if [[ -n "$DEBUG" ]]; then
      echo "DEBUG - /dev/$sdx"
    fi
    local mount_point
    # Get the first real partition belonging to this exact disk.
    # Avoid /dev/sda* globbing, which could also match /dev/sdaa, /dev/sdab, etc.
    local part="$dev"
    local first_part
    first_part=$(
      lsblk -lnpo NAME,TYPE "$part" 2>/dev/null |
      awk '$2 == "part" { print $1; exit }'
    )
    if [ -z "$first_part" ]; then
      first_part="$part"
    fi
    save_text_log "[INFO] Use partition: $first_part"

    # Check file system type
    fstype=$(lsblk -no FSTYPE "$first_part")
    if [[ -n "$DEBUG" ]]; then
      echo "DEBUG - Get FSTYPE as $fstype !"
    fi

    case "$fstype" in
      vfat|fat32|exfat)
        save_text_log "[OK] USB filesystem type: $fstype"
        ;;
      *)
      save_text_log "[ERROR] Unsupported USB filesystem type: $fstype"
      save_error_num_log $USB_FORMAT_FAIL
      return $USB_FORMAT_FAIL
      ;;
    esac
    
    if findmnt -rn -S "$first_part" >/dev/null; then
      save_text_log "[ERROR] USB partition already mounted: $first_part"
      save_error_num_log $MOUNT_FAIL; return $MOUNT_FAIL
    fi
    mount_point=$(mktemp -d /tmp/rcd-usb.XXXXXX) || return $MOUNT_FAIL
    if ! sudo mount "$first_part" "$mount_point" || ! check_disk_mounted "$first_part" "$mount_point"; then
      mountpoint -q "$mount_point" && sudo umount "$mount_point"
      rmdir "$mount_point" 2>/dev/null || :
      save_error_num_log $MOUNT_FAIL; return $MOUNT_FAIL
    fi
    local testfile rc=0
    if ! testfile=$(mktemp "$mount_point/rcd-test.XXXXXX"); then
      rc=$CP_FAIL
    elif ! printf '%s\n' "$TEST_MSG" | sudo tee "$testfile" >/dev/null; then
      rc=$CP_FAIL
    elif ! grep -Fxq "$TEST_MSG" "$testfile"; then
      rc=$TXT_DIFF_ERROR
    fi
    [[ -z ${testfile:-} ]] || sudo rm -f -- "$testfile" || rc=$CP_FAIL
    sudo umount "$mount_point" || rc=$UMOUNT_FAIL
    rmdir "$mount_point" 2>/dev/null || :
    if (( rc != 0 )); then save_error_num_log "$rc"; return "$rc"; fi
    save_text_log "[OK] USB device $part passed"

  done
  
  return $USB_TEST_RESULT
}

function load_config()
{
  if [[ -n "$DEBUG" ]]; then
    echo "DEBUG - using config file: $CONFIG_FILE"
  fi

  # Get USB2 devices number from config
  USB2_NUM=$(jq -r '.Test_items.USB.U2' $CONFIG_FILE) || {
    save_text_log "[ERROR] Invalid or missing config: .Test_items.USB.U2"
    save_error_num_log $CONFIG_PARSE_FAIL
    return $CONFIG_PARSE_FAIL
  }

  # Get USB3 devices number from config
  USB3_NUM=$(jq -r '.Test_items.USB.U3' $CONFIG_FILE) || {
    save_text_log "[ERROR] Invalid or missing config: .Test_items.USB.U3"
    save_error_num_log $CONFIG_PARSE_FAIL
    return $CONFIG_PARSE_FAIL
  }

  if ! [[ "$USB2_NUM" =~ ^[0-9]+$ ]] || ! [[ "$USB3_NUM" =~ ^[0-9]+$ ]]; then
    save_text_log "[ERROR] U2/U3 must be integer numbers. U2=$USB2_NUM, U3=$USB3_NUM"
    save_error_num_log $CONFIG_PARSE_FAIL
    return $CONFIG_PARSE_FAIL
  fi

  local cfg_u2_thres cfg_u3_thres

  # Get USB2 speed threshold
  cfg_u2_thres=$(jq -r '.Test_items.USB.speed_u2' $CONFIG_FILE) || {
    save_text_log "[ERROR] Invalid or missing config: .Test_items.USB.speed_u2"
    save_error_num_log $CONFIG_PARSE_FAIL
    return $CONFIG_PARSE_FAIL
  }

  # Get USB3 speed threshold
  cfg_u3_thres=$(jq -r '.Test_items.USB.speed_u3' $CONFIG_FILE) || {
    save_text_log "[ERROR] Invalid or missing config: .Test_items.USB.speed_u3"
    save_error_num_log $CONFIG_PARSE_FAIL
    return $CONFIG_PARSE_FAIL
  }

  # Use the larger value between built-in default and config threshold.
  # Default: USB2 >= 10 MB/s, USB3 >= 100 MB/s.
  USB2_THRESHOLD=$(max_number "$USB2_THRESHOLD" "$cfg_u2_thres")
  USB3_THRESHOLD=$(max_number "$USB3_THRESHOLD" "$cfg_u3_thres")

  save_text_log "[INFO] Config USB2.0 expected count=$USB2_NUM, speed threshold=${USB2_THRESHOLD} MB/s"
  save_text_log "[INFO] Config USB3.0 expected count=$USB3_NUM, speed threshold=${USB3_THRESHOLD} MB/s"
}

function main()
{
  local time=$1
  local config=$2
  mkdir -p output/usb

  # Check loop time
  if ! [ -z "$time" ] && [[ "$time" =~ ^[0-9]+$ ]] ; then
    loop=$time
  else
    echo "USB test once !"
    loop=1
  fi

  # Check config file format
  if [[ -n "$config" ]]; then
    if [[ "$config" == *.json ]]; then
      CONFIG_FILE="$config"
      echo "Using config: $config"
    else
      echo "Error: Config file must be a .json file."
      return 1
    fi
  else
    echo "Using default config!"
  fi
  load_config
  ret=$?
  if [ $ret != 0 ]; then
    return $ret
  fi

  # Run test
  USB_TEST_main
  RET_VALUE=$?
  
  if ! [[ -n "$DEBUG" ]]; then
    clear -x
  fi

  if [ "$RET_VALUE" -eq "0" ]; then
    save_text_log "USB [PASS]"
  else
    save_text_log "USB [Fail]"
  fi

  return $RET_VALUE
}

main "$@"
ret=$?
exit $ret