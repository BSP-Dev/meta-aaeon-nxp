SUMMARY = "AAEON Custom Utility Scripts"
DESCRIPTION = "Custom scripts for AAEON BSP development and system management"
LICENSE = "CLOSED"

SRC_URI = " \
    file://imx95-sd-to-emmc.sh \
    file://smarcCfg \
"

S = "${UNPACKDIR}"

# Board-specific payload; do not build for other machines.
COMPATIBLE_MACHINE = "^ucom-imx95$"
PACKAGE_ARCH = "${MACHINE_ARCH}"

RDEPENDS:${PN} = " \
    bash \
    coreutils \
    util-linux \
    util-linux-lsblk \
    util-linux-findmnt \
    util-linux-blkid \
    util-linux-mount \
    util-linux-umount \
    util-linux-blockdev \
    parted \
    dosfstools \
    e2fsprogs-mke2fs \
    rsync \
"

do_install() {
    install -d ${D}${sbindir}

    for script in ${S}/*.sh; do
        install -m 0755 "$script" ${D}${sbindir}/
    done

    install -m 0755 ${S}/smarcCfg ${D}${sbindir}/
}

FILES:${PN} += " \
    ${sbindir}/*.sh \
    ${sbindir}/smarcCfg \
"
