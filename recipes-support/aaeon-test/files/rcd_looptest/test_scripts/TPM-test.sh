#!/bin/bash

# --------------------------------------
# TPM test
# --------------------------------------

#########
# DEBUG (if define to enabled DEBUG mode)
# DEBUG=1
#########

loop=0
OUTPUT_DIR="output/tpm"

# return case list
TPM_TEST_PASS=0
TPM_TEST_FAIL=1
DEV_NOT_FOUND=2
RAND_FAIL=3
COMMAND_NOT_FOUND=4
SELF_TEST_FAIL=5

TPM_TEST_RESULT=$TPM_TEST_PASS

return_msg_str_list=\
"TPM_TEST_PASS \
TPM_TEST_FAIL \
DEV_NOT_FOUND \
RAND_FAIL \
COMMAND_NOT_FOUND \
SELF_TEST_FAIL
"
return_msg_str_list=($return_msg_str_list)

# USB device: read from defconfig.json
CONFIG_FILE="defconfig.json"

function save_error_num_log()
{
  [ $1 != 0 ] && TPM_TEST_RESULT=$TPM_TEST_PASS
  ts=$(date +"%Y-%m-%d_%H-%M-%S")
  msg="[ERROR] $ts: TPM_FAIL - ${return_msg_str_list[$1]}"
  echo "$msg"
  echo "$msg" >> $OUTPUT_DIR/loop_${loop}_tpm.log
}

function save_text_log()
{
  echo $@
  echo "$@" >> $OUTPUT_DIR/loop_${loop}_tpm.log
}

function TPM_TEST_main()
{
    # Test random variable
    if ! command -v tpm2_getrandom &>/dev/null; then
        save_error_num_log $COMMAND_NOT_FOUND
        return $COMMAND_NOT_FOUND
    fi
    RAND=$(tpm2_getrandom 8 2>/dev/null)
    if [[ ! -n "$RAND" ]]; then
        save_error_num_log $RAND_FAIL
        return $RAND_FAIL
    fi
    # Self test
    if ! command -v tpm2_selftest &>/dev/null; then
        save_error_num_log $COMMAND_NOT_FOUND
        return $COMMAND_NOT_FOUND
    fi
    if ! tpm2_selftest &>/dev/null; then
        save_error_num_log $SELF_TEST_FAIL
        return $SELF_TEST_FAIL
    fi
    return $TPM_TEST_RESULT
}

function load_config()
{
    if [[ -n "$DEBUG" ]]; then
        echo "DEBUG - using config file: $CONFIG_FILE"
    fi
    
    # Check tpm device exist ?
    if [[ ! -e /dev/tpm0 ]]; then
        save_error_num_log $DEV_NOT_FOUND
        return $DEV_NOT_FOUND
    fi

    if [[ ! -e /dev/tpmrm0 ]]; then
        save_error_num_log $DEV_NOT_FOUND
        return $DEV_NOT_FOUND
    fi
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
    echo "TPM test once !"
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
  TPM_TEST_main
  RET_VALUE=$?
  
  if ! [[ -n "$DEBUG" ]]; then
    clear -x
  fi

  if [ "$RET_VALUE" -eq "0" ]; then
    save_text_log "TPM [PASS]"
  else
    save_text_log "TPM [Fail]"
  fi

  return $RET_VALUE
}

main "$@"
ret=$?
exit $ret