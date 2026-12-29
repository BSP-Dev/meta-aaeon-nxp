SUMMARY = "Lontium LT9611UXD firmware"
DESCRIPTION = "Firmware for LT9611UXD MIPI DSI to HDMI bridge"

LICENSE = "CLOSED"

COMPATIBLE_MACHINE = "^ucom-imx95$"
PACKAGE_ARCH = "${MACHINE_ARCH}"

SRC_URI = "file://LT9611UXD.bin"

S = "${UNPACKDIR}"

do_configure[noexec] = "1"
do_compile[noexec] = "1"

do_install() {
    install -d ${D}${nonarch_base_libdir}/firmware

    install -m 0644 \
        ${UNPACKDIR}/LT9611UXD.bin \
        ${D}${nonarch_base_libdir}/firmware/LT9611UXD.bin
}

FILES:${PN} += "${nonarch_base_libdir}/firmware/LT9611UXD.bin"
