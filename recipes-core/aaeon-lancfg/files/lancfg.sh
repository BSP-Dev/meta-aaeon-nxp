#!/bin/bash
# Configure up to two onboard Ethernet interfaces using SMARC EEPROM MACs.
# MAC slot assignment follows the detected interface order (natural sort).

set -u

SMARC_CFG="/usr/sbin/smarcCfg"
MDIO_TOOL="/usr/sbin/mdio-tool"
AT24_DRIVER="/sys/bus/i2c/drivers/at24"
NET_CLASS_DIR="/sys/class/net"
EEPROM_I2C_ID="1-0050"
MAX_MAC_PORTS=2

ETH_PORTS=()

log()  { printf '[lancfg] %s\n' "$*"; }
warn() { printf '[lancfg] WARNING: %s\n' "$*" >&2; }
err()  { printf '[lancfg] ERROR: %s\n' "$*" >&2; }

rebind_at24()
{
    # Only unbind if the EEPROM is already bound to at24.
    if [[ -L "${AT24_DRIVER}/${EEPROM_I2C_ID}" ]]; then
        printf '%s\n' "$EEPROM_I2C_ID" > "${AT24_DRIVER}/unbind" || return 1
    fi
    printf '%s\n' "$EEPROM_I2C_ID" > "${AT24_DRIVER}/bind" || return 1
}

detect_ethernet_ports()
{
    local net_path iface type
    ETH_PORTS=()

    for net_path in "${NET_CLASS_DIR}"/*; do
        [[ -e "$net_path" ]] || continue
        iface=${net_path##*/}

        # Ethernet link type = 1; only real devices (exclude lo, bridge,
        # VLAN, veth, etc.), and exclude wireless interfaces.
        [[ -r "${net_path}/type" ]] || continue
        type=$(<"${net_path}/type")
        [[ "$type" == "1" ]] || continue
        [[ -e "${net_path}/device" ]] || continue
        [[ -e "${net_path}/wireless" || -e "${net_path}/phy80211" ]] && continue

        ETH_PORTS+=("$iface")
    done

    # Consistent assignment: first detected port -> smarcCfg -0, second -> -1.
    if ((${#ETH_PORTS[@]} > 0)); then
        mapfile -t ETH_PORTS < <(printf '%s\n' "${ETH_PORTS[@]}" | LC_ALL=C sort -V)
    fi

    if ((${#ETH_PORTS[@]} == 0)); then
        err "No physical Ethernet interface detected."
        return 1
    fi

    log "Detected Ethernet ports: ${ETH_PORTS[*]}"
    if ((${#ETH_PORTS[@]} > MAX_MAC_PORTS)); then
        warn "Only the first ${MAX_MAC_PORTS} ports will be configured (EEPROM has two MAC slots)."
    fi
}

valid_mac()
{
    local mac=${1^^}
    [[ "$mac" =~ ^([[:xdigit:]]{2}:){5}[[:xdigit:]]{2}$ ]] || return 1
    [[ "$mac" != '00:00:00:00:00:00' && "$mac" != 'FF:FF:FF:FF:FF:FF' ]]
}

write_LAN_mac_address()
{
    local calc_checksum read_checksum iface index mac old_mac failures=0

    [[ -x "$SMARC_CFG" ]] || { err "$SMARC_CFG not found or not executable"; return 1; }

    # Preserve the original EEPROM checksum sequence (-p, -j, -k).
    calc_checksum=$("$SMARC_CFG" -p) || { err 'Failed to calculate EEPROM checksum'; return 1; }
    "$SMARC_CFG" -j >/dev/null || { err 'Failed to write EEPROM checksum'; return 1; }
    read_checksum=$("$SMARC_CFG" -k) || { err 'Failed to read EEPROM checksum'; return 1; }

    if [[ "$calc_checksum" != "$read_checksum" ]]; then
        err "EEPROM checksum mismatch: calculated=$calc_checksum, read=$read_checksum"
        return 1
    fi

    for index in "${!ETH_PORTS[@]}"; do
        (( index < MAX_MAC_PORTS )) || break
        iface=${ETH_PORTS[index]}
        mac=$("$SMARC_CFG" "-$index") || {
            err "Failed to read EEPROM MAC slot $index ($iface)"
            failures=1
            continue
        }
        mac=${mac^^}

        if ! valid_mac "$mac"; then
            err "Invalid EEPROM MAC slot $index for $iface: $mac"
            failures=1
            continue
        fi

        old_mac=$(<"${NET_CLASS_DIR}/${iface}/address") || {
            err "Unable to read current MAC for $iface"
            failures=1
            continue
        }

        log "${iface}: EEPROM slot ${index}, current=${old_mac}, target=${mac}"

        # Avoid disrupting a running interface if its MAC is already correct.
        if [[ "${old_mac,,}" != "${mac,,}" ]]; then
            if ! ip link set dev "$iface" down; then
                err "Failed to bring $iface down"
                failures=1
                continue
            fi
            if ! ip link set dev "$iface" address "$mac"; then
                err "Failed to update MAC on $iface"
                ip link set dev "$iface" up || true
                failures=1
                continue
            fi
        fi

        # Preserve original script behavior: bring configured ports up.
        if ! ip link set dev "$iface" up; then
            err "Failed to bring $iface up"
            failures=1
        fi
    done

    return "$failures"
}

write_LAN_LED_setting()
{
    local iface index failures=0

    if [[ ! -x "$MDIO_TOOL" ]]; then
        warn "$MDIO_TOOL not found; skipping PHY LED settings"
        return 0
    fi

    for index in "${!ETH_PORTS[@]}"; do
        (( index < MAX_MAC_PORTS )) || break
        iface=${ETH_PORTS[index]}
        log "Configuring PHY LED on $iface"

        # The register sequence comes from the original board-specific script.
        if ! "$MDIO_TOOL" w "$iface" 0x1f 0x0d04 ||
           ! "$MDIO_TOOL" w "$iface" 0x10 0x205b ||
           ! "$MDIO_TOOL" w "$iface" 0x11 0x0000; then
            warn "PHY LED configuration failed on $iface"
            failures=1
        fi

        # Always attempt to restore register page 0.
        if ! "$MDIO_TOOL" w "$iface" 0x1f 0x0000; then
            warn "Failed to restore PHY page 0 on $iface"
            failures=1
        fi
    done

    return "$failures"
}

main()
{
    local result=0

    command -v ip >/dev/null 2>&1 || { err "ip command not found"; return 1; }
    detect_ethernet_ports || return 1
    rebind_at24 || { err "Failed to rebind at24 EEPROM ($EEPROM_I2C_ID)"; return 1; }

    write_LAN_mac_address || result=1
    write_LAN_LED_setting || result=1

    if (( result == 0 )); then
        log "LAN configuration completed"
    fi
    return "$result"
}

main "$@"
