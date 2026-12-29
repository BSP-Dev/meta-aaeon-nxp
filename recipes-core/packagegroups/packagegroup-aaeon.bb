SUMMARY = "AAEON BSP Packages"
DESCRIPTION = "AAEON BSP utilities and custom components"
LICENSE = "MIT"

PACKAGE_ARCH = "${MACHINE_ARCH}"

inherit packagegroup

RDEPENDS:${PN} = " \
    packagegroup-aaeon-tools \
    packagegroup-aaeon-custom \
"