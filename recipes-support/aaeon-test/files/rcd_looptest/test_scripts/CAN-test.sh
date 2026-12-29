#!/bin/bash

BITRATE=1000000
CAN_DEVICES=(can0 can1)
OUTPUT_DIR=output/can

configure_can()
{
    local dev
    local -a link=(ip link set dev)
    if (( EUID != 0 )); then
        link=(sudo "${link[@]}")
    fi

    for dev in "${CAN_DEVICES[@]}"; do
        if ! "${link[@]}" "$dev" down ||
           ! "${link[@]}" "$dev" type can bitrate "$BITRATE" loopback off ||
           ! "${link[@]}" "$dev" up; then
            printf '[ERROR] Could not configure %s at %s bit/s.\n' "$dev" "$BITRATE"
            return 3
        fi
        printf '[INFO] %s up at %s bit/s.\n' "$dev" "$BITRATE"
    done
}

test_frames()
{
    python3 -u - "${CAN_DEVICES[@]}" <<'PY'
import secrets
import socket
import struct
import sys
import time

CAN_ID = 0x123
# All 11 ID bits plus the extended-frame and remote-request flags.
FILTER_MASK = 0x7FF | 0x80000000 | 0x40000000
CAN_FRAME = struct.Struct("=IB3x8s")
FRAME_COUNT = 16
FRAME_TIMEOUT = 1.0


def receive_frame(receiver, expected):
    deadline = time.monotonic() + FRAME_TIMEOUT
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return False
        receiver.settimeout(remaining)
        try:
            frame = receiver.recv(CAN_FRAME.size)
        except socket.timeout:
            return False
        if len(frame) == CAN_FRAME.size:
            can_id, size, payload = CAN_FRAME.unpack(frame)
            if can_id == CAN_ID and size == len(expected) and payload == expected:
                return True


def test_direction(sender, receiver, tx_device, rx_device, token, direction):
    print(f"[INFO] Testing {tx_device} -> {rx_device} ({FRAME_COUNT} frames)")
    sender.settimeout(FRAME_TIMEOUT)
    for sequence in range(1, FRAME_COUNT + 1):
        payload = token + bytes((direction, sequence))
        frame = CAN_FRAME.pack(CAN_ID, len(payload), payload)
        try:
            if sender.send(frame) != len(frame):
                print(f"[ERROR] {tx_device}: short send on frame {sequence}")
                return 2
        except OSError as error:
            print(f"[ERROR] {tx_device}: send failed on frame {sequence}: {error}")
            return 2
        try:
            received = receive_frame(receiver, payload)
        except OSError as error:
            print(f"[ERROR] {rx_device}: receive failed on frame {sequence}: {error}")
            return 2
        if not received:
            print(f"[ERROR] {tx_device} -> {rx_device}: timed out waiting for matching frame "
                  f"{sequence}/{FRAME_COUNT} (ID {CAN_ID:03X}, data {payload.hex().upper()})")
            return 1
    print(f"[PASS] {tx_device} -> {rx_device}: {FRAME_COUNT}/{FRAME_COUNT} frames verified")
    return 0


def main():
    first_device, second_device = sys.argv[1:]
    token = secrets.token_bytes(6)
    try:
        with socket.socket(socket.AF_CAN, socket.SOCK_RAW, socket.CAN_RAW) as first, \
             socket.socket(socket.AF_CAN, socket.SOCK_RAW, socket.CAN_RAW) as second:
            for port, device in ((first, first_device), (second, second_device)):
                port.setsockopt(socket.SOL_CAN_RAW, socket.CAN_RAW_FILTER,
                                struct.pack("=II", CAN_ID, FILTER_MASK))
                port.bind((device,))

            # Both sockets are listening before any frame is sent.
            result = test_direction(first, second, first_device, second_device, token, 0)
            if result:
                return result
            return test_direction(second, first, second_device, first_device, token, 1)
    except (AttributeError, OSError) as error:
        print(f"[ERROR] SocketCAN setup failed: {error}")
        return 2


sys.exit(main())
PY
}

main()
{
    local dev result=0
    if [[ -n ${2:-} && $2 != *.json ]]; then
        printf '[ERROR] Config file must be a .json file.\n'
        return 1
    fi
    if ! command -v ip >/dev/null || ! command -v python3 >/dev/null; then
        printf '[ERROR] ip and python3 are required for the CAN test.\nCAN [FAIL]\n'
        return 2
    fi

    configure_can && test_frames || result=$?
    if (( result == 0 )); then
        printf 'CAN [PASS]\n'
    else
        for dev in "${CAN_DEVICES[@]}"; do
            ip -details -statistics link show dev "$dev"
        done
        printf 'CAN [FAIL]\n'
    fi
    return "$result"
}

loop=${1:-1}
[[ "$loop" =~ ^[0-9]+$ ]] || loop=1
mkdir -p -- "$OUTPUT_DIR" || exit 2
main "$@" 2>&1 | tee -a "$OUTPUT_DIR/loop_${loop}_can.log"
status=("${PIPESTATUS[@]}")
(( status[1] == 0 )) || exit 2
exit "${status[0]}"
