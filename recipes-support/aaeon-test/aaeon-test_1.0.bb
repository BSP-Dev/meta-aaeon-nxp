
SUMMARY = "AAEON RCD Factory Test V1.0"
DESCRIPTION = "Factory hardware validation, OnOff test, \
I/O loop test, CPU and RAM stress test, and Weston GUI"

LICENSE = "CLOSED"

SRC_URI = "file://rcd_looptest"

S = "${UNPACKDIR}/rcd_looptest"

# Board-specific payload; do not build for other machines.
COMPATIBLE_MACHINE = "^ucom-imx95$"
PACKAGE_ARCH = "${MACHINE_ARCH}"

inherit systemd

# Runtime dependencies
RDEPENDS:${PN} = " \
    bash \
    python3 \
    python3-modules \
    python3-pygobject \
    python3-pyserial \
    gtk+3 \
    gobject-introspection \
    coreutils \
    findutils \
    grep \
    sed \
    gawk \
    ncurses \
    jq \
    bc \
    sysbench \
    stress-ng \
    fio \
    procps \
    util-linux \
    util-linux-flock \
    util-linux-findmnt \
    util-linux-lsblk \
    util-linux-hwclock \
    util-linux-mount \
    util-linux-umount \
    iproute2 \
    iputils \
    ethtool \
    dhcpcd \
    can-utils \
    pciutils \
    tpm2-tools \
    libgpiod-tools \
    alsa-utils \
    sudo \
    gzip \
    xz \
    gptfdisk \
    unzip \
"

# Only OnOff Test service is enabled at boot.
SYSTEMD_SERVICE:${PN} = "rcd-powercycle.service"
SYSTEMD_AUTO_ENABLE:${PN} = "enable"

RCD_CONFIG ?= "defconfig.json"

# Shell and Python scripts do not require compilation.
do_configure[noexec] = "1"
do_compile[noexec] = "1"

do_install() {
    # ----------------------------------------
    # Install RCD Factory Test source code
    # ----------------------------------------
    install -d ${D}/rcd_looptest

    cp -R --no-preserve=ownership \
        ${S}/. ${D}/rcd_looptest/

    # Select machine-specific configuration
    if [ "${RCD_CONFIG}" != "defconfig.json" ]; then
        install -m 0644 \
            ${S}/test_scripts/${RCD_CONFIG} \
            ${D}/rcd_looptest/test_scripts/defconfig.json
    fi
    
    # ----------------------------------------
    # Remove unnecessary development files
    # ----------------------------------------
    rm -rf ${D}/rcd_looptest/.git

    find ${D}/rcd_looptest -type d \
        -name "__pycache__" -prune -exec rm -rf {} +

    find ${D}/rcd_looptest -type f \
        -name "*.pyc" -delete

    # ----------------------------------------
    # Normalize file permissions
    # ----------------------------------------
    find ${D}/rcd_looptest -type d \
        -exec chmod 0755 {} +

    find ${D}/rcd_looptest -type f \
        -exec chmod 0644 {} +

    # Shell scripts
    chmod 0755 ${D}/rcd_looptest/*.sh
    chmod 0755 ${D}/rcd_looptest/test_scripts/*.sh

    # Python executable scripts
    for script in \
        powercycle-gui.py \
        powercycle-test.py \
        rcd_control.py \
        rcd_stress.py \
        uart_rw.py
    do
        chmod 0755 \
            ${D}/rcd_looptest/test_scripts/$script
    done

    # ----------------------------------------
    # Install systemd services
    # ----------------------------------------
    install -d ${D}${systemd_system_unitdir}

    for service in \
        rcd-powercycle.service \
        rcd-manual.service \
        rcd-stress.service
    do
        sed 's|@RCD_ROOT@|/rcd_looptest|g' \
            ${S}/systemd/$service \
            > ${D}${systemd_system_unitdir}/$service

        chmod 0644 \
            ${D}${systemd_system_unitdir}/$service
    done

    # ----------------------------------------
    # Create persistent test data directory
    # ----------------------------------------
    install -d -m 0700 \
        ${D}${localstatedir}/lib/rcd-powercycle

    # Normalize ownership
    chown -R root:root ${D}/rcd_looptest

    chown root:root \
        ${D}${localstatedir}/lib/rcd-powercycle
}

# Package files
FILES:${PN} += " \
    /rcd_looptest \
    ${localstatedir}/lib/rcd-powercycle \
    ${systemd_system_unitdir}/rcd-powercycle.service \
    ${systemd_system_unitdir}/rcd-manual.service \
    ${systemd_system_unitdir}/rcd-stress.service \
"

# Preserve active configuration during package upgrades.
CONFFILES:${PN} += " \
    /rcd_looptest/test_scripts/defconfig.json \
"
