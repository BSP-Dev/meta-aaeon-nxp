#!/bin/bash

# --------------------------------------
# LAN test
# --------------------------------------

#########
# DEBUG (if define to enabled DEBUG mode)
# DEBUG=1
#########

loop=0

# --------------------------------------
# Return case list
# --------------------------------------

LAN_TEST_PASS=0
LAN_TEST_FAIL=1
INTERFACE_NOT_FOUND=2
NUM_NOT_MATCH=3
PACKAGE_LOSS=4
LINK_DOWN=5
DHCP_FAILED=6
NO_GATEWAY=7

LAN_TEST_RESULT=$LAN_TEST_PASS

return_msg_str_list="
LAN_TEST_PASS
LAN_TEST_FAIL
INTERFACE_NOT_FOUND
NUM_NOT_MATCH
PACKAGE_LOSS
LINK_DOWN
DHCP_FAILED
NO_GATEWAY
"

return_msg_str_list=($return_msg_str_list)


# --------------------------------------
# Configuration
# --------------------------------------

CONFIG_FILE="defconfig.json"

# Ping configuration
PING_COUNT=3
PING_MIN_SUCCESS=2
PING_TIMEOUT=2

# DHCP timeout
DHCP_TIMEOUT=20


# --------------------------------------
# Logging functions
# --------------------------------------

function save_error_num_log()
{
    local error_num=$1
    local ts
    local msg

    [ "$error_num" != 0 ] && LAN_TEST_RESULT=$LAN_TEST_FAIL

    ts=$(date +"%Y-%m-%d_%H-%M-%S")
    msg="[ERROR] $ts: LAN_TEST_FAIL - ${return_msg_str_list[$error_num]}"

    echo "$msg"
    echo "$msg" >> "output/lan/loop_${loop}_lan.log"
}


function save_text_log()
{
    echo "$@"
    echo "$@" >> "output/lan/loop_${loop}_lan.log"
}


# --------------------------------------
# Exclude wireless / mobile network devices
# --------------------------------------
# Return 0: wireless/WWAN/Bluetooth interface (exclude from LAN test)
# Return 1: not identified as a wireless interface
#
# Check both interface names and sysfs/driver information, since some
# WWAN drivers expose ARPHRD_ETHER (type 1) like wired Ethernet.
# Do not exclude every USB NIC: a USB-to-Ethernet adapter may be valid LAN.
# --------------------------------------

function is_wireless_or_wwan_interface()
{
    local iface=$1
    local net_path="/sys/class/net/$iface"
    local driver=""

    # Common Linux Wi-Fi, WWAN and Bluetooth network interface names.
    case "$iface" in
        wl*|wwan*|wwp*|rmnet*|ccmni*|pdp*|mhi*|mbim*|bnep*)
            return 0
            ;;
    esac

    # Kernel wireless class attributes (also work for renamed Wi-Fi NICs).
    if [[ -e "$net_path/wireless" ]] || \
       [[ -e "$net_path/phy80211" ]]; then
        return 0
    fi

    # Exclude recognized cellular and Wi-Fi drivers even if named ethX.
    # Keep generic cdc_ether/cdc_ncm drivers: they can be wired USB NICs.
    if [[ -L "$net_path/device/driver" ]]; then
        driver=$(basename "$(readlink -f "$net_path/device/driver")")
        case "$driver" in
            qmi_wwan*|cdc_mbim*|mhi_net*|iosm*|mtk_t7xx*|rmnet*|ipa*|\
            iwlwifi*|brcmfmac*|mwifiex*|ath9k*|ath10k*|ath11k*|ath12k*|\
            rtw88*|rtw89*|rtl8xxxu*|mt76*)
                return 0
                ;;
        esac
    fi

    return 1
}


# --------------------------------------
# Find Ethernet interfaces automatically
# --------------------------------------

function find_lan_interfaces()
{
    local path
    local iface
    local iface_type
    local interfaces=""

    for path in /sys/class/net/*; do

        [ -e "$path" ] || continue

        iface=$(basename "$path")

        #
        # Skip loopback
        #
        [[ "$iface" == "lo" ]] && continue

        #
        # Physical network interfaces normally have
        # /sys/class/net/<iface>/device
        #
        # This filters out:
        #   docker0
        #   br0
        #   virbr0
        #   vethXXXX
        #   dummy0
        #   etc.
        #
        [[ ! -e "/sys/class/net/$iface/device" ]] && continue

        #
        # Ethernet interface type:
        # ARPHRD_ETHER = 1
        #
        iface_type=$(cat "/sys/class/net/$iface/type" 2>/dev/null)

        [[ "$iface_type" != "1" ]] && continue

        #
        # Exclude WLAN, WWAN and Bluetooth network interfaces.
        # Wireless/WWAN devices may also report interface type 1.
        #
        if is_wireless_or_wwan_interface "$iface"; then
            if [[ -n "$DEBUG" ]]; then
                echo "[DEBUG] Skipping wireless/WWAN interface: $iface" >&2
            fi
            continue
        fi

        #
        # Add detected Ethernet interface
        #
        interfaces+="$iface "
    done

    echo "$interfaces"
}


# --------------------------------------
# Check Ethernet link
# --------------------------------------

function check_link_status()
{
    local iface=$1
    local carrier

    #
    # Make sure interface is administratively UP
    #
    if ! ip link set "$iface" up 2>/dev/null; then
        save_text_log "[ERROR] Failed to bring $iface up"
        return 1
    fi

    #
    # Give PHY/driver a short moment to update carrier
    #
    sleep 1

    #
    # Preferred method:
    # /sys/class/net/<iface>/carrier
    #
    # 1 = link detected
    # 0 = no link
    #
    if [[ -r "/sys/class/net/$iface/carrier" ]]; then

        carrier=$(cat "/sys/class/net/$iface/carrier" 2>/dev/null)

        if [[ "$carrier" == "1" ]]; then
            save_text_log "[INFO] $iface link detected"
            return 0
        fi

        if [[ "$carrier" == "0" ]]; then
            save_text_log "[ERROR] $iface link is down"
            return 1
        fi
    fi

    #
    # Fallback to ethtool
    #
    if command -v ethtool >/dev/null 2>&1; then

        if ethtool "$iface" 2>/dev/null \
            | grep -q "Link detected: yes"; then

            save_text_log "[INFO] $iface link detected"
            return 0
        fi
    fi

    save_text_log "[ERROR] Cannot detect Ethernet link on $iface"

    return 1
}


# --------------------------------------
# Get IPv4 address
# --------------------------------------

function get_ipv4_address()
{
    local iface=$1

    ip -4 -o addr show dev "$iface" scope global 2>/dev/null \
        | awk '{print $4}' \
        | cut -d/ -f1 \
        | head -n 1
}


# --------------------------------------
# Check IP address and run DHCP if needed
# --------------------------------------

function ensure_ip_address()
{
    local iface=$1
    local ip_addr
    local dhcp_ret

    #
    # Check current IPv4 address
    #
    ip_addr=$(get_ipv4_address "$iface")

    if [[ -n "$ip_addr" ]]; then
        save_text_log "[INFO] $iface IPv4 address: $ip_addr"
        return 0
    fi

    save_text_log "[WARN] $iface has no IPv4 address"
    save_text_log "[INFO] Trying DHCP on $iface ..."

    #
    # Make sure interface is UP
    #
    if ! ip link set "$iface" up 2>/dev/null; then
        save_text_log "[ERROR] Failed to bring $iface up"
        return $DHCP_FAILED
    fi

    # Prefer the existing client; allow newer Yocto images to use dhcpcd.
    local -a dhcp_cmd
    if command -v dhclient >/dev/null 2>&1; then
        dhcp_cmd=(dhclient -1 "$iface")
    elif command -v dhcpcd >/dev/null 2>&1; then
        dhcp_cmd=(dhcpcd -4 -1 -L -t "$DHCP_TIMEOUT" "$iface")
    elif command -v udhcpc >/dev/null 2>&1; then
        dhcp_cmd=(udhcpc -i "$iface" -n -q)
    else
        save_text_log "[ERROR] No DHCP client (dhclient/dhcpcd/udhcpc)"
        return $DHCP_FAILED
    fi
    timeout "$DHCP_TIMEOUT" "${dhcp_cmd[@]}"
    dhcp_ret=$?
    if [ "$dhcp_ret" -ne 0 ]; then
        save_text_log "[WARN] DHCP client returned error: $dhcp_ret"
    fi

    #
    # Check IPv4 again
    #
    ip_addr=$(get_ipv4_address "$iface")

    if [[ -z "$ip_addr" ]]; then
        save_text_log "[ERROR] Failed to get IPv4 address on $iface"
        return $DHCP_FAILED
    fi

    save_text_log "[OK] DHCP acquired IPv4 address on $iface: $ip_addr"

    return 0
}


# --------------------------------------
# LAN test
# --------------------------------------

function LAN_TEST_main()
{
    local iface
    local ip_addr
    local PING_SERVER
    local ping_result
    local packets_received
    local packets_lost
    local success_percent
    local ret

    for iface in $IFACES; do

        save_text_log "[INFO] ========================================"
        save_text_log "[INFO] Starting to test $iface"

        #
        # Check Ethernet link
        #
        check_link_status "$iface"

        ret=$?

        if [ "$ret" -ne 0 ]; then
            save_error_num_log $LINK_DOWN
            return $LINK_DOWN
        fi

        #
        # Check IPv4 address.
        # If no IPv4 address exists, try DHCP.
        #
        ensure_ip_address "$iface"

        ret=$?

        if [ "$ret" -ne 0 ]; then
            save_error_num_log $DHCP_FAILED
            return $DHCP_FAILED
        fi

        #
        # Show current IP
        #
        ip_addr=$(get_ipv4_address "$iface")

        save_text_log "[INFO] $iface IP address: $ip_addr"

        #
        # Get default gateway belonging to this interface
        #
        PING_SERVER=$(ip -4 route show default dev "$iface" 2>/dev/null \
            | awk '/default/ {print $3}' \
            | head -n 1)

        if [[ -z "$PING_SERVER" ]]; then
            save_text_log "[ERROR] No default gateway found on $iface"
            save_error_num_log $NO_GATEWAY
            return $NO_GATEWAY
        fi

        save_text_log "[INFO] $iface default gateway: $PING_SERVER"

        #
        # Ping configuration
        #
        save_text_log "[INFO] Ping server: $PING_SERVER"
        save_text_log "[INFO] Ping count: $PING_COUNT"
        save_text_log "[INFO] Minimum success required: $PING_MIN_SUCCESS"

        #
        # Ping gateway through current interface
        #
        ping_result=$(ping \
            -I "$iface" \
            -c "$PING_COUNT" \
            -W "$PING_TIMEOUT" \
            "$PING_SERVER" 2>/dev/null)

        #
        # Parse number of received packets
        #
        # Example:
        #
        # 3 packets transmitted, 2 received, 33% packet loss
        #
        packets_received=$(echo "$ping_result" \
            | awk -F',' '/packets transmitted/ {
                gsub(/[^0-9]/, "", $2)
                print $2
            }')

        #
        # If ping result cannot be parsed,
        # treat as zero packets received
        #
        if ! [[ "$packets_received" =~ ^[0-9]+$ ]]; then
            packets_received=0
        fi

        packets_lost=$((PING_COUNT - packets_received))
        success_percent=$((packets_received * 100 / PING_COUNT))

        #
        # Print ping result
        #
        save_text_log "[INFO] Ping result on $iface: $packets_received/$PING_COUNT packets received"
        save_text_log "[INFO] Packets lost: $packets_lost"
        save_text_log "[INFO] Success rate: ${success_percent}%"

        #
        # Check minimum successful packets
        #
        if [ "$packets_received" -lt "$PING_MIN_SUCCESS" ]; then

            save_text_log "[ERROR] Ping test failed on $iface"
            save_text_log "[ERROR] Required >= $PING_MIN_SUCCESS successful packets, got $packets_received"

            save_error_num_log $PACKAGE_LOSS

            return $PACKAGE_LOSS
        fi

        save_text_log "[OK] Interface $iface test passed !"

    done

    LAN_TEST_RESULT=$LAN_TEST_PASS

    return $LAN_TEST_RESULT
}


# --------------------------------------
# Load configuration
# --------------------------------------

function load_config()
{
    local num_ifaces

    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - using config file: $CONFIG_FILE"
    fi

    #
    # Get number of LAN interfaces from config
    #
    LAN_PORT=$(jq -r '.Test_items.LAN' "$CONFIG_FILE")

    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - Number of LAN ports: $LAN_PORT"
    fi

    #
    # Automatically find physical Ethernet interfaces
    #
    IFACES=$(find_lan_interfaces)

    num_ifaces=$(echo "$IFACES" | wc -w)

    #
    # No Ethernet interface found
    #
    if [[ -z "$IFACES" ]]; then

        save_error_num_log $INTERFACE_NOT_FOUND
        save_text_log "[ERROR] No physical Ethernet interfaces found"

        return $INTERFACE_NOT_FOUND
    fi

    #
    # Check interface count
    #
    if [ "$num_ifaces" -ne "$LAN_PORT" ]; then

        save_error_num_log $NUM_NOT_MATCH

        save_text_log "[ERROR] Interfaces number not matching to config"
        save_text_log "[ERROR] Config LAN ports: $LAN_PORT"
        save_text_log "[ERROR] Detected LAN ports: $num_ifaces"
        save_text_log "[ERROR] Detected interfaces: $IFACES"

        return $NUM_NOT_MATCH
    fi

    #
    # Show detected interfaces
    #
    save_text_log "[INFO] Detected $num_ifaces Ethernet interface(s):"

    for iface in $IFACES; do
        save_text_log "[INFO] Ethernet interface: $iface"
    done

    if [[ -n "$DEBUG" ]]; then

        echo "DEBUG - Detected Ethernet interfaces:"

        for iface in $IFACES; do
            echo "ETH: $iface"
        done

    fi

    return 0
}


# --------------------------------------
# Main
# --------------------------------------

function main()
{
    local time=$1
    local config=$2
    local ret
    local RET_VALUE

    mkdir -p output/lan

    #
    # Check loop time
    #
    if [[ -n "$time" ]] && [[ "$time" =~ ^[0-9]+$ ]]; then

        loop=$time

    else

        echo "LAN test once !"
        loop=1

    fi

    #
    # Check config file format
    #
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

    #
    # Check config file
    #
    if [[ ! -f "$CONFIG_FILE" ]]; then
        echo "Error: Config file not found: $CONFIG_FILE"
        return 1
    fi

    #
    # Load config
    #
    load_config

    ret=$?

    if [ "$ret" -ne 0 ]; then
        return "$ret"
    fi

    #
    # Run LAN test
    #
    LAN_TEST_main

    RET_VALUE=$?

    #
    # Clear screen when not debugging
    #
    if [[ -z "$DEBUG" ]]; then
        clear -x
    fi

    #
    # Show final result
    #
    if [ "$RET_VALUE" -eq 0 ]; then

        save_text_log "LAN [PASS]"

    else

        save_text_log "LAN [Fail]"

    fi

    return "$RET_VALUE"
}


main "$@"

ret=$?

exit "$ret"