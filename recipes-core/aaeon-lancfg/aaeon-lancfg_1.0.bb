SUMMARY = "AAEON Ethernet MAC and PHY LED initialization"
DESCRIPTION = "Initialize Ethernet MAC addresses from EEPROM and configure PHY LEDs at boot"
LICENSE = "CLOSED"

SRC_URI = " \
    file://mdio-tool \
    file://lancfg.sh \
    file://lancfg.service \
"

S = "${UNPACKDIR}"

# Board-specific payload; do not build for other machines.
COMPATIBLE_MACHINE = "^ucom-imx95$"
PACKAGE_ARCH = "${MACHINE_ARCH}"

inherit systemd

SYSTEMD_SERVICE:${PN} = "lancfg.service"
SYSTEMD_AUTO_ENABLE:${PN} = "enable"

RDEPENDS:${PN} = " \
    bash \
    net-tools \
    iproute2 \
    coreutils \
    aaeon-scripts \
"

do_install() {
    install -d ${D}${sbindir}
    install -m 0755 ${S}/lancfg.sh \
        ${D}${sbindir}/lancfg.sh

    install -d ${D}${sbindir}
    install -m 0755 ${S}/mdio-tool \
        ${D}${sbindir}/mdio-tool

    install -d ${D}${systemd_system_unitdir}
    install -m 0644 ${S}/lancfg.service \
        ${D}${systemd_system_unitdir}/lancfg.service
}

FILES:${PN} += " \
    ${sbindir}/lancfg.sh \
    ${sbindir}/mdio-tool \
    ${systemd_system_unitdir}/lancfg.service \
"
