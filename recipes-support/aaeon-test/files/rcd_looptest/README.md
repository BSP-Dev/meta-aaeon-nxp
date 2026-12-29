# RCD Factory Test (V1.0)

RCD Factory Test is a Linux-based hardware validation toolkit for embedded boards. It combines a GTK 3 GUI for Wayland or X11 desktops with automated power-cycle, I/O loop and CPU/RAM stress tests, persistent test history and board-specific configuration profiles.

The original CLI test scripts, factory DB/eMMC flashing workflow and PE result generator remain supported.

## 1. GUI Overview

### OnOff Test

Automated reboot or power-off cycles with persistent boot counts, PASS/FAIL results, progress and per-cycle logs. Configure the test items, cycle count, boot settle time, shutdown delay and stop-on-fail behavior in Configuration.

![OnOff Test](docs/screenshots/OnOffTest.png)

> Power-off testing requires external hardware to restore power. A cycle is counted when the Linux service starts; failed U-Boot/kernel boots are not counted.

### I/O & Loop Test

Run a single hardware test or repeat selected tests (0 = unlimited). Default selections follow `Order` in `defconfig.json`. The dashboard displays live status, cumulative PASS/FAIL counts and detailed logs.

Supported tests include CPU, RAM, eMMC, SD, USB, LAN, RTC, HDMI, UART, MiniCard, CAN, PCIe, TPM, GPIO and LED, depending on the board profile.

![I/O & Loop Test](docs/screenshots/LoopTest.png)

### Stress Test

Continuous CPU and/or RAM stress using `stress-ng`, with configurable duration and memory allocation. Monitor CPU load, CPU frequency, RAM usage, thermal zones, elapsed time and peak temperature in Bars or Numbers view.

![Stress Test](docs/screenshots/StressTest.png)

Stress tests use per-zone thermal trip limits and low-memory/OOM protection. RAM percentage is based on available memory at startup, not total installed RAM. Use adequate cooling; high memory allocations may cause degraded responsiveness or OOM. Stress testing does not resume automatically after reboot and is not full DRAM integrity qualification.

### Configuration

Edit board-specific settings, load profiles, validate and save configurations. Changes are stored in `test_scripts/defconfig.json` and persist across reboot on a writable root filesystem. Loading a profile immediately activates it, backs up the previous configuration and leaves the source profile unchanged.

![Configuration](docs/screenshots/Configuration.png)

Stop all tests and disarm OnOff before changing profiles. `Order` is preserved and must be edited directly in JSON if changes are required. Review device paths, DB/Flash options and physical wiring before testing.

### History

View previous Power Cycle, I/O Loop, CLI Loop and Stress Test records, including results, logs and saved configuration snapshots. Stress runs also provide CSV telemetry for external analysis.

![History](docs/screenshots/History.png)

## 2. Supported Boards

| Model | Board / RAM | Profile |
|---|---|---|
| uCOM-IMX95 | 16GB | [`defconfig_uCOM-IMX95.json`](test_scripts/defconfig_uCOM-IMX95.json) |
| PICO/SRG-IMX8PL | 2G/4G | [`defconfig_IMX8PL.json`](test_scripts/defconfig_IMX8PL.json), [`defconfig_RS485_IMX8PL.json`](test_scripts/defconfig_RS485_IMX8PL.json) |
| ECB960P SEMI | uCOM-IMX8P | [`defconfig_ECB960P_uCOM-IMX8P.json`](test_scripts/defconfig_ECB960P_uCOM-IMX8P.json) |
| SRG-IMX8P A0.1 | i.MX8MP | [`defconfig_SRG-IMX8P.json`](test_scripts/defconfig_SRG-IMX8P.json) |
| Custom board | — | [`defconfig_sample.json`](test_scripts/defconfig_sample.json) (template only) |

The included active `defconfig.json` is based on uCOM-IMX95 with automatic DB/Flash disabled. Select the correct profile and verify all hardware settings. Replace storage placeholders in the sample template before use. IMX8PL profiles require verified GPIO pairs before enabling GPIO testing.

The SRG-IMX8P A0.1 profile uses `/dev/mmcblk1` for SD, `/dev/mmcblk2` for eMMC, `/dev/rtc0` for RTC, and `/dev/ttymxc0` and `/dev/ttymxc2` for RS232/RS422. Its LED controller is `m0cli`. UART and LED are defined in `Test_items` and can be selected manually or added to `Order` and `OnOff.Items` as needed. The supplied `Order` includes USB and PCIe, so connect the corresponding test fixtures before running those items.

## 3. Installation & Quick Start

### Requirements

- Linux with systemd, Bash, Python 3.9+, GTK 3/PyGObject (Wayland or X11) and pyserial.
- Root access for the test controller and an active desktop session for the GUI. Use `sudo` when launching from a regular desktop user.
- Writable persistent root filesystem and `/var/lib/rcd-powercycle/`.
- Required hardware tools, drivers, loopback fixtures, dedicated USB test media and adequate cooling. Stress Test requires `stress-ng` and readable thermal telemetry with valid trip point 0 or 1.
- MCU-based LED testing requires the board-specific `m0cli` tool. GPIO and UART mode switching require libgpiod CLI tools, and CAN testing requires Linux SocketCAN support.

### Install and configure

Run the following commands as root. Keep the project directory at `/rcd_looptest`.

```sh
unzip /path/to/rcd_looptest.zip -d /
cd /rcd_looptest/test_scripts
# Example: choose the profile matching your board.
cp defconfig_uCOM-IMX95.json defconfig.json
vi defconfig.json
python3 rcd_control.py validate
cd /rcd_looptest
```

For GUI-only use, set `DB.Option` and `Flash.Option` to `"n"`.

**Yocto (NXP BSP):** install runtime packages through the BSP first (see Dependencies below).

```sh
bash setup.sh --no-packages --autolaunch --weston-ini /etc/xdg/weston/weston.ini
```

**Debian/Ubuntu (Wayland or X11 desktop):**

```sh
bash setup.sh
```

Setup installs three test-controller systemd units, enables `rcd-powercycle.service` and does not start any test or restart Weston. On Weston systems, use `--autolaunch --weston-ini` with the actual Weston configuration path for automatic GUI startup. Omit `--autolaunch` for manual GUI launching or desktop service startup.

For an active graphical desktop managed through systemd-logind, the optional GUI service can be installed and enabled separately. Its launcher waits for the active Wayland or X11 user session on `seat0`.

```sh
cd /rcd_looptest
install -m 644 systemd/rcd-powercycle-gui.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now rcd-powercycle-gui.service
```

Use either Weston autolaunch or the desktop GUI service. The supplied GUI service uses `/rcd_looptest/test_scripts` as its working directory.

### Launch GUI

From an active desktop terminal, SSH or serial console, launch the GUI with root privileges:

```sh
# As root; prefix with sudo when launching as a regular desktop user.
/rcd_looptest/test_scripts/powercycle-gui.sh
```

The launcher can discover the active local desktop through `loginctl` and the user's systemd environment. For X11, it uses the session's `DISPLAY` and Xauthority. For Wayland, it uses the runtime directory and Wayland socket. On a root Weston session without a logind-managed desktop, supply the matching socket explicitly:

```sh
find /run -type s -name 'wayland-*' 2>/dev/null
# Example: adjust to the actual socket path.
export XDG_RUNTIME_DIR=/run/user/0
export WAYLAND_DISPLAY=wayland-0
/rcd_looptest/test_scripts/powercycle-gui.sh
```

To apply Weston autolaunch settings, restart Weston only when all tests are stopped (`systemctl restart weston` if this is the active service). Closing the GUI does not stop background tests.

To check the optional desktop GUI service:

```sh
systemctl status rcd-powercycle-gui.service
journalctl -u rcd-powercycle-gui.service -b
```

### Upgrade

Stop all tests (including legacy CLI/factory tests), disarm OnOff, close the GUI and back up `/rcd_looptest` and `/var/lib/rcd-powercycle/`. Preserve your active configuration and custom scripts. For an archive upgrade:

```sh
unzip -o /path/to/rcd_looptest.zip -d / -x 'rcd_looptest/test_scripts/defconfig.json'
```

Review updated profiles, set configuration `Version` to `v1.0`, save Stress/OnOff settings and rerun setup. Keep existing service names and persistent state paths for history compatibility.

If the optional desktop GUI service is installed, reinstall its unit file from `systemd/` after the upgrade and reload systemd before restarting the GUI service.

## 4. CLI Usage

Run as root from `/rcd_looptest/test_scripts`.

```sh
# Single function test / legacy loop test (0 = unlimited)
./CPU-test.sh 1
./looptest.sh 10 defconfig.json

# Controller-based I/O test
python3 rcd_control.py start --items LAN,USB,UART --loops 10
python3 rcd_control.py status
python3 rcd_control.py stop

# Power-cycle test
./powercycle-test.sh start --mode reboot --cycles 3 --items LAN,USB,UART,PCIE --delay 30 --stop-on-fail
./powercycle-test.sh status
./powercycle-test.sh stop
./powercycle-test.sh reset

# Stress test (uses saved configuration)
python3 rcd_stress.py start
python3 rcd_stress.py status
python3 rcd_stress.py stop

# Validate a profile without activating it / generate PE report
python3 rcd_control.py validate --config defconfig_uCOM-IMX95.json
./gen_result.sh defconfig.json
```

The legacy CLI power-cycle command uses its own arguments/defaults, not the saved GUI OnOff settings. Reset archives previous OnOff records. PE reports use current output and board EEPROM metadata, not cumulative historical results.

### UART, CAN, LED and RTC testing

For the SRG-IMX8P A0.1 profile, the following commands perform one test of each interface. The first argument identifies the loop in the output log.

```sh
./UART-test.sh 1 defconfig_SRG-IMX8P.json
./CAN-test.sh 1 defconfig_SRG-IMX8P.json
./LED-test.sh 1 defconfig_SRG-IMX8P.json
./RTC-test.sh 1 defconfig_SRG-IMX8P.json

# Run 20 iterations of RTC and LED through the controller.
# Activate and validate the appropriate board profile first.
python3 rcd_control.py start --items RTC,LED --loops 20
```

**UART:** The test supports existing F81439-controlled serial transceivers and board-specific mode GPIOs. For non-F81439 switchable devices, set `interface` to `"switchable"` and `support_f81439` to `"n"`, then define `mode_gpio` in each UART test entry. GPIO assignments are held while the UART transfer runs and released afterward. The SRG-IMX8P profile defines RS232 2-wire and RS422 4-wire transfers. Use `UART_test.sh` as a compatibility alias for `UART-test.sh`.

**CAN:** Connect `can0` and `can1` using the board's external CAN test fixture with suitable termination. The script configures both interfaces at 1 Mbit/s with internal loopback disabled. Python SocketCAN sends 16 standard-ID frames in each direction, using a random token, direction and sequence number to verify the complete payload. Each matching frame must arrive within one second. Interface setup, send, receive or comparison failures produce FAIL and interface statistics in the log.

**LED:** Select the controller using the `Test_items.LED` field. The existing GPIO list format remains supported, and MCU-controlled boards use the following object:

```json
{ "controller": "m0cli" }
```

The script turns the configured LEDs on and off three times, waiting 0.5 seconds after each state change. With MCU firmware 5.2, it controls six LEDs. Other valid firmware versions use seven LEDs. Firmware queries and explicit LED state writes retry up to twice after MCU input/output errors or command timeouts, with delays of one and two seconds. Persistent errors produce FAIL. On failure or interruption, MCU mode attempts to turn all LEDs off. PASS confirms successful control commands. Observe the LEDs to verify their actual light output.

**RTC (script v1.4):** `Test_items.RTC` selects the RTC device index (for example, `0` selects `/dev/rtc0`). The script reads the clock, directly writes a timestamp offset by 10 seconds from system time, verifies the write, waits two seconds, checks that the RTC advances and restores the current system time to the RTC. Linux system time and NTP configuration remain intact. Temporary read errors (`EAGAIN`) trigger up to two retries, 0.2 seconds apart. If a write or ticking verification suggests kernel synchronization has reverted the RTC to system time, the script restores the clock and retries the full test up to twice. Persistent failures retain their error codes and are reported in the RTC log.

| Test | Per-loop log |
|---|---|
| UART | `output/uart/loop_<n>_uart.log` |
| CAN | `output/can/loop_<n>_can.log` |
| LED | `output/led/loop_<n>_led.log` |
| RTC | `output/rtc/loop_<n>_rtc.log` |

### Legacy factory workflow

The original `auto_DB_flash_emmc.sh` is retained for controlled factory use only; it is not launched by the GUI. DB testing runs CPU/RAM tests for `DB.Time`; eMMC flashing uses the configured image in `eMMC_image/`.

**WARNING:** Factory flashing is destructive. Use separate boot media, verify the target whole disk and image, and stop all other tests. The original DB confirmation automatically continues after 20 seconds unless cancelled. Review DB/Flash options before enabling console auto-login.

## 5. Dependencies & Yocto Integration

`package_requirements.txt` is the Debian/Ubuntu package list. For Yocto, add the required packages to your BSP packagegroup. Example package candidates (actual package names/splits vary by BSP):

```bitbake
RDEPENDS:${PN}:append = " \
    bash python3 python3-pygobject python3-pyserial \
    gtk+3 gobject-introspection \
    coreutils findutils grep sed gawk ncurses \
    jq bc sysbench stress-ng fio procps \
    util-linux util-linux-flock util-linux-findmnt util-linux-lsblk \
    util-linux-hwclock util-linux-mount util-linux-umount \
    iproute2 iputils ethtool dhcpcd \
    can-utils pciutils tpm2-tools libgpiod-tools alsa-utils \
    unzip \
"
```

Enable systemd, GObject introspection data and the GTK3 display backend matching the BSP's Wayland or X11 desktop. Verify package splits using `oe-pkgdata-util`. The SRG-IMX8P MCU LED controller additionally requires the board vendor's `m0cli` utility. Legacy factory/PE workflows also require their flash, compression and board-specific EEPROM tools.

```sh
# On the target board
cd /rcd_looptest
bash setup.sh --check
bash verify-rcd.sh --legacy  # Optional full factory/PE check
systemctl cat rcd-powercycle.service rcd-manual.service rcd-stress.service
```

Dependency/schema checks do not validate physical hardware. Storage tests perform temporary filesystem writes, not raw-disk formatting. USB requires dedicated test media; LAN may reconfigure network interfaces; RTC temporarily changes the hardware clock. Verify wiring and devices before running tests. Direct standalone scripts and legacy factory workflows can bypass controller interlocks.

## 6. Logs & Project Structure

| Location | Content |
|---|---|
| `/var/lib/rcd-powercycle/` | Persistent power-cycle state, logs, configuration and archives |
| `/var/lib/rcd-powercycle/manual-runs/` | I/O test records and logs |
| `/var/lib/rcd-powercycle/stress-runs/` | Stress results, logs and telemetry JSON/CSV |
| `test_scripts/output/` | Current CLI results and logs |
| `test_scripts/output_history/` | Previous CLI runs |

Archive logs periodically while all tests are stopped.

Runtime test outputs, archived CLI results, Python bytecode, configuration backups and the root-level `serial.log` captured by picocom are excluded from Git by `.gitignore`.

```text
rcd_looptest/
├── README.md
├── VERSION
├── setup.sh
├── verify-rcd.sh
├── install-powercycle.sh
├── package_requirements.txt
├── auto_DB_flash_emmc.sh
├── docs/
│   └── screenshots/
│       ├── Configuration.png
│       ├── History.png
│       ├── LoopTest.png
│       ├── OnOffTest.png
│       └── StressTest.png
├── systemd/
├── tests/
└── test_scripts/
    ├── defconfig.json
    ├── defconfig_*.json
    ├── looptest.sh
    ├── gen_result.sh
    ├── powercycle-test.sh
    ├── powercycle-gui.sh
    └── Hardware test scripts and Python GUI/controllers
```

## 7. Validation & Release Notes

See [`tests/validation-summary.txt`](tests/validation-summary.txt) for the original V1.0 mock selftest results. Run the updated LED and RTC regression tests from the project root:

```sh
python3 tests/led_selftest.py
python3 tests/rtc_selftest.py
```

The updated suites passed all 7 LED and 12 RTC cases, including transient communication errors, persistent failures, RTC synchronization conflicts and cleanup. On four SRG-IMX8P A0.1 targets, 20 consecutive LED and RTC tests per target completed with 80/80 PASS for each test item. A naturally occurring RTC synchronization conflict was observed and recovered successfully. Hardware acceptance, stress performance, desktop rendering and long-duration I²C and power-cycle stability must be verified on each target board.

**V1.0 SRG-IMX8P maintenance update — 2026/12/21**

- Added the SRG-IMX8P A0.1 profile, board-level UART mode GPIO assignments and MCU LED controller support.
- Updated CAN testing to use bidirectional SocketCAN payload verification.
- Updated RTC testing to v1.4 with bounded retries for temporary read errors and synchronization conflicts.
- Added bounded MCU communication retries and LED cleanup on failure.
- Extended the GTK3 launcher to Wayland and X11 desktop discovery, with an optional GUI systemd service.
- Added regression coverage for LED and RTC recovery and excluded serial console logs from Git.

**V1.0 — 2026/12/10**

- Unified GTK 3 / Wayland GUI with OnOff, I/O Loop, Stress, Configuration and History pages.
- Persistent power-cycle and I/O test records, stress telemetry and board profile loading.
- Updated storage/RTC validation, board configurations and systemd integration.
- Preserved legacy CLI, factory DB/eMMC flashing and PE report workflows.
