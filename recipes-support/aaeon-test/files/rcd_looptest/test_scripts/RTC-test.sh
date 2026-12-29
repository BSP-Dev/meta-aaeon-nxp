#!/bin/bash
# RTC functional test, v1.4: test hardware clock directly, never set system time.
# Usage: RTC-test.sh [loop-index] [config.json]
set -u
export LC_ALL=C TZ=UTC
loop=${1:-1}
[[ $loop =~ ^[0-9]+$ ]] || loop=1
CONFIG_FILE=${2:-defconfig.json}
mkdir -p output/rtc || exit 1
LOG="output/rtc/loop_${loop}_rtc.log"
log() { printf '%s\n' "$*" | tee -a "$LOG"; }
fail() { log "[ERROR] $(date +%Y-%m-%d_%H-%M-%S): RTC_TEST_FAIL - $2"; return "$1"; }
# Exit codes 1..4 remain compatible; 5=write, 6=config/tool, 7=restore, 8=tick.
RTC_DEV=''
restore_needed=0
rtc() {
    if (( EUID == 0 )); then
        hwclock --rtc "$RTC_DEV" --utc --noadjfile "$@"
    else
        sudo hwclock --rtc "$RTC_DEV" --utc --noadjfile "$@"
    fi
}
# Linux arm64/arm and x86 use asm-generic ioctl encoding. The kernel ABI
# is nine native 32-bit signed ints, independent of pointer size.
write_rtc_epoch() {
    local -a cmd=(python3)
    if (( EUID != 0 )); then cmd=(sudo python3); fi
    "${cmd[@]}" - "$RTC_DEV" "$1" <<'PYRTC'
import fcntl
import os
import struct
import sys
import time

device, epoch = sys.argv[1], int(sys.argv[2])
try:
    tm = time.gmtime(epoch)
    data = struct.pack("=9i", tm.tm_sec, tm.tm_min, tm.tm_hour,
                       tm.tm_mday, tm.tm_mon - 1, tm.tm_year - 1900,
                       (tm.tm_wday + 1) % 7, tm.tm_yday - 1, 0)
    rtc_set_time = (1 << 30) | (len(data) << 16) | (ord("p") << 8) | 0x0a
    fd = os.open(device, os.O_RDWR | os.O_CLOEXEC)
    try:
        fcntl.ioctl(fd, rtc_set_time, data)
    finally:
        os.close(fd)
except (OSError, ValueError, OverflowError) as exc:
    print(f"RTC_SET_TIME {device}: {exc}", file=sys.stderr)
    sys.exit(1)
PYRTC
}
# Read timestamp with explicit timezone; use integer epoch seconds for comparisons.
read_rtc() {
    local raw attempt
    for attempt in 1 2 3; do
        if raw=$(rtc --show 2>&1); then
            date -d "$raw" +%s
            return $?
        fi
        printf '%s\n' "$raw" >&2
        if [[ $raw != *'Resource temporarily unavailable'* ]] || (( attempt == 3 )); then
            return 1
        fi
        printf '[WARN] RTC read temporarily unavailable, retry %d/2\n' "$attempt" >&2
        sleep 0.2
    done
}
mono() { local up rest; read -r up rest < /proc/uptime || return 1; printf '%s\n' "${up%%.*}"; }
format_time() { date -u -d "@$1" '+%Y-%m-%d %H:%M:%S UTC'; }
near_system_time() {
    local now
    now=$(date +%s) || return 1
    (( $1 >= now-2 && $1 <= now+2 ))
}
restore_rtc() {
    local before after actual
    log '[INFO] Restoring RTC from current system time'
    before=$(date +%s) || return 1
    local error
    if ! error=$(rtc --systohc 2>&1); then log "[ERROR] hwclock --systohc: $error"; return 1; fi
    actual=$(read_rtc 2>>"$LOG") || return 1
    after=$(date +%s) || return 1
    if (( actual < before-1 || actual > after+1 )); then
        log "[ERROR] RTC restore verification: epoch=$actual expected=$before..$after (+/-1s)"
        return 1
    fi
    log "[INFO] RTC restored: $(format_time "$actual")"
    restore_needed=0
}
finish() {
    local rc=$?
    trap - EXIT
    # Avoid a second TERM/INT interrupting best-effort restoration; SIGKILL cannot be caught.
    trap '' TERM INT
    if (( restore_needed )); then
        if ! restore_rtc; then fail 7 RESTORE_FAIL; rc=7; fi
    fi
    if (( rc == 0 )); then log 'RTC [PASS]'; else log 'RTC [Fail]'; fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

main() {
    local index attempt rc sync_conflict
    if [[ $# -ge 2 && -n ${2:-} ]]; then log "Using config: $CONFIG_FILE"; else log 'Using default config!'; fi
    if ! command -v hwclock >/dev/null || ! command -v jq >/dev/null || ! command -v python3 >/dev/null; then fail 6 TOOL_NOT_FOUND; return 6; fi
    if ! python3 -c "import fcntl, struct" 2>>"$LOG"; then fail 6 PYTHON_RTC_MODULE_MISSING; return 6; fi
    if (( EUID != 0 )) && ! command -v sudo >/dev/null; then fail 6 ROOT_REQUIRED; return 6; fi
    if ! index=$(jq -er '.Test_items.RTC | tostring | select(test("^[0-9]+$"))' "$CONFIG_FILE" 2>>"$LOG"); then
        fail 6 INVALID_RTC_CONFIG; return 6
    fi
    RTC_DEV="${RCD_RTC_DEV_DIR:-/dev}/rtc${index}"
    log "[INFO] RTC device: $RTC_DEV"
    if [[ ! -c $RTC_DEV ]]; then fail 2 DEVICE_NOT_FOUND; return 2; fi
    for attempt in 1 2 3; do
        sync_conflict=0
        test_rtc && return 0
        rc=$?
        # The kernel may periodically copy system time to the RTC. A retry
        # still has to pass the complete write, ticking and restore checks.
        if (( sync_conflict && attempt < 3 )); then
            log "[WARN] RTC reverted to system time during test; possible kernel RTC synchronization. Retrying ($attempt/2)."
            if ! restore_rtc; then fail 7 RESTORE_FAIL; return 7; fi
            continue
        fi
        case $rc in
            4) fail 4 TIME_DEVIATION ;;
            8) fail 8 RTC_NOT_TICKING ;;
        esac
        return "$rc"
    done
}

test_rtc() {
    local initial system_now target target_text start end actual first_elapsed second second_end delta error
    log '[INFO] Starting RTC read test'
    if ! initial=$(read_rtc 2>>"$LOG"); then fail 3 FAIL_TO_READ; return 3; fi
    log "[INFO] Initial RTC time: $(format_time "$initial")"
    system_now=$(date +%s) || return 1
    target=$((system_now+10))
    # Choose the opposite direction if RTC is already near the proposed target.
    if (( initial >= target-6 && initial <= target+6 )); then target=$((system_now-10)); fi
    target_text=$(format_time "$target") || return 1
    log '[INFO] Starting direct RTC write test via RTC_SET_TIME (system clock and NTP unchanged)'
    log "[INFO] Write RTC time: $target_text"
    start=$(mono) || return 1
    restore_needed=1
    if ! error=$(write_rtc_epoch "$target" 2>&1); then
        log "[ERROR] $error"
        fail 5 FAIL_TO_WRITE; return 5
    fi
    if ! actual=$(read_rtc 2>>"$LOG"); then fail 3 FAIL_TO_READ; return 3; fi
    end=$(mono) || return 1
    first_elapsed=$((end-start))
    log "[INFO] Read RTC time: $(format_time "$actual")"
    log "[INFO] Write delta: $((actual-target)) s (operation elapsed: ${first_elapsed}s)"
    # RTC seconds resolution and elapsed command time: allow +/-1 s quantization.
    if (( first_elapsed > 6 || actual < target-1 || actual > target+first_elapsed+1 )); then
        if (( first_elapsed <= 6 )) && near_system_time "$actual"; then sync_conflict=1; fi
        return 4
    fi
    sleep 2
    if ! second=$(read_rtc 2>>"$LOG"); then fail 3 FAIL_TO_READ; return 3; fi
    second_end=$(mono) || return 1
    delta=$((second-actual))
    log "[INFO] RTC ticking: $(printf '%+ds' "$delta")"
    if (( delta < 1 || delta > second_end-end+2 )); then
        if near_system_time "$second"; then sync_conflict=1; fi
        return 8
    fi
    if ! restore_rtc; then fail 7 RESTORE_FAIL; return 7; fi
    log '[INFO] RTC read / write / ticking / restore verification OK'
    return 0
}
main "$@"
exit $?
