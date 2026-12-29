FILESEXTRAPATHS:prepend:ucom-imx95 := "${THISDIR}/files:"

SRC_URI:append:ucom-imx95 = " \
    file://0001-imx95-change-default-fdtfile.patch \
    file://0002-lpddr5-16gb-ddr.patch \
    file://0003-ucom-imx95-reset-dual-phy-gpio5.patch \
"
