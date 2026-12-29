# Included by ucom-imx95-lpddr5.conf.
# Retain the original DTB as the first/default entry.
KERNEL_DEVICETREE = " \
    freescale/imx95-15x15-evk-ucom-imx95.dtb \
    freescale/imx95-15x15-evk-ucom-imx95-hdmi.dtb \
    freescale/imx95-15x15-evk-ucom-imx95-lvds.dtb \
"

# NXP/meta-freescale normally derives IMAGE_BOOT_FILES from KERNEL_DEVICETREE.
# Verify the effective image recipe value before adding explicit entries.
# If custom WIC configuration does not include these DTBs, add the
# missing deployed filenames to IMAGE_BOOT_FILES (not duplicates).
