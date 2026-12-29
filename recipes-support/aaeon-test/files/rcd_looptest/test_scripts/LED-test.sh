#!/bin/bash

SCRIPT_DIR="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
LED_LOOP=3
INTERVAL=0.5
OUTPUT_DIR="output/led"

save_text_log()
{
    printf '%s\n' "$*" | tee -a "$LOG_FILE"
}

# Firmware queries and explicit LED state writes are safe to retry.
run_mcu_command()
{
    local attempt output status transport_error
    for attempt in 1 2 3; do
        status=0
        output=$(timeout -k 1 5 m0cli "$@" 2>&1) || status=$?
        transport_error=false
        if [[ "$output" =~ Error[[:space:]]*:[[:space:]]*(Input|Output)[[:space:]]+Error ]]; then
            transport_error=true
        fi
        if (( status == 0 )) && ! "$transport_error" &&
           [[ ! "$output" =~ (^|[[:space:]])FAIL([[:space:]]|$) ]]; then
            printf '%s\n' "$output"
            return 0
        fi
        if (( attempt == 3 )) || { ! "$transport_error" && (( status != 124 && status != 137 )); }; then
            printf '%s\n' "$output"
            return 1
        fi
        save_text_log "[WARN] m0cli $* communication error (exit=$status), retry $attempt/2: $output" >&2
        sleep "$attempt"
    done
}

set_gpio_leds()
{
    local value=$1 gpio chip pin status
    for gpio in "${GPO_LIST[@]}"; do
        [[ "$gpio" =~ ^gpio(chip)?([0-9]+)[[:space:]]+([0-9]+)$ ]] || return 3
        chip=${BASH_REMATCH[2]}
        pin=${BASH_REMATCH[3]}
        status=0
        if [[ "$GPIO_V2" == true ]]; then
            # v2 holds its request until timeout stops it.
            timeout "$INTERVAL" gpioset -c "$chip" "$pin=$value" || status=$?
            [[ "$status" -eq 124 ]] && status=0
        else
            timeout "$INTERVAL" gpioset "$chip" "$pin=$value" || status=$?
        fi
        if [[ "$status" -ne 0 ]]; then
            save_text_log "[ERROR] Could not set gpiochip$chip line $pin to $value (exit=$status)."
            return 1
        fi
    done
}

set_mcu_leds()
{
    local value=$1 index output status=0
    for ((index=1; index<=LED_COUNT; index++)); do
        if ! output=$(run_mcu_command -c 0 -i "$index" -v "$value"); then
            save_text_log "[ERROR] MCU LED $index could not be set to $value: $output"
            status=1
            # When switching off, try every LED even if one command fails.
            [[ "$value" -eq 0 ]] || break
        fi
    done
    return "$status"
}

blink_leds()
{
    local set_leds=$1 round
    for ((round=1; round<=LED_LOOP; round++)); do
        save_text_log "[INFO] Round $round - Turn ON all LEDs"
        "$set_leds" 1 || return $?
        sleep "$INTERVAL"
        save_text_log "[INFO] Round $round - Turn OFF all LEDs"
        "$set_leds" 0 || return $?
        sleep "$INTERVAL"
    done
}

test_mcu_leds()
(
    if ! command -v m0cli >/dev/null; then
        save_text_log "[ERROR] m0cli is required for this LED controller."
        return 1
    fi

    local output version LED_COUNT=7
    if ! output=$(run_mcu_command -f); then
        save_text_log "[ERROR] Could not read MCU firmware version: $output"
        return 1
    fi
    version=$(awk '/firmware version:/ { print $3; exit }' <<< "${output//$'\r'/}")
    if [[ ! "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
        save_text_log "[ERROR] Missing or invalid MCU firmware version: $output"
        return 1
    fi
    if [[ "$version" == 5.2 ]]; then
        LED_COUNT=6
    fi
    save_text_log "[INFO] MCU firmware $version, blinking $LED_COUNT LEDs $LED_LOOP times."

    # Turn every LED off if a cycle fails or the test is interrupted.
    trap 'set_mcu_leds 0' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    blink_leds set_mcu_leds || return $?
    trap - EXIT
)

run_test()
{
    local config=$1 leds GPIO_V2=false
    local -a GPO_LIST
    if ! leds=$(jq -ce '
        .Test_items.LED |
        select(. == {"controller":"m0cli"} or
            (type == "array" and length > 0 and all(.[]; type == "string" and
                test("^gpio(chip)?[0-9]+[[:space:]]+[0-9]+$"))))
    ' "$config"); then
        save_text_log "[ERROR] LED config must select m0cli or list GPIO lines."
        return 3
    fi

    if [[ "$leds" == '{"controller":"m0cli"}' ]]; then
        test_mcu_leds
        return $?
    fi

    if ! command -v gpioset >/dev/null; then
        save_text_log "[ERROR] gpioset is required for GPIO LEDs."
        return 1
    fi
    if gpioset --help 2>&1 | grep -q -- '--chip'; then
        GPIO_V2=true
    fi
    mapfile -t GPO_LIST < <(jq -r '.[]' <<< "$leds")
    save_text_log "[INFO] GPIO LEDs: ${GPO_LIST[*]}"
    blink_leds set_gpio_leds
}

main()
{
    local loop=${1:-1} config=${2:-} status=0 LOG_FILE
    if [[ ! "$loop" =~ ^[0-9]+$ ]]; then
        loop=1
    fi
    if [[ -z "$config" ]]; then
        config=defconfig.json
        if [[ ! -f "$config" ]]; then
            config="$SCRIPT_DIR/defconfig.json"
        fi
    fi
    mkdir -p -- "$OUTPUT_DIR" || return 1
    LOG_FILE="$OUTPUT_DIR/loop_${loop}_led.log"
    run_test "$config" || status=$?
    if [[ "$status" -eq 0 ]]; then
        save_text_log "LED [PASS]"
    else
        save_text_log "LED [FAIL]"
    fi
    return "$status"
}

main "$@"
