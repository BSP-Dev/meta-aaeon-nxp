# ============================================================
# AAEON i.MX95 System Manager Customization
# ============================================================

FILESEXTRAPATHS:prepend:ucom-imx95 := "${THISDIR}/files:"

SRC_URI:append:ucom-imx95 = " \
    file://mx95evk.cfg \
    file://0001-disable-m33-uart2-console.patch \
"

# Keep the original NXP configuration name
SYSTEM_MANAGER_CONFIG:ucom-imx95 = "mx95evk"

# Replace NXP configuration before "make cfg"
do_configure:prepend:ucom-imx95() {
    install -m 0644 \
        "${UNPACKDIR}/mx95evk.cfg" \
        "${S}/configs/mx95evk.cfg"
}
