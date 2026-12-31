# ============================================================
# AAEON Image Core Customization
# ============================================================

SUMMARY:ucom-imx95 = "AAEON Custom Image Core"

# Install BSP development and debugging tools
IMAGE_INSTALL:append:ucom-imx95 = " packagegroup-aaeon"
