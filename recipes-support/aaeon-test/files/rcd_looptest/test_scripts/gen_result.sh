#! /bin/bash
# Version: v0.1
VERSION=0.1

#########
# DEBUG (if define to enabled DEBUG mode)
# DEBUG=1
#########

CONFIG_FILE="defconfig.json"
MACHINE_MAC=""
EEPROM_CMD=""
TEST_ITEMS=()

function help()
{
    echo "Usage: ./gen_result.sh <defconfig.json>"
    echo
    echo "Descriptions:"
    echo "  Generate the test result based on the test items in configuration file for PE."
    echo
    echo "Arguments:"
    echo "  <defconfig.json>   Path to the json configuration file containing test items."
    echo
    echo "Example:"
    echo "  ./gen_result.sh"
    echo "  ./gen_result.sh defconfig.json"
    exit 0
}

function load_config()
{
    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - using config file: $CONFIG_FILE"
    fi
    if [ ! -f "$CONFIG_FILE" ]; then
        echo "[ERROR] Configuration file not found !"
        exit 1
    fi
    # Get EEPROM command for MACHINE
    EEPROM_CMD=$(jq -r '.EEPROM' $CONFIG_FILE)
    if [[ -z "$EEPROM_CMD" ]]; then
        echo "[ERROR] EEPROM command not found !"
        exit 1
    fi
    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - EEPROM command: $EEPROM_CMD"
    fi
    # Get test items from configuration
    mapfile -t test_items < <(jq -r '.Order[]' "$CONFIG_FILE")
    for item in "${test_items[@]}"; do
        TEST_ITEMS+=("$item")
    done
    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - Test items: ${TEST_ITEMS[*]}"
    fi
}

function main()
{
    local config=$1
    # Load Config
    if [[ -n "$config" ]]; then
        if [[ "$config" == *.json ]]; then
            CONFIG_FILE="$config"
            echo "Using config: $config"
        else
            echo "[Error] Config file must be a .json file."
            exit 1
        fi
    else
        echo "Using default config!"
    fi
    load_config

    # Get current LAN MAC from ETH0
    if [[ -d "/sys/class/net/eth0" ]]; then
        MACHINE_MAC=$(cat /sys/class/net/eth0/address | tr -d ':')
        echo "Get mac address: $MACHINE_MAC"
    else
        echo "[ERROR] ETH0 interface not found !"
        exit 1
    fi
    # Compare MAC from EEPROM
    EEPROM_MAC=$(${EEPROM_CMD} "-0" | tr -d ':')
    if [ "$MACHINE_MAC" != "$EEPROM_MAC" ]; then
        echo "[ERROR] MAC not match !"
        exit 1
    fi
    # Get Serial Number from EEPROM
    SERIAL_NUM=$(${EEPROM_CMD} "-s")
    if ! [[ "$SERIAL_NUM" =~ ^[0-9]+$ ]]; then
        echo "[ERROR] Serial number is not numeric"
        exit 1
    fi
    # Read configuration file and get all test items
    if [ ! -d "output" ]; then
        echo "[ERROR] There is not output results, please test items first."
        exit 1
    fi

    LOG_FILE_NAME="$EEPROM_MAC-$SERIAL_NUM.log"
    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - Log file name: ${LOG_FILE_NAME}"
    fi
    for item in "${TEST_ITEMS[@]}"; do
        # Check each item
        lower_item=${item,,}
        dir="output/${lower_item}"
        if [ ! -d "$dir" ]; then
            echo "[$item]: untested !" >> $LOG_FILE_NAME
        else
            # Pick the newest .log if multiple exist
            log_file=$(ls -1t "$dir"/*.log 2>/dev/null | head -n 1)
            if [ -z "$log_file" ] || [ ! -f "$log_file" ]; then
                echo "[$item]: N/A" >> $LOG_FILE_NAME
                continue
            fi

            if [[ -n "$DEBUG" ]]; then
                echo "DEBUG - Get log file $log_file"
            fi
            if tail -n 1 "$log_file" | grep -q 'PASS'; then
                printf "[%-10s]: %s\n" "$item" "PASS" >> $LOG_FILE_NAME
            else
                printf "[%-10s]: %s\n" "*$item" "FAIL" >> $LOG_FILE_NAME
            fi
        fi
    done
    echo "[OK] Result generate at $LOG_FILE_NAME"
}

main