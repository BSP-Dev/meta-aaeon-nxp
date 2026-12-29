#!/bin/bash

# --------------------------------------
# GPO test
# --------------------------------------

#########
# DEBUG (if define to enabGPO DEBUG mode)
# DEBUG=1
#########

loop=0
OUTPUT_DIR="output/GPIO"
TIMEOUT=0.5
INTERVAL=0.1

# return case list
GPIO_TEST_PASS=0
GPIO_TEST_FAIL=1
GPIO_NOT_FOUND=2
GPO_SET_HIGH_FAIL=3
GPO_SET_LOW_FAIL=4
GPI_GET_HIGH_FAIL=5
GPI_GET_LOW_FAIL=6

GPIO_TEST_RESULT=$GPIO_TEST_PASS

return_msg_str_list=\
"GPIO_TEST_PASS \
GPIO_TEST_FAIL \
GPIO_NOT_FOUND \
GPO_SET_HIGH_FAIL \
GPO_SET_LOW_FAIL \
GPI_GET_HIGH_FAIL \
GPI_GET_LOW_FAIL \
"

return_msg_str_list=($return_msg_str_list)

# GPO: read from defconfig.json
CONFIG_FILE="defconfig.json"

function save_error_num_log()
{
  [ $1 != 0 ] && GPIO_TEST_RESULT=$GPIO_TEST_FAIL
  ts=$(date +"%Y-%m-%d_%H-%M-%S")
  msg="[ERROR] $ts: GPIO_FAIL - ${return_msg_str_list[$1]}"
  echo "$msg"
  echo "$msg" >> $OUTPUT_DIR/loop_${loop}_gpio.log
}

function save_text_log()
{
  echo $@
  echo "$@" >> $OUTPUT_DIR/loop_${loop}_gpio.log
}

function gpio_release()
{
  if [[ "$USE_CASE" == "true" && -n "$GPIOSET_PID" ]]; then
    kill "$GPIOSET_PID" 2>/dev/null
    wait "$GPIOSET_PID" 2>/dev/null
    GPIOSET_PID=""
  fi
}

function gpio_set_value()
{
  local chip=$1
  local pin=$2
  local val=$3
  local ret

  GPIOSET_PID=""

  if [[ "$USE_CASE" == "true" ]]; then
    # libgpiod v2: gpioset keeps holding the GPIO line
    gpioset -c "$chip" "$pin=$val" &
    GPIOSET_PID=$!

    sleep "$INTERVAL"

    if ! kill -0 "$GPIOSET_PID" 2>/dev/null; then
      wait "$GPIOSET_PID" 2>/dev/null
      GPIOSET_PID=""
      return 1
    fi

    return 0
  else
    # libgpiod v1: command may exit after setting the GPIO
    timeout "$TIMEOUT" gpioset "$chip" "$pin=$val"
    ret=$?

    # 0   : gpioset completed successfully
    # 124 : timeout expired after GPIO had been held
    if [[ "$ret" -eq 0 || "$ret" -eq 124 ]]; then
      return 0
    fi

    return "$ret"
  fi
}

function gpio_get_value()
{
  local chip=$1
  local pin=$2
  local val
  local ret

  if [[ "$USE_CASE" == "true" ]]; then
    if [[ "$USE_NUMERIC" == "true" ]]; then
      val=$(timeout "$TIMEOUT" gpioget --numeric -c "$chip" "$pin")
    else
      val=$(timeout "$TIMEOUT" gpioget -c "$chip" "$pin")
    fi
  else
    val=$(timeout "$TIMEOUT" gpioget "$chip" "$pin")
  fi

  ret=$?

  if [[ "$ret" -eq 0 ]]; then
    printf '%s' "$val" | tr -d '[:space:]'
  fi

  return "$ret"
}

function test_pair()
{
  local GPO_CHIP=$1
  local GPO_PIN=$2
  local GPI_CHIP=$3
  local GPI_PIN=$4

  local VAL
  local ret

  save_text_log \
    "[INFO] Testing pair: gpio${GPO_CHIP}_${GPO_PIN} -> gpio${GPI_CHIP}_${GPI_PIN}"

  # Test HIGH
  gpio_set_value "$GPO_CHIP" "$GPO_PIN" "1"
  ret=$?

  if [[ "$ret" -ne 0 ]]; then
    save_error_num_log "$GPO_SET_HIGH_FAIL"
    gpio_release
    return "$GPO_SET_HIGH_FAIL"
  fi

  VAL=$(gpio_get_value "$GPI_CHIP" "$GPI_PIN")
  ret=$?

  if [[ -n "$DEBUG" ]]; then
    echo "DEBUG - GPI get value (high): ret=$ret, value='$VAL'"
  fi

  gpio_release

  if [[ "$ret" -ne 0 || "$VAL" != "1" ]]; then
    save_error_num_log "$GPI_GET_HIGH_FAIL"
    return "$GPI_GET_HIGH_FAIL"
  fi

  save_text_log \
    "[PASS] HIGH gpio${GPO_CHIP}_${GPO_PIN} -> gpio${GPI_CHIP}_${GPI_PIN}"

  # Test LOW
  gpio_set_value "$GPO_CHIP" "$GPO_PIN" "0"
  ret=$?

  if [[ "$ret" -ne 0 ]]; then
    save_error_num_log "$GPO_SET_LOW_FAIL"
    gpio_release
    return "$GPO_SET_LOW_FAIL"
  fi

  VAL=$(gpio_get_value "$GPI_CHIP" "$GPI_PIN")
  ret=$?

  if [[ -n "$DEBUG" ]]; then
    echo "DEBUG - GPI get value (low): ret=$ret, value='$VAL'"
  fi

  gpio_release

  if [[ "$ret" -ne 0 || "$VAL" != "0" ]]; then
    save_error_num_log "$GPI_GET_LOW_FAIL"
    return "$GPI_GET_LOW_FAIL"
  fi

  save_text_log \
    "[PASS] LOW gpio${GPO_CHIP}_${GPO_PIN} -> gpio${GPI_CHIP}_${GPI_PIN}"

  return "$GPIO_TEST_PASS"
}

function GPIO_TEST_main()
{
    local GPIO_A
    local GPIO_B
    local CHIP_A
    local CHIP_B
    local PIN_A
    local PIN_B

    GPIO_TEST_RESULT=$GPIO_TEST_PASS

    # Get gpioset use case if -c option is needed
    if gpioset -h 2>&1 | grep -q -- "-c"; then
        USE_CASE=true
    else
        USE_CASE=false
    fi

    # Check whether gpioget supports numeric output
    if gpioget -h 2>&1 | grep -q -- "--numeric"; then
        USE_NUMERIC=true
    else
        USE_NUMERIC=false
    fi

    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - gpioset use -c: $USE_CASE"
        echo "DEBUG - gpioget use --numeric: $USE_NUMERIC"
    fi

    for ((gpio_index=0; gpio_index<GPIO_COUNT; gpio_index+=2)); do
      GPIO_A="${GPO_LIST[$gpio_index]}"
      GPIO_B="${GPO_LIST[$((gpio_index + 1))]}"

      CHIP_A=$(echo "$GPIO_A" | awk '{print $1}' | sed 's/gpio//')
      PIN_A=$(echo "$GPIO_A" | awk '{print $2}')

      CHIP_B=$(echo "$GPIO_B" | awk '{print $1}' | sed 's/gpio//')
      PIN_B=$(echo "$GPIO_B" | awk '{print $2}')

      save_text_log \
      "[INFO] Pair $((gpio_index / 2 + 1)): gpio${CHIP_A}_${PIN_A} <-> gpio${CHIP_B}_${PIN_B}"

      # GPIO_A output -> GPIO_B input
      test_pair "$CHIP_A" "$PIN_A" "$CHIP_B" "$PIN_B"
      if [[ $? -ne 0 ]]; then
        save_error_num_log "$GPIO_TEST_FAIL"
        return "$GPIO_TEST_FAIL"
      fi

      # GPIO_B output -> GPIO_A input
      test_pair "$CHIP_B" "$PIN_B" "$CHIP_A" "$PIN_A"
      if [[ $? -ne 0 ]]; then
        save_error_num_log "$GPIO_TEST_FAIL"
        return "$GPIO_TEST_FAIL"
      fi

      save_text_log \
      "[OK] gpio${CHIP_A}_${PIN_A} <-> gpio${CHIP_B}_${PIN_B} pair passed"

    done
    return $GPIO_TEST_RESULT
}

function load_config()
{
    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - using config file: $CONFIG_FILE"
    fi

    # Get gpo set list
    mapfile -t GPO_LIST < <(jq -r '.Test_items.GPIO[]' "$CONFIG_FILE")
    if [[ ! -n "$GPO_LIST" ]];then
      save_error_num_log $GPIO_NOT_FOUND
      return $GPIO_NOT_FOUND
    fi
    save_text_log "[INFO] GPIO list: ${GPO_LIST[*]}"
    GPIO_COUNT=${#GPO_LIST[@]}

    # GPIO quantity must be even
    if (( GPIO_COUNT % 2 != 0 )); then
      save_error_num_log "$GPIO_TEST_FAIL" \
        "GPIO count is odd ($GPIO_COUNT), unable to allocate GPIO pairs"
      return "$GPIO_TEST_FAIL"
    fi
    save_text_log "[INFO] GPIO pair count: $((GPIO_COUNT / 2))"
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
    echo "GPIO test once !"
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

  GPIO_TEST_main
  RET_VALUE=$?
  
  if ! [[ -n "$DEBUG" ]]; then
    clear -x
  fi

  if [ "$RET_VALUE" -eq "0" ]; then
    save_text_log "GPIO [PASS]"
  else
    save_text_log "GPIO [Fail]"
  fi

  return $RET_VALUE
}

main "$@"
ret=$?
exit $ret