#!/bin/bash

#########
# DEBUG (if define to enabled DEBUG mode)
# DEBUG=1
#########

# --------------------------------------
# HDMI test
# Support resolution tags
declare -A resolution_map=(
    # 1920x1080
    ["1080"]="1920x1080"
    ["1920"]="1920x1080"
    ["fullhd"]="1920x1080"
    ["1080p"]="1920x1080"
    # 1280x720
    ["1280"]="1280x720"
    ["720"]="1280x720"
    ["720p"]="1280x720"
    # 640x480
    ["640"]="640x480"
    ["480"]="640x480"
    ["480p"]="640x480"
)
# --------------------------------------

loop=0
OUTPUT_DIR="output/hdmi"
AUDIO_DEV="audiohdmi"
AUDIO_TEST_PERIOD=5 # Audio playing time (second)

# return case list
HDMI_PASS=0
HDMI_FAIL=1
CONFIG_ERROR=2
RES_MAP_ERROR=3
DEVICE_NOT_FOUND=4
HDMI_DISCONNECTED=5
RES_MISSMATCH=6
RES_NOT_FOUND=7

HDMI_TEST_RESULT=$HDMI_PASS

return_msg_str_list=\
"HDMI_PASS \
HDMI_FAIL \
CONFIG_ERROR \
RES_MAP_ERROR \
DEVICE_NOT_FOUND \
HDMI_DISCONNECTED \
RES_MISSMATCH \
RES_NOT_FOUND \
"

return_msg_str_list=($return_msg_str_list)

# HDMI resolution: read from defconfig.json
CONFIG_FILE="defconfig.json"

function save_error_num_log()
{
  [ $1 != 0 ] && HDMI_TEST_RESULT=$HDMI_FAIL
  ts=$(date +"%Y-%m-%d_%H-%M-%S")
  msg="[ERROR] $ts: HDMI_FAIL - ${return_msg_str_list[$1]}"
  echo "$msg"
  echo "$msg" >> $OUTPUT_DIR/loop_${loop}_hdmi.log
}

function save_text_log()
{
  echo $@
  echo "$@" >> $OUTPUT_DIR/loop_${loop}_hdmi.log
}

function HDMI_audio_TEST()
{
  CARD_NUM=$(aplay -l | grep -i "$AUDIO_DEV" | awk -F" " '{print $2}' | cut -d: -f1)
  save_text_log "[INFO] Test HDMI audio on hw:$CARD_NUM,0 ..."
  timeout $AUDIO_TEST_PERIOD speaker-test -D plughw:${CARD_NUM},0 -c 2 -t wav > /dev/null 2>&1
  save_text_log "[OK] HDMI audio test done !"
}

function HDMI_TEST_main()
{
    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - HDMI test time: $loop"
    fi

    # Check HDMI device
    HDMI_DEV=$(basename /sys/class/drm/*HDMI*/ 2>/dev/null | head -n 1)
    if [ -z "$HDMI_DEV" ]; then
        save_error_num_log $DEVICE_NOT_FOUND
        return $DEVICE_NOT_FOUND
    fi
    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - Use device $HDMI_DEV"
    fi
    # Check HDMI status (connected ?)
    HDMI_STATUS=$(cat /sys/class/drm/$HDMI_DEV/status)
    if [[ "$HDMI_STATUS" != "connected" ]]; then
        save_error_num_log $HDMI_DISCONNECTED
        return $HDMI_DISCONNECTED
    fi
    # Verify mode
    HDMI_MODE=$(head -n 1 "/sys/class/drm/$HDMI_DEV/modes")
    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - Current mode: $HDMI_MODE"
    fi
    if [[ -z "$HDMI_MODE" ]]; then
        save_error_num_log $RES_NOT_FOUND
    else
        save_text_log "[INFO] Get resolution: $HDMI_MODE"
    fi
    # if [[ "$HDMI_MODE" != "$target_resolution" ]]; then
    #     save_error_num_log $RES_MISSMATCH
    #     return $RES_MISSMATCH
    # fi
    # save_text_log "[OK] Resolution matched !"
    return $HDMI_TEST_RESULT
}

function load_config()
{
  if [[ -n "$DEBUG" ]]; then
    echo "DEBUG - using config file: $CONFIG_FILE"
  fi

  # Get HDMI resolution from config
  resolution=$(jq -r '.Test_items.HDMI' $CONFIG_FILE)
  if [ -z $resolution ]; then
    save_error_num_log $CONFIG_ERROR
    return $CONFIG_ERROR
  fi
  # lower case, no space
  resolution=$(echo "$resolution" | tr '[:upper:]' '[:lower:]')
  # Mapping to target resolution
  target_resolution=${resolution_map[$resolution]}
  if [[ -n "$DEBUG" ]]; then
    echo "DEBUG - Map to $target_resolution"
  fi
  if [ -z "$target_resolution" ]; then
    save_error_num_log $RES_MAP_ERROR
    return $RES_MAP_ERROR
  fi
  # save_text_log "[INFO] HDMI resolution map to $target_resolution"
}

function main()
{
  local time=$1
  local config=$2
  mkdir -p $OUTPUT_DIR

  # Check loop time
  if ! [ -z "$time" ] && [[ "$time" =~ ^[0-9]+$ ]] ; then
    loop=$time
  else
    echo "HDMI test once !"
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
  HDMI_audio_TEST
  HDMI_TEST_main
  RET_VALUE=$?
  
  if ! [[ -n "$DEBUG" ]]; then
    clear -x
  fi

  if [ "$RET_VALUE" -eq "0" ]; then
    save_text_log "HDMI [PASS]"
  else
    save_text_log "HDMI [Fail]"
  fi

  return $RET_VALUE
}

main "$@"
ret=$?
exit $ret