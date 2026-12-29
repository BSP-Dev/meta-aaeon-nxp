#!/bin/bash
# Version: v0.2
VERSION=0.2

# --------------------------------------
# Auto DB: Burn-In CPU, RAM
# Auto Flash: If flash customer's image is required, then do auto flash eMMC with customer's image
# v0.2: Check result from logs & LED indication.
#       LED[0]: DB running (blink)
#       LED[1]: DB passed (light)
#       LED[2]: DB failed (light)
# --------------------------------------

#########
# DEBUG (if define to enabled DEBUG mode)
# DEBUG=1
#########

TIME_LIMIT=10 # 10 second
DB_TIMEOUT=20 # 20 second
TIMEOUT=0.5 # LED timeout
OUTPUT_DIR="DB_result"
DB_TEST_ITEMS=("CPU" "RAM")
TEST_PATH="./test_scripts"
IMG_DIR="./eMMC_image"
LOOP=0
timestamp=$(date +"%Y%m%d_%H%M%S")
PID_FILE="./bag.pid"

PASS=0
FAIL=1

#DB: return case list
DB_PASS=0
DB_FAIL=1
OPTION_WRONG=2
TEST_ITEM_FAIL=3
LED_NOT_FOUND=4

DB_RESULT=$DB_PASS

#eMMC: return case list
Flash_PASS=0
Flash_FAIL=1
OPTION_WRONG=2
IMG_NOT_FOUND=3
DEV_NOT_FOUND=4
IMG_SIZE_TOO_LARGE=5
DEC_FAIL=6
COMMAND_NOT_FOUND=7
IMG_UNSUPPORT=8
DD_FAIL=9

Flash_RESULT=$Flash_PASS

# Config setting: read from defconfig.json
CONFIG_FILE="./test_scripts/defconfig.json"

spinner() {
  local pid=$1
  local msg=$2
  local spin='-\|/'
  local i=0
  tput civis 2>/dev/null || true
  while kill -0 $pid 2>/dev/null; do
    printf "\r%s %c" "$msg" "${spin:i++%${#spin}:1}"
    sleep 0.2
  done
  wait $pid
  tput cnorm 2>/dev/null || true
}

function set_db_error()
{
  DB_RESULT=$1
  show_log $2
}

function set_flash_error()
{
  Flash_RESULT=$1
  show_log $2
}

function show_log()
{
  echo $@
  echo "$@" >> $OUTPUT_DIR/${timestamp}_result.log
}

function gpio_set_value() {
    local chip=$1
    local pin=$2
    local val=$3

    if gpioset -h 2>&1 | grep -q -- "-c"; then
        USE_CASE=true
    else
        USE_CASE=false
    fi

    case "$USE_CASE" in
        true)
            timeout $TIMEOUT gpioset -c "$chip" "$pin=$val"
            ;;
        false)
            timeout $TIMEOUT gpioset "$chip" "$pin=$val"
            ;;
    esac
}

function load_led()
{
    # Get gpo set list
    mapfile -t GPO_LIST < <(jq -r '.Test_items.LED[]' "$CONFIG_FILE")
    if [[ ! -n "$GPO_LIST" ]];then
      return $LED_NOT_FOUND
    fi
    show_log "[INFO] GPO list: ${GPO_LIST[*]}"
}

function LED_OFF()
{
  for gpio in "${GPO_LIST[@]}"; do
      CHIP=$(echo "$gpio" | awk '{print $1}' | sed 's/gpio//')
      PIN=$(echo "$gpio" | awk '{print $2}')
      gpio_set_value "$CHIP" "$PIN" 0
  done
}

function LED_Blink()
{
  local index=$1
  local gpio=${GPO_LIST[$index]}
  CHIP=$(echo "$gpio" | awk '{print $1}' | sed 's/gpio//')
  PIN=$(echo "$gpio" | awk '{print $2}')
  while true; do
      gpio_set_value "$CHIP" "$PIN" 1
      sleep 1
      gpio_set_value "$CHIP" "$PIN" 0
      sleep 1
  done
}

function LED_ON()
{
  local index=$1
  gpio=${GPO_LIST[$index]}
  echo "LED GPO: $gpio"
  CHIP=$(echo "$gpio" | awk '{print $1}' | sed 's/gpio//')
  PIN=$(echo "$gpio" | awk '{print $2}')
  gpio_set_value "$CHIP" "$PIN" 1
}

function DB_main()
{
    load_led
    ret_led=$?
    if [ "$ret_led" -eq 0 ]; then
        LED_OFF
    fi
    # Ctrl-C Exception
    local interrupted=0
    trap 'interrupted=1' INT
    # Check DB option
    option=$(jq -r '.DB.Option' "$CONFIG_FILE")
    option=$(echo "$option" | tr '[:upper:]' '[:lower:]')
    show_log "[INFO] DB Option: $option"
    if [[ "$option" == "y" ]]; then
      show_log "[INFO] Enable Auto DB, pending user confirmation..."
      local key=""
      echo "[WARNING] Press 'Y' to start now, 'N' to cancel; otherwise auto-continue after ${DB_TIMEOUT}s."
      for ((sec=DB_TIMEOUT; sec>0; sec--)); do
          if (( interrupted )); then
              show_log "[ERROR] User aborted (Ctrl-C) during countdown."
              DB_RESULT=$DB_FAIL
              trap - INT
              return $DB_RESULT
          fi
          printf "\r[INFO] Starting in %2ds ... (Y=now / N=cancel) " "$sec"
          IFS= read -r -t 1 -n 1 -s key || true
          if [[ -n "$key" ]]; then
              printf "\n"
              case "$key" in
                  [Yy]) echo "[INFO] User confirmed. Starting now."; break ;;
                  [Nn])
                      echo "[WARNING] User aborted before DB start."
                      DB_RESULT=$DB_FAIL
                      trap - INT
                      return $DB_RESULT
                      ;;
                  *)    echo "[INFO] Ignored input: '$key' (use Y/N)"; key="";;
              esac
          fi
      done
      printf "\n"
      show_log "[INFO] Starting DB ..."
      # DB Pass
      if [ "$ret_led" -eq 0 ]; then
        LED_Blink 0 &
        led0_pid=$!
        # echo "$led0_pid" >> "$PID_FILE"
      fi
    elif [[ "$option" == "n" ]]; then
      show_log "[INFO] Disable Auto DB, Quitting ..."
      # DB Pass
      if [ "$ret_led" -eq 0 ]; then
        LED_ON 1
      fi
      trap - INT
      return $DB_RESULT
    else
      set_db_error $OPTION_WRONG "[ERROR] Wrong option !"
      # DB Fail
      if [ "$ret_led" -eq 0 ]; then
        LED_ON 2
      fi
      trap - INT
      return $DB_RESULT
    fi
    
    # Load DB time
    time_tmp=$(jq -r '.DB.Time' "$CONFIG_FILE")
    if [[ "$time_tmp" -gt 0 ]]; then
      TIME_LIMIT=$time_tmp
    else
      show_log "[INFO] Use default time ! $TIME_LIMIT seconds"
    fi
    show_log "[INFO] DB time: $TIME_LIMIT seconds"
    START_TIME=$(date +%s)
 
    # Starting DB
    while true; do
        if (( interrupted )); then
            show_log "[ERROR] User aborted (Ctrl-C) during DB."
            DB_RESULT=$DB_FAIL
            if [ "$ret_led" -eq 0 ]; then
                ps -p "$led0_pid" > /dev/null 2>&1 && kill "$led0_pid"
                LED_OFF
                LED_ON 2
            fi
            break
        fi
        for item in "${DB_TEST_ITEMS[@]}"; do
            if (( interrupted )); then
                break
            fi
            bash $TEST_PATH/$item-test.sh
            ret=$?
            if [[ $ret -ne 0 ]]; then
                set_db_error $TEST_ITEM_FAIL "[Error] $item test failed !"
            else
                echo "[INFO] Loop $LOOP - $item PASS"
            fi
        done

        if (( interrupted )); then
            show_log "[ERROR] User aborted (Ctrl-C) during DB."
            DB_RESULT=$DB_FAIL
            if [ "$ret_led" -eq 0 ]; then
                ps -p "$led0_pid" > /dev/null 2>&1 && kill "$led0_pid"
                LED_OFF
                LED_ON 2
            fi
            break
        fi
        CURRENT_TIME=$(date +%s)
        Elapsed_TIME=$(( CURRENT_TIME - START_TIME ))
        if [[ $Elapsed_TIME -ge $TIME_LIMIT ]]; then
            show_log "[INFO] DB done !"
            break
        fi
        ((LOOP++))
    done

    if [ $DB_RESULT -eq 0 ]; then
        if [ "$ret_led" -eq 0 ]; then
            ps -p "$led0_pid" > /dev/null 2>&1 && kill "$led0_pid"
            LED_OFF
            LED_ON 1
        fi
        # Clean
        show_log "[INFO] Cleaning up temporary file: output"
        rm -rf ./output
    fi
    trap - INT
    return $DB_RESULT
}

function Flash_main()
{
    # Check flash option
    option=$(jq -r '.Flash.Option' "$CONFIG_FILE")
    option=$(echo "$option" | tr '[:upper:]' '[:lower:]')
    show_log "[INFO] Flash eMMC Option: $option"
    if [[ "$option" == "y" ]]; then
      show_log "[INFO] Enable Auto Flash eMMC, Starting ..."
    elif [[ "$option" == "n" ]]; then
      show_log "[INFO] Disable Auto Flash eMMC, Quitting ..."
      return
    else
      set_flash_error $OPTION_WRONG "[ERROR] Wrong option !"
      return
    fi

    # Check eMMC_image has file
    if ! find "$IMG_DIR" -type f | read; then
        set_flash_error $IMG_NOT_FOUND "[ERROR] There is no file in eMMC_image path !"
        return
    fi
    
    # if yes, load eMMC image from path
    image_name=$(jq -r '.Flash.Image' "$CONFIG_FILE")
    IMG_PATH="${IMG_DIR}/${image_name}"
    if [ ! -f "$IMG_DIR/$image_name" ]; then
        set_flash_error $IMG_NOT_FOUND "[ERROR] Image name $image_name not found in eMMC_image path !"
        return
    fi
    if [[ -n "$DEBUG" ]]; then
        echo "[DEBUG] Get image name: ${image_name} and in path: ${IMG_DIR}"
    fi
    show_log "[INFO] Loading image: $image_name ..."

    # Check eMMC partition
    PART=$(jq -r '.Test_items.EMMC' $CONFIG_FILE)
    if ! [[ -b "$PART" ]]; then
        set_flash_error $DEV_NOT_FOUND "[ERROR] eMMC device not found !"
        return
    fi
    if [[ -n "$DEBUG" ]]; then
        echo "[DEBUG] eMMC partition: ${PART}"
    fi

    # if image is compressed, then discompress it
    RAW_IMG="$IMG_PATH"
    if [[ -n "$DEBUG" ]]; then
        echo "[DEBUG] RAW image path: ${RAW_IMG}"
    fi
    case "$image_name" in
        *.img)
            DECOMPRESS=0
            show_log "[INFO] eMMC image is raw image, do not need to decompress !" ;;
        *.img.gz|*.gz)
            command -v gzip >/dev/null 2>&1 || set_flash_error $COMMAND_NOT_FOUND "[ERROR] gzip not found."
            DECOMPRESS=1
            RAW_IMG="${IMG_DIR}/${image_name%.gz}" ;;
        *.img.xz|*.xz)
            command -v xz >/dev/null 2>&1 || set_flash_error $COMMAND_NOT_FOUND "[ERROR] xz not found."
            DECOMPRESS=1
            RAW_IMG="${IMG_DIR}/${image_name%.xz}" ;;
        *)
          set_flash_error $IMG_UNSUPPORT "[ERROR] Unsupported image type. Use .img, .img.gz, or .img.xz" ;;
    esac

    # Do decompress
    if [[ $DECOMPRESS -eq 1 ]]; then
        show_log "[INFO] Start to decompress $image_name"
        if [[ "$image_name" == *.gz || "$image_name" == *.img.gz ]]; then
            gzip -dc "$IMG_PATH" > "$RAW_IMG" &
            pid=$!
            spinner $pid "Decompressing (gzip)"
            [[ -s "$RAW_IMG" ]] || set_flash_error $DEC_FAIL "Decompression failed or empty file"
        elif [[ "$image_name" == *.xz || "$image_name" == *.img.xz ]]; then
            xz -dc "$IMG_PATH" > "$RAW_IMG" &
            pid=$!
            spinner $pid "Decompressing (xz)"
            [[ -s "$RAW_IMG" ]] || set_flash_error $DEC_FAIL "Decompression failed or empty file"
        fi
        sync
        show_log "[INFO] eMMC image decompression complete !"
    fi

    # Check image size can be flashed into eMMC
    IMG_SIZE=$(stat -c%s "$RAW_IMG")
    eMMC_SIZE=$(blockdev --getsize64 "$PART")
    if [[ -n "$DEBUG" ]]; then
        echo "[DEBUG] Image size: $((IMG_SIZE_BYTES/1024/1024)) MB"
        echo "[DEBUG] eMMC size: $((eMMC_SIZE/1024/1024)) MB"
    fi
    if (( IMG_SIZE > eMMC_SIZE )); then
        set_flash_error $IMG_SIZE_TOO_LARGE "[ERROR] Image size too large, can't flash into eMMC !"
        return
    fi
    
    # Format eMMC
    show_log "[INFO] Formating eMMC: ${PART}"
    # Prefer a full device discard if supported (fast TRIM on eMMC/NVMe/SSD)
    if command -v blkdiscard >/dev/null 2>&1; then
        sudo blkdiscard -f "$PART" || true
    fi
    # Zap GPT/MBR metadata if sgdisk exists
    if command -v sgdisk >/dev/null 2>&1; then
      sudo sgdisk --zap-all "$PART" || true
    fi
    # Always zero first/last 8 MiB to ensure partition tables/signatures are gone
    sudo dd if=/dev/zero of="$PART" bs=1M count=8 conv=fsync
    SZ_MB=$(( eMMC_SIZE/1048576 ))
    if (( SZ_MB > 8 )); then
        sudo dd if=/dev/zero of="$PART" bs=1M count=8 seek=$((SZ_MB-8)) conv=fsync
    fi
    sync

    # Flash into eMMC
    show_log "[INFO] Flashing ${RAW_IMG} into ${PART}"
    ( sudo dd if="$RAW_IMG" of="$PART" bs=4M conv=fsync ) &
    pid=$!
    spinner $pid "Flashing to ${PART}"
    wait "$pid" || set_flash_error $DD_FAIL "[ERROR] DD writing failed !"
    sync
    show_log "[OK] Flash complete"

    # Clean
    if [[ $DECOMPRESS -eq 1 ]]; then
        show_log "[INFO] Cleaning up temporary image: ${RAW_IMG}"
        rm -f -- "$RAW_IMG"
    fi
    return $Flash_RESULT
}

function main()
{
  # Clean PID
  if [ -f "$PID_FILE" ]; then
    xargs -r kill < "$PID_FILE"
    rm -rf "$PID_FILE"
  fi

  if [ -d "$OUTPUT_DIR" ]; then
    rm -rf "$OUTPUT_DIR"
  fi
  mkdir -p "$OUTPUT_DIR"
  show_log "[INFO] $0 running version: v$VERSION"
  local config=$1
  # Read config
  if [[ -n "$config" ]]; then
    if [[ "$config" == *.json ]]; then
      CONFIG_FILE="$config"
      show_log "Using config: $config"
    else
      show_log "Error: Config file must be a .json file."
      return 1
    fi
  else
    if [[ -f "$CONFIG_FILE" ]]; then
        show_log "Using default config!"
    fi
  fi
  # Run DB testing
  DB_main
  if ! [[ -n "$DEBUG" ]]; then
      clear -x
  fi
  if [ "$DB_RESULT" -eq "0" ]; then
      show_log "DB [PASS]"
  else
      show_log "DB [Fail]"
      return $FAIL
  fi
  # Run eMMC flash testing
  Flash_main
  if [ "$Flash_RESULT" -eq "0" ]; then
      show_log "eMMC Flash [PASS]"
  else
      show_log "eMMC Flash [Fail]"
      return $FAIL
  fi
  if ! [[ -n "$DEBUG" ]]; then
    clear -x
  fi
}

main "$@"
ret=$?
if [[ "$ret" == "0" ]]; then
    show_log "[OK] DB & eMMC Flash PASS !"
else
    show_log "[ERROR] DB or eMMC Flash Failed !"
fi
exit $ret