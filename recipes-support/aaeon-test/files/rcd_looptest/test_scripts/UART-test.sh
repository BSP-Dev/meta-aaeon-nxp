#!/bin/bash

# --------------------------------------
# UART test
# --------------------------------------

#########
# DEBUG (set DEBUG=1 to enable debug mode)
# DEBUG=1
#########

loop=0
OUTPUT_DIR="output/uart"
SCRIPT_DIR="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
WIRE_OVERRIDE=""

# Allow these paths to be overridden for validation/testing.
UART_DEV_DIR="${UART_DEV_DIR:-/dev}"
UART_SYS_TTY_DIR="${UART_SYS_TTY_DIR:-/sys/class/tty}"

# Runtime config used after resolving "auto" to /dev/ttyUSBx.
RUNTIME_CONFIG_FILE=""

# return case list
UART_TEST_PASS=0
UART_TEST_FAIL=1
UART_MISS_DEV=2
DEV_NOT_FOUND=3
MODE_SET_FAIL=4
CONFIG_INVALID=5

UART_TEST_RESULT=$UART_TEST_PASS

return_msg_str_list=\
"UART_TEST_PASS \
UART_TEST_FAIL \
UART_MISS_DEV \
DEV_NOT_FOUND \
MODE_SET_FAIL \
CONFIG_INVALID \
"

return_msg_str_list=($return_msg_str_list)

# UART setting: read from defconfig.json
CONFIG_FILE="defconfig.json"

function cleanup_runtime_config()
{
  if [[ -n "$RUNTIME_CONFIG_FILE" && -f "$RUNTIME_CONFIG_FILE" ]]; then
    rm -f "$RUNTIME_CONFIG_FILE"
  fi
}

trap cleanup_runtime_config EXIT

function save_error_num_log()
{
  local error_num="${1:-$UART_TEST_FAIL}"
  local ts msg

  [[ "$error_num" != 0 ]] && UART_TEST_RESULT=$UART_TEST_FAIL
  ts=$(date +"%Y-%m-%d_%H-%M-%S")
  msg="[ERROR] $ts: UART_FAIL - ${return_msg_str_list[$error_num]:-UNKNOWN_ERROR}"
  echo "$msg"
  echo "$msg" >> "$OUTPUT_DIR/loop_${loop}_uart.log"
}

function save_text_log()
{
  echo "$*"
  echo "$*" >> "$OUTPUT_DIR/loop_${loop}_uart.log"
}

function normalize_usb_serial_driver()
{
  case "${1:-}" in
    pl2303)
      echo "pl2303"
      ;;
    ch341|ch341-uart)
      echo "ch341"
      ;;
    *)
      return 1
      ;;
  esac
}

function get_usb_serial_driver()
{
  local dev="$1"
  local tty_name driver=""

  tty_name=$(basename "$dev")

  # Preferred method when udevadm is available.
  if command -v udevadm >/dev/null 2>&1; then
    driver=$(udevadm info --query=property --name="$dev" 2>/dev/null \
      | sed -n 's/^ID_USB_DRIVER=//p' \
      | head -n 1)

    if normalize_usb_serial_driver "$driver"; then
      return 0
    fi
  fi

  # Fallback for minimal Yocto systems without udevadm, or when udevadm
  # reports only a generic USB serial driver.
  if [[ -L "$UART_SYS_TTY_DIR/$tty_name/device/driver" ]]; then
    driver=$(basename "$(readlink -f "$UART_SYS_TTY_DIR/$tty_name/device/driver")")
    normalize_usb_serial_driver "$driver"
    return $?
  fi

  return 1
}

function find_auto_uart_device()
{
  local dev driver
  local -a tty_usb_devices=()
  local -a supported_devices=()

  shopt -s nullglob
  tty_usb_devices=("$UART_DEV_DIR"/ttyUSB*)
  shopt -u nullglob

  if [[ ${#tty_usb_devices[@]} -eq 0 ]]; then
    return $DEV_NOT_FOUND
  fi

  # Keep ttyUSB2 before ttyUSB10 when sort -V is available.
  if sort -V </dev/null >/dev/null 2>&1; then
    mapfile -t tty_usb_devices < <(printf '%s\n' "${tty_usb_devices[@]}" | sort -V)
  else
    mapfile -t tty_usb_devices < <(printf '%s\n' "${tty_usb_devices[@]}" | sort)
  fi

  for dev in "${tty_usb_devices[@]}"; do
    [[ -c "$dev" ]] || continue

    # Do not reuse a ttyUSB node that is already assigned explicitly to
    # another UART entry or to the MiniCard test item.
    if jq -e --arg dev "$dev" '
      [.Test_items.UART.devices[]?.name, .Test_items.MiniCard] | any(. == $dev)
    ' "$CONFIG_FILE" >/dev/null 2>&1; then
      [[ -n "${DEBUG:-}" ]] && echo "DEBUG - Ignore reserved ttyUSB device: $dev"
      continue
    fi

    if driver=$(get_usb_serial_driver "$dev"); then
      supported_devices+=("$dev|$driver")
    elif [[ -n "${DEBUG:-}" ]]; then
      echo "DEBUG - Ignore unsupported ttyUSB device: $dev"
    fi
  done

  if [[ ${#supported_devices[@]} -eq 0 ]]; then
    return $DEV_NOT_FOUND
  fi

  IFS='|' read -r AUTO_UART_DEV AUTO_UART_DRIVER <<< "${supported_devices[0]}"

  save_text_log "[INFO] Auto UART device: $AUTO_UART_DEV (driver=$AUTO_UART_DRIVER)"

  if [[ ${#supported_devices[@]} -gt 1 ]]; then
    save_text_log "[INFO] Multiple supported USB UART devices found; select the first device by ttyUSB number."
  fi

  return $UART_TEST_PASS
}

function prepare_runtime_config()
{
  local auto_device_count auto_test_count

  auto_device_count=$(jq '[.Test_items.UART.devices[]? | select(.name == "auto")] | length' "$CONFIG_FILE")
  auto_test_count=$(jq '[.Test_items.UART.test[]? | select(.dev1 == "auto" or .dev2 == "auto")] | length' "$CONFIG_FILE")

  if [[ "$auto_test_count" -eq 0 ]]; then
    return $UART_TEST_PASS
  fi

  if [[ "$auto_device_count" -eq 0 ]]; then
    save_text_log "[ERROR] UART test uses 'auto', but UART.devices does not declare a device named 'auto'."
    return $UART_MISS_DEV
  fi

  if ! find_auto_uart_device; then
    save_text_log "[ERROR] No supported USB UART device found. Supported drivers: pl2303, ch341."
    return $DEV_NOT_FOUND
  fi

  RUNTIME_CONFIG_FILE=$(mktemp /tmp/UART-test.XXXXXX.json) || return $UART_TEST_FAIL

  if ! jq --arg dev "$AUTO_UART_DEV" '
    .Test_items.UART.devices |= map(
      if .name == "auto" then .name = $dev else . end
    )
    |
    .Test_items.UART.test |= map(
      if .dev1 == "auto" then .dev1 = $dev else . end
      |
      if .dev2 == "auto" then .dev2 = $dev else . end
    )
  ' "$CONFIG_FILE" > "$RUNTIME_CONFIG_FILE"; then
    save_text_log "[ERROR] Failed to create resolved UART runtime config."
    return $UART_TEST_FAIL
  fi

  # Use the resolved temporary config for all existing test logic, including
  # F81439-mode.sh lookup. The user's original defconfig is not modified.
  CONFIG_FILE="$RUNTIME_CONFIG_FILE"
  return $UART_TEST_PASS
}

# Validate all entries before touching the hardware. Old configs without wires
# default to 232/uart=2, 422=4, 485=2. CLI override affects RS232 only.
function validate_config()
{
    if ! jq -e --arg override "$WIRE_OVERRIDE" '
      def validname: type == "string" and (test("^(/dev/[^[:space:]]+|auto)$"));
      def gpio_valid:
        (.gpio | type == "array" and length == 3 and all(.[]; type == "string" and test("^gpio(chip)?[0-9]+[[:space:]]+[0-9]+$"))) and
        ((.gpio | map(capture("^gpio(?:chip)?(?<chip>[0-9]+)[[:space:]]+(?<pin>[0-9]+)$") | [(.chip|tonumber), (.pin|tonumber)]) | unique | length) == 3);
      def compatible($t):
        if .support_f81439 == "y" then
          ($t.mode != "uart") and ($t.mode != "485" or ($t.wires // 2) == 2)
        elif .interface == "switchable" then ($t | has("mode_gpio"))
        else ((.interface // $t.mode) == $t.mode) end;
      def validwires($m; $w):
        if $m == "422" then $w == 4 else ($w == 2 or $w == 4) end;
      def valid_mode_gpio:
        type == "object" and length > 0 and
        all(to_entries[]; (.key | test("^gpiochip(0|[1-9][0-9]*) (0|[1-9][0-9]*)$"))
          and (.value == 0 or .value == 1));
      .Test_items.UART as $u |
      ($u.devices | type == "array" and length > 0) and
      ($u.test | type == "array" and length > 0) and
      (all($u.devices[]; (.name | validname) and
        ((.support_f81439 == "y") or (.support_f81439 == "n")) and
        ((has("interface") | not) or (.interface == "232" or .interface == "422" or .interface == "485" or .interface == "uart" or (.interface == "switchable" and .name != "auto"))) and
        (if .support_f81439 == "y" then gpio_valid and .name != "auto" and ((.interface // "switchable") == "switchable") else true end))) and
      (($u.devices | map(.name) | unique | length) == ($u.devices | length)) and
      (all($u.test[]; . as $t |
        ($t.mode == "232" or $t.mode == "422" or $t.mode == "485" or $t.mode == "uart") and
        ($t.dev1 | validname) and ($t.dev2 | validname) and
        (if ($t | has("wires")) then validwires($t.mode; $t.wires) else true end) and
        (any($u.devices[]; .name == $t.dev1 and compatible($t))) and
        (any($u.devices[]; .name == $t.dev2 and compatible($t))) and
        (if ($t | has("mode_gpio")) then
          ($t.mode != "uart") and ($t.mode_gpio | valid_mode_gpio) and
          (all($u.devices[] | select(.name == $t.dev1 or .name == $t.dev2); .support_f81439 == "n"))
        else true end) and
        (if $t.mode == "485" and ($t.wires // 2) == 2 then $t.dev1 != $t.dev2 else true end))) and
      (if $override != "" then any($u.test[]; .mode == "232") else true end)
    ' "$CONFIG_FILE" >/dev/null; then
        save_text_log "[ERROR] Invalid UART config: check devices, mode, wires, interface, mode GPIOs and duplicate/undefined names."
        return "$CONFIG_INVALID"
    fi
}

function UART_TEST_main()
{
    local rows dev1 dev2 mode wires index has_mode_gpio dev support rc
    local -a endpoints switch_devs mode_cmd cmd
    rows=$(jq -r --arg override "$WIRE_OVERRIDE" '
      .Test_items.UART.test | to_entries[] | .key as $index | .value | . as $t |
      [ .dev1, .dev2, .mode,
        (if .mode == "232" and $override != "" then ($override | tonumber)
         else (.wires // (if .mode == "422" then 4 else 2 end)) end),
        $index, has("mode_gpio") ] | @tsv
    ' "$CONFIG_FILE") || return "$CONFIG_INVALID"

    while IFS=$'\t' read -r dev1 dev2 mode wires index has_mode_gpio; do
        save_text_log "[INFO] DEV1=$dev1, DEV2=$dev2, Interface=$mode, Wires=$wires"
        endpoints=("$dev1")
        if [[ "$dev1" != "$dev2" ]]; then
            endpoints+=("$dev2")
        else
            save_text_log "[INFO] $dev1: Loopback test"
        fi
        switch_devs=()
        for dev in "${endpoints[@]}"; do
            support=$(jq -r --arg dev "$dev" '.Test_items.UART.devices[] | select(.name==$dev) | .support_f81439' "$CONFIG_FILE") || return "$CONFIG_INVALID"
            if [[ "$support" == "y" ]]; then
                save_text_log "[INFO] $dev supports F81439; set mode $mode"
                switch_devs+=("$dev")
            fi
        done
        # Bound the complete Python process where timeout is available.
        cmd=(python3 -u "$SCRIPT_DIR/uart_rw.py" "$dev1" "$dev2" "$mode" "$wires")
        if command -v timeout >/dev/null 2>&1; then
            cmd=(timeout 15 "${cmd[@]}")
        fi
        if [[ "$has_mode_gpio" == true ]]; then
            cmd=(bash "$SCRIPT_DIR/F81439-mode.sh" --test-index "$index" "$mode" "$CONFIG_FILE" -- "${cmd[@]}")
        elif (( ${#switch_devs[@]} > 0 )); then
            mode_cmd=(bash "$SCRIPT_DIR/F81439-mode.sh" "${switch_devs[0]}" "$mode" "$CONFIG_FILE")
            if (( ${#switch_devs[@]} > 1 )); then
                mode_cmd+=(--peer "${switch_devs[1]}")
            fi
            cmd=("${mode_cmd[@]}" -- "${cmd[@]}")
        fi
        "${cmd[@]}" 2>&1 | tee -a "$OUTPUT_DIR/loop_${loop}_uart.log"
        local -a status=("${PIPESTATUS[@]}")
        rc=${status[0]}
        if [[ "$rc" == 70 || "$rc" == 71 ]]; then
            save_text_log "[ERROR] UART mode GPIO setup/hold failed (exit=$rc)"
            return "$MODE_SET_FAIL"
        fi
        if [[ "$rc" -ne 0 || "${status[1]}" -ne 0 ]]; then
            save_text_log "[ERROR] UART transfer failed (python/timeout exit=$rc, log exit=${status[1]})"
            return "$UART_TEST_FAIL"
        fi
    done <<< "$rows"
    return "$UART_TEST_PASS"
}

function load_config()
{
    local ret dev names
    validate_config || return $?
    prepare_runtime_config || return $?
    validate_config || return $?
    # Only require endpoints actually used by a test case.
    names=$(jq -r '[.Test_items.UART.test[] | .dev1, .dev2] | unique[]' "$CONFIG_FILE") || return "$CONFIG_INVALID"
    while IFS= read -r dev; do
        if [[ ! -c "$dev" ]]; then
            save_text_log "[ERROR] Device not found: $dev"
            return "$DEV_NOT_FOUND"
        fi
    done <<< "$names"
    return "$UART_TEST_PASS"
}

function main()
{
  local time="${1:-}"
  local config="${2:-}"
  if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Usage: $0 [loop-index] [config.json] [2|4]"
    echo "Optional wire override applies to RS232 tests only; otherwise use JSON wires."
    return 0
  fi
  if [[ $# -gt 3 || ( -n "${3:-}" && "${3:-}" != 2 && "${3:-}" != 4 ) ]]; then
    echo "Usage: $0 [loop-index] [config.json] [2|4]" >&2
    return "$CONFIG_INVALID"
  fi
  WIRE_OVERRIDE="${3:-}"
  mkdir -p "$OUTPUT_DIR" || return "$UART_TEST_FAIL"
  if ! command -v jq >/dev/null || ! command -v python3 >/dev/null; then
    save_text_log "[ERROR] jq and python3 are required"
    return "$CONFIG_INVALID"
  fi

  # Check loop time
  if [[ -n "$time" && "$time" =~ ^[0-9]+$ ]] ; then
    loop=$time
  else
    echo "UART test once !"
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
    if [[ ! -f "$CONFIG_FILE" ]]; then
      CONFIG_FILE="$SCRIPT_DIR/defconfig.json"
    fi
    echo "Using default config!"
  fi

  load_config
  ret=$?
  if [[ $ret != 0 ]]; then
    return "$ret"
  fi

  # Run test
  UART_TEST_main
  return $?
}

# Display a single final result on the interactive console in normal mode.
# Preserve detailed diagnostics in the log and in DEBUG mode.
function report_result()
{
  local result="$1" message
  if [[ "$result" -eq "$UART_TEST_PASS" ]]; then
    message="UART [PASS]"
  else
    message="UART [FAIL]"
    if [[ -d "$OUTPUT_DIR" ]]; then
      save_error_num_log "$result"
    fi
  fi

  if [[ -d "$OUTPUT_DIR" ]]; then
    printf '%s\n' "$message" >> "$OUTPUT_DIR/loop_${loop}_uart.log"
  fi

  if [[ -z "${DEBUG:-}" && -t 1 ]]; then
    clear -x 2>/dev/null || true
  fi
  printf '%s\n' "$message"
}

main "$@"
ret=$?
if [[ "${1:-}" != "--help" && "${1:-}" != "-h" ]]; then
  report_result "$ret"
fi
exit "$ret"
