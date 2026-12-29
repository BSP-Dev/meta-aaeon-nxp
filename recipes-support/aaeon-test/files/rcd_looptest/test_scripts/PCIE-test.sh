#!/bin/bash
# Generic Linux PCIe RC test. Compatible with the original test runner.
# Usage: PCIE-test.sh [loop_number] [config.json]
# PCIE_TEST_MODE=auto|legacy|link|imx95 (compatibility alias)
# Link mode: PCIE_DEVICE_ID=vvvv:dddd or PCIE_BDF=dddd:bb:dd.f
# Optional: PCIE_EXPECT_GEN=3 PCIE_EXPECT_WIDTH=1 PCIE_EXPECT_DRIVER=ahci
# Optional: PCIE_CONTROLLER=<exact sysfs ancestor name>
# PCIE_EXPECT_DRIVER=none disables driver checking.
# No disk writes, no link retraining, no SoC-specific controller required.

SUPPORTED_MODULES=(QCA6174 RTL8822CE MT7921 RTL8852BE)

#########
# DEBUG (if defined, enable DEBUG mode)
# DEBUG=1
#########
SYSFS_ROOT=${PCIE_SYSFS_ROOT:-/sys}
PCI_DEVICES="$SYSFS_ROOT/bus/pci/devices"
TEST_MODE=${PCIE_TEST_MODE:-auto}
DEVICE_ID=${PCIE_DEVICE_ID,,}
TARGET_BDF=${PCIE_BDF,,}
CONTROLLER=${PCIE_CONTROLLER:-}
EXPECTED_GEN=${PCIE_EXPECT_GEN:-3}
EXPECTED_WIDTH=${PCIE_EXPECT_WIDTH:-1}
EXPECTED_DRIVER=${PCIE_EXPECT_DRIVER:-}
OUTPUT_DIR="output/pcie"
CONFIG_FILE=defconfig.json
loop=1
PCIE_TEST_PASS=0
PCIE_TEST_FAIL=1
DEVICE_NOT_FOUND=2
UNSUPPORT_MODULE=3
return_msg_str_list=(PCIE_TEST_PASS PCIE_TEST_FAIL DEVICE_NOT_FOUND UNSUPPORT_MODULE)

save_text_log() {
    printf '%s\n' "$*" | tee -a "$OUTPUT_DIR/loop_${loop}_pcie.log"
}
fail_test() {
    local code=$1; shift
    save_text_log "[ERROR] $*"
    save_text_log "[ERROR] $(date +'%Y-%m-%d_%H-%M-%S'): MiniCard_FAIL - ${return_msg_str_list[$code]}"
    return "$code"
}
read_attr() { cat "$1" 2>/dev/null; }
is_bdf() { [[ $1 =~ ^[[:xdigit:]]{4}:[[:xdigit:]]{2}:[[:xdigit:]]{2}\.[0-7]$ ]]; }
pci_id() {
    local v d
    v=$(read_attr "$1/vendor") || return 1
    d=$(read_attr "$1/device") || return 1
    printf '%s:%s\n' "${v#0x}" "${d#0x}"
}
# Find the topmost upstream PCI bridge via the physical sysfs topology.
# Integrated RC endpoints have no upstream PCI bridge and are excluded.
find_root_port() {
    local parent root='' cls
    parent=$(dirname "$1")
    while is_bdf "${parent##*/}"; do
        cls=$(read_attr "$parent/class")
        [[ $cls == 0x0604* ]] && root=$parent
        parent=$(dirname "$parent")
    done
    [[ -n $root ]] || return 1
    printf '%s\n' "$root"
}

legacy_test() {
    local info module line bdf matched=0
    save_text_log '[INFO] Checking legacy Wi-Fi modules ...'
    if ! info=$(LC_ALL=C lspci -D); then
        fail_test "$PCIE_TEST_FAIL" 'Unable to execute lspci'; return $?
    fi
    for module in "${SUPPORTED_MODULES[@]}"; do
        while IFS= read -r line; do
            [[ -n $line ]] || continue
            matched=1
            bdf=${line%%[[:space:]]*}
            if [[ -d $PCI_DEVICES/$bdf ]]; then
                save_text_log "[OK] Found supported module: $module"
                save_text_log "[OK] PCIe device: $bdf (enumeration only)"
                return 0
            fi
        done < <(printf '%s\n' "$info" | grep -iF "$module")
    done
    if (( matched )); then
        fail_test "$DEVICE_NOT_FOUND" 'Supported Wi-Fi device missing from sysfs'
    else
        fail_test "$UNSUPPORT_MODULE" 'No supported Wi-Fi module found'
    fi
}

# Compatibility defaults: i.MX95 uses JMB585 even when the device is absent.
# Other platforms keep legacy Wi-Fi priority, then auto-detect JMB585.
# Explicit link settings always take priority in auto mode.
detect_mode() {
    local dev info module
    case "$TEST_MODE" in
        imx95) TEST_MODE=link ;;
        legacy|link) ;;
        auto)
            if [[ -n ${PCIE_DEVICE_ID:-}${PCIE_BDF:-}${PCIE_EXPECT_GEN:-}${PCIE_EXPECT_WIDTH:-}${PCIE_EXPECT_DRIVER:-}${PCIE_CONTROLLER:-} ]]; then
                TEST_MODE=link
            elif [[ -r $SYSFS_ROOT/firmware/devicetree/base/compatible ]] &&
                 tr '\000' '\n' < "$SYSFS_ROOT/firmware/devicetree/base/compatible" | grep -qx 'fsl,imx95'; then
                TEST_MODE=link
            else
                TEST_MODE=legacy
                info=$(LC_ALL=C lspci -D 2>/dev/null) || info=''
                for module in "${SUPPORTED_MODULES[@]}"; do
                    if grep -qiF "$module" <<< "$info"; then return 0; fi
                done
                for dev in "$PCI_DEVICES"/*; do
                    [[ -d $dev ]] || continue
                    if [[ $(pci_id "$dev") == 197b:0585 ]]; then TEST_MODE=link; break; fi
                done
            fi ;;
        *) fail_test "$PCIE_TEST_FAIL" "Invalid PCIE_TEST_MODE: $TEST_MODE"; return $? ;;
    esac
}

validate_link_config() {
    case "$EXPECTED_GEN" in
        1) EXPECTED_SPEED=2.5 ;;
        2) EXPECTED_SPEED=5 ;;
        3) EXPECTED_SPEED=8 ;;
        4) EXPECTED_SPEED=16 ;;
        5) EXPECTED_SPEED=32 ;;
        6) EXPECTED_SPEED=64 ;;
        *) fail_test "$PCIE_TEST_FAIL" 'PCIE_EXPECT_GEN must be 1-6'; return $? ;;
    esac
    if [[ ! $EXPECTED_WIDTH =~ ^(1|2|4|8|12|16|32)$ ]]; then
        fail_test "$PCIE_TEST_FAIL" 'Invalid PCIE_EXPECT_WIDTH'; return $?
    fi
    if [[ -z $DEVICE_ID && -z $TARGET_BDF ]]; then DEVICE_ID=197b:0585; fi
    if [[ -n $DEVICE_ID && ! $DEVICE_ID =~ ^[0-9a-f]{4}:[0-9a-f]{4}$ ]]; then
        fail_test "$PCIE_TEST_FAIL" 'PCIE_DEVICE_ID must be vvvv:dddd'; return $?
    fi
    if [[ -n $TARGET_BDF ]] && ! is_bdf "$TARGET_BDF"; then
        fail_test "$PCIE_TEST_FAIL" 'PCIE_BDF must be dddd:bb:dd.f'; return $?
    fi
    if [[ $CONTROLLER == */* ]]; then
        fail_test "$PCIE_TEST_FAIL" 'PCIE_CONTROLLER must be one sysfs path component'; return $?
    fi
    return 0
}

check_link() {
    local path=$1 role=$2 speed width number info status pattern
    if ! speed=$(read_attr "$path/current_link_speed") ||
       ! width=$(read_attr "$path/current_link_width"); then
        # Older BSP fallback: actual negotiated status, never LnkCap.
        info=$(LC_ALL=C lspci -Dvv -s "${path##*/}" 2>/dev/null) || info=''
        status=$(printf '%s\n' "$info" | grep -m1 -E '^[[:space:]]*LnkSta:')
        pattern='LnkSta:[[:space:]]*Speed[[:space:]]+([0-9.]+)[[:space:]]*GT/s.*Width[[:space:]]+x([0-9]+)'
        if [[ $status =~ $pattern ]]; then
            speed="${BASH_REMATCH[1]} GT/s"
            width=${BASH_REMATCH[2]}
        else
            save_text_log "[ERROR] $role (${path##*/}): Link status unavailable"
            return 1
        fi
    fi
    save_text_log "[INFO] $role (${path##*/}): Speed=$speed, Width=x$width"
    if [[ $speed =~ ^([0-9]+(\.[0-9]+)?)[[:space:]]*GT/s([[:space:]]PCIe)?$ ]]; then
        number=${BASH_REMATCH[1]}
        # Normalize trailing zeroes without floating-point dependencies.
        if [[ $number == *.* ]]; then
            while [[ $number == *0 ]]; do number=${number%0}; done
            number=${number%.}
        fi
    else
        number='unknown'
    fi
    if [[ $number != "$EXPECTED_SPEED" || $width != "$EXPECTED_WIDTH" ]]; then
        save_text_log "[ERROR] $role: Expected Gen${EXPECTED_GEN} x${EXPECTED_WIDTH} (${EXPECTED_SPEED} GT/s)"
        return 1
    fi
    return 0
}

report_disks() {
    local path=$1 disk disk_path found=0
    for disk in "$SYSFS_ROOT/class/block"/sd*; do
        [[ -e $disk && ! -e $disk/partition ]] || continue
        disk_path=$(readlink -f "$disk") || continue
        if [[ $disk_path == "$path"/* ]]; then
            save_text_log "[INFO] SATA disk detected: /dev/${disk##*/}"
            found=1
        fi
    done
    (( found )) || save_text_log '[INFO] No SATA disk enumerated'
}

link_test() {
    local dev path id cls root driver required failed=0 count=0
    validate_link_config || return $?
    save_text_log "[INFO] Expected PCIe Gen${EXPECTED_GEN} x${EXPECTED_WIDTH}"
    save_text_log "[INFO] Target PCI ID: ${DEVICE_ID:-any}; BDF: ${TARGET_BDF:-auto}; Controller: ${CONTROLLER:-auto}"
    for dev in "$PCI_DEVICES"/*; do
        [[ -d $dev ]] || continue
        [[ -z $TARGET_BDF || ${dev##*/} == "$TARGET_BDF" ]] || continue
        id=$(pci_id "$dev") || continue
        [[ -z $DEVICE_ID || $id == "$DEVICE_ID" ]] || continue
        cls=$(read_attr "$dev/class") || continue
        [[ $cls != 0x06* && $cls != 0x0807* ]] || continue
        path=$(readlink -f "$dev") || continue
        [[ -z $CONTROLLER || $path == */"$CONTROLLER"/* ]] || continue
        root=$(find_root_port "$path") || continue
        count=$((count+1))
        save_text_log "[OK] Found external endpoint: $id (${dev##*/})"
        # Direct attachment: root and endpoint represent the same link.
        # For switches, validate root-facing and endpoint-facing links only.
        if [[ $(dirname "$path") != "$root" ]]; then
            save_text_log '[INFO] Switch topology: intermediate links not validated'
        fi
        check_link "$root" 'Root Port' || failed=1
        check_link "$path" 'Endpoint' || failed=1
        driver=$(readlink "$path/driver" 2>/dev/null) || driver=''
        driver=${driver##*/}
        required=$EXPECTED_DRIVER
        if [[ -z $required && $id == 197b:0585 ]]; then required=ahci; fi
        save_text_log "[INFO] Kernel driver: ${driver:-unbound}"
        if [[ -n $required && $required != none && $driver != "$required" ]]; then
            save_text_log "[ERROR] Expected driver: $required"
            failed=1
        fi
        [[ $driver != ahci ]] || report_disks "$path"
    done
    if (( count == 0 )); then
        fail_test "$DEVICE_NOT_FOUND" 'Expected external PCIe endpoint not found'; return $?
    fi
    if (( failed )); then
        fail_test "$PCIE_TEST_FAIL" 'PCIe link / driver check failed'; return $?
    fi
    save_text_log "[OK] PCIe Gen${EXPECTED_GEN} x${EXPECTED_WIDTH} link check passed ($count endpoint(s))"
    save_text_log '[INFO] Data transfer NOT TESTED'
    return 0
}

PCIE_TEST_main() {
    detect_mode || return $?
    save_text_log "[INFO] Test mode: $TEST_MODE"
    case "$TEST_MODE" in
        legacy) legacy_test ;;
        link) link_test ;;
    esac
}
main() {
    local time=${1:-} config=${2:-} ret
    mkdir -p "$OUTPUT_DIR" || return "$PCIE_TEST_FAIL"
    if [[ $time =~ ^[0-9]+$ ]]; then loop=$time; else echo 'PCIE test once !'; fi
    if [[ -n $config ]]; then
        if [[ $config == *.json ]]; then CONFIG_FILE=$config; echo "Using config: $config"
        else echo 'Error: Config file must be a .json file.'; return "$PCIE_TEST_FAIL"; fi
    else echo 'Using default config!'; fi
    # As in original script, JSON path is accepted but contents are not parsed.
    if [[ -n ${DEBUG:-} ]]; then
        save_text_log "DEBUG - using config file: $CONFIG_FILE"
    fi
    PCIE_TEST_main; ret=$?

    # Restore the original console behavior: keep all messages in DEBUG mode.
    # Only clear an interactive terminal; never clear redirected output.
    if [[ -z ${DEBUG:-} && -t 1 && -n ${TERM:-} && ${TERM:-} != dumb ]]; then
        clear -x 2>/dev/null || true
    fi
    if (( ret == 0 )); then save_text_log 'PCIE [PASS]'; else save_text_log 'PCIE [Fail]'; fi
    return "$ret"
}
main "$@"
exit $?
