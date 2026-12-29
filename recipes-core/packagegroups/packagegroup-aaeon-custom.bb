SUMMARY = "AAEON Custom BSP Components"
LICENSE = "MIT"

PACKAGE_ARCH = "${MACHINE_ARCH}"

inherit packagegroup

# Reserved for future cross-machine components.
RDEPENDS:${PN} = ""

# uCOM-IMX95 hardware-specific components.
RDEPENDS:${PN}:append:ucom-imx95 = " \
    aaeon-lancfg \
    lt9611uxd-firmware \
    aaeon-scripts \
"
