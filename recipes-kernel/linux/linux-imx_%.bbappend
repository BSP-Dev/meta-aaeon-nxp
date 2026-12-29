# ============================================================
# AAEON i.MX95 - LT9611UXD MIPI-DSI to HDMI DRM Bridge
# NXP AN15184
# ============================================================

FILESEXTRAPATHS:prepend:ucom-imx95 := "${THISDIR}/files:"

AAEON_DTS_BASE:ucom-imx95 = "imx95-15x15-evk-ucom-imx95"
AAEON_DTS:ucom-imx95 = "${AAEON_DTS_BASE}.dts"
AAEON_DTS_PROFILES:ucom-imx95 = "${AAEON_DTS_BASE} ${AAEON_DTS_BASE}-hdmi ${AAEON_DTS_BASE}-lvds"

SRC_URI:append:ucom-imx95 = " \
    file://0001-drm-bridge-add-support-for-lontium-LT9611UXD-bridge.patch \
    file://0002-imx95-ldb-clone-interleaver-with-bus-format-fix.patch \
    file://0002-lt9611uxd-edid-hpd-combined-stable-on-weston-stop.patch \
    file://0003-imx95-dsi-vga-25175khz-actual-source.patch \
    file://imx95-lt9611uxd.cfg \
"

# Kernel Configuration
SRC_URI:append:ucom-imx95 = " \
    file://ucom-imx95-develop.cfg \
    file://${AAEON_DTS} \
    file://${AAEON_DTS_BASE}-hdmi.dts \
    file://${AAEON_DTS_BASE}-lvds.dts \
"

# Include all custom DTBs in kernel build/deployment
KERNEL_DEVICETREE:append:ucom-imx95 = " \
    freescale/${AAEON_DTS_BASE}.dtb \
    freescale/${AAEON_DTS_BASE}-hdmi.dtb \
    freescale/${AAEON_DTS_BASE}-lvds.dtb \
"

# ============================================================
# Install DTS into Kernel Source
# ============================================================

do_configure:prepend:ucom-imx95() {
    DTS_DIR="${S}/arch/arm64/boot/dts/freescale"
    DTS_MAKEFILE="${DTS_DIR}/Makefile"

    # Copy all DTS profiles to Kernel Source and register DTB targets.
    for profile in ${AAEON_DTS_PROFILES}; do
        install -m 0644 \
            "${UNPACKDIR}/$profile.dts" \
            "$DTS_DIR/$profile.dts"

        # Avoid duplicate entries, including targets in a multiline list.
        if ! grep -Eq "(^|[[:space:]])$profile[.]dtb([[:space:]]|$)" "$DTS_MAKEFILE"; then
            printf '\ndtb-$(CONFIG_ARCH_MXC) += %s.dtb\n' "$profile" \
                >> "$DTS_MAKEFILE"
        fi
    done
}
