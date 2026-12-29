# Install ALSA tools and factory mixer state on uCOM-IMX95
# whenever alsa-lib is included in the rootfs.

# Target package dependencies differ by board; avoid sharing package metadata.
PACKAGE_ARCH:class-target:ucom-imx95 = "${MACHINE_ARCH}"

RDEPENDS:${PN}:append:class-target:ucom-imx95 = " \
    alsa-utils-alsactl \
    alsa-states \
"
