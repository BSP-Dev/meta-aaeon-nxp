#!/usr/bin/env python3
import sys
import serial
import secrets
import termios

RETURN_CODES = {
    "PASS": 0,
    "USAGE_ERROR": 1,
    "OPEN_DEV1_FAIL": 2,
    "OPEN_DEV2_FAIL": 3,
    "DATA_MISMATCH": 4,
    "UNSUPPORTED_MODE": 5,
    "WRITE_FAIL": 6,
    "FLOW_CONFIG_FAIL": 7,
}

# Wire count excludes signal ground. RS485 requires board-side direction control.
VALID_WIRES = {"232": (2, 4), "422": (4,), "485": (2, 4), "uart": (2, 4)}
DEFAULT_WIRES = {"232": 2, "422": 4, "485": 2, "uart": 2}


def open_settings(mode, wires):
    return dict(baudrate=115200, bytesize=serial.EIGHTBITS,
                parity=serial.PARITY_NONE, stopbits=serial.STOPBITS_ONE,
                rtscts=mode in ("232", "uart") and wires == 4,
                xonxoff=False, dsrdtr=False)


def open_uart(device, settings, error_code):
    try:
        uart = serial.Serial(
            port=device,
            timeout=1,
            write_timeout=2,
            exclusive=True,
            **settings,
        )

        # Check kernel termios, not modem status (some LPUART drivers fake CTS).
        try:
            actual = bool(termios.tcgetattr(uart.fileno())[2] & termios.CRTSCTS)
            if actual != settings["rtscts"]:
                raise ValueError(f"CRTSCTS readback={actual}, expected={settings['rtscts']}")
        except (OSError, ValueError, AttributeError, termios.error) as error:
            uart.close()
            print(f"[ERROR] {device}: flow control configuration: {error}")
            return None, RETURN_CODES["FLOW_CONFIG_FAIL"]
        print(f"[INFO] Opened {device}; CRTSCTS={actual}")
        return uart, RETURN_CODES["PASS"]

    except (serial.SerialException, OSError, ValueError) as error:
        print(f"[ERROR] Failed to open {device}: {error}")
        return None, error_code

def clear_uart_buffers(*ports):
    seen = set()
    for port in ports:
        if port is None or id(port) in seen:
            continue

        seen.add(id(port))
        port.reset_input_buffer()
        port.reset_output_buffer()

def transfer_test(tx_port, rx_port, tx_name, rx_name, test_message):
    print(f"[INFO] Testing {tx_name} -> {rx_name}")
    print(f"[INFO] TX data: {test_message!r}")

    # Remove data remaining from previous tests.
    try:
        clear_uart_buffers(tx_port, rx_port)
        written = tx_port.write(test_message)
        # Do not call flush()/tcdrain(): CTS may hold TX indefinitely.
        # Actual delivery is verified by bounded RX read below.

    except (serial.SerialException, OSError) as error:
        print(f"[ERROR] Failed to write to {tx_name}: {error}")
        return RETURN_CODES["WRITE_FAIL"]

    if written != len(test_message):
        print(
            f"[ERROR] Incomplete write on {tx_name}: "
            f"expected={len(test_message)}, written={written}"
        )
        return RETURN_CODES["WRITE_FAIL"]

    try:
        received = rx_port.read(len(test_message))
        
    except (serial.SerialException, OSError) as error:
        print(f"[ERROR] Failed to read from {rx_name}: {error}")
        return RETURN_CODES["DATA_MISMATCH"]

    print(f"[INFO] RX data: {received!r}")
    print(
        f"[INFO] RX length: "
        f"expected={len(test_message)}, received={len(received)}"
    )

    if received != test_message:
        if tx_port.rtscts:
            print("[INFO] Check RTS/CTS wiring, pinmux and transceiver enable; TX may be blocked.")
        print(
            f"[FAIL] UART data mismatch: "
            f"{tx_name} -> {rx_name}"
        )
        return RETURN_CODES["DATA_MISMATCH"]

    print(f"[PASS] {tx_name} -> {rx_name}")
    return RETURN_CODES["PASS"]



def test_uart(dev1, dev2, mode, wires=None):
    print("[INFO] Start testing ...")

    mode = mode.lower()

    if mode not in VALID_WIRES:
        print(f"[ERROR] Unsupported mode: {mode}")
        return RETURN_CODES["UNSUPPORTED_MODE"]

    if wires is None:
        wires = DEFAULT_WIRES[mode]
    if wires not in VALID_WIRES[mode]:
        print(f"[ERROR] Unsupported combination: {mode}, {wires}-wire")
        return RETURN_CODES["UNSUPPORTED_MODE"]
    if mode == "485" and wires == 2 and dev1 == dev2:
        print("[ERROR] RS485 2-wire requires two endpoints; local echo is not a link test.")
        return RETURN_CODES["UNSUPPORTED_MODE"]
    settings = open_settings(mode, wires)

    print(f"[INFO] DEV1: {dev1}")
    print(f"[INFO] DEV2: {dev2}")
    print(f"[INFO] Interface: {'UART (logic level)' if mode == 'uart' else 'RS' + mode}, {wires}-wire")
    if mode == "485":
        print("[INFO] RS485 direction control must be configured by the board/driver.")
    print(f"[INFO] Baud rate: {settings['baudrate']}")
    print("[INFO] Format: 8N1")
    print(f"[INFO] RTS/CTS: {settings['rtscts']}")

    ser1 = None
    ser2 = None

    try:
        ser1, result = open_uart(
            dev1,
            settings,
            RETURN_CODES["OPEN_DEV1_FAIL"],
        )

        if result != RETURN_CODES["PASS"]:
            return result

        if dev2 != dev1:
            ser2, result = open_uart(
                dev2,
                settings,
                RETURN_CODES["OPEN_DEV2_FAIL"],
            )

            if result != RETURN_CODES["PASS"]:
                return result

        test_message_1 = b"UART_TEST_DEV1_TO_DEV2_" + secrets.token_hex(8).encode() + b"\r\n"
        if ser2 is None:
            # Local loopback: TX and RX use the same UART device.
            result = transfer_test(
                ser1,
                ser1,
                dev1,
                dev1,
                test_message_1,
            )

            if result != RETURN_CODES["PASS"]:
                return result

        else:
            # DEV1 TX -> DEV2 RX
            result = transfer_test(
                ser1,
                ser2,
                dev1,
                dev2,
                test_message_1,
            )

            if result != RETURN_CODES["PASS"]:
                return result

            # DEV2 TX -> DEV1 RX
            test_message_2 = b"UART_TEST_DEV2_TO_DEV1_" + secrets.token_hex(8).encode() + b"\r\n"
            result = transfer_test(
                ser2,
                ser1,
                dev2,
                dev1,
                test_message_2,
            )

            if result != RETURN_CODES["PASS"]:
                return result

        if settings["rtscts"]:
            print("[INFO] Data transfer with CRTSCTS enabled passed; CTS stop/resume not verified.")
        print("[PASS] UART communication test successful")
        return RETURN_CODES["PASS"]
    
    finally:
        # Discard any pending TX (especially after a CTS-blocked transfer).
        for port in (ser1, ser2):
            if port is not None and port.is_open:
                try:
                    port.reset_output_buffer()
                except (serial.SerialException, OSError):
                    pass
        if ser2 is not None and ser2.is_open:
            ser2.close()
            print(f"[INFO] Closed {dev2}")

        if ser1 is not None and ser1.is_open:
            ser1.close()
            print(f"[INFO] Closed {dev1}")

def main():
    if len(sys.argv) not in (4, 5):
        print(
            f"Usage: {sys.argv[0]} "
            "<device1> <device2> <232|422|485|uart> [2|4]"
        )
        return RETURN_CODES["USAGE_ERROR"]
    
    dev1=sys.argv[1]
    dev2=sys.argv[2]
    mode=sys.argv[3]

    wires = None
    if len(sys.argv) == 5:
        if sys.argv[4] not in ("2", "4"):
            print("[ERROR] Wire count must be 2 or 4")
            return RETURN_CODES["USAGE_ERROR"]
        wires = int(sys.argv[4])
    return test_uart(dev1, dev2, mode, wires)

if __name__ == "__main__":
    sys.exit(main())
