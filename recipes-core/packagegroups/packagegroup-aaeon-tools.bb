
SUMMARY = "AAEON BSP Development and Debugging Tools"
DESCRIPTION = "Tools for BSP bring-up, hardware validation, stress testing and on-target development"
LICENSE = "MIT"

PACKAGE_ARCH = "${MACHINE_ARCH}"

inherit packagegroup

# System utilities
AAEON_SYSTEM_TOOLS = " \
    bash \
    coreutils \
    util-linux \
    util-linux-hwclock \
    procps \
    findutils \
    diffutils \
    kmod \
    file \
    which \
    tree \
    vim \
    tmux \
    htop \
    lsof \
    sysstat \
    rsync \
    curl \
    wget \
    minicom \
    jq \
    gzip \
    xz \
    ncurses-tools \
    bc \
    dpkg \
    gawk \
    sed \
"

# On-target development and compilation
AAEON_BUILD_TOOLS = " \
    packagegroup-core-buildessential \
    cmake \
    ninja \
    glibc-dev \
    linux-libc-headers-dev \
    git \
    gdb \
    strace \
    python3 \
    python3-pip \
"

# System stress and performance testing
AAEON_STRESS_TOOLS = " \
    stress-ng \
    sysbench \
    memtester \
    fio \
    rt-tests \
    perf \
    trace-cmd \
"

# Storage and filesystem validation
AAEON_STORAGE_TOOLS = " \
    hdparm \
    mmc-utils \
    nvme-cli \
    smartmontools \
    parted \
    e2fsprogs \
    dosfstools \
    gptfdisk \
"

# Ethernet and network validation
AAEON_NETWORK_TOOLS = " \
    net-tools \
    iproute2 \
    iproute2-tc \
    ethtool \
    iperf3 \
    tcpdump \
    bridge-utils \
    linuxptp \
    can-utils \
    iputils-ping \
"

# Hardware interface validation
AAEON_HARDWARE_TOOLS = " \
    pciutils \
    usbutils \
    libgpiod-tools \
    i2c-tools \
    spidev-test \
    devmem2 \
    dtc \
    evtest \
    tpm2-tools \
    libtss2-tcti-device \
"

# Display and graphics validation
AAEON_DISPLAY_TOOLS = " \
    libdrm \
    libdrm-dev \
    libdrm-tests \
"

# Audio validation
AAEON_AUDIO_TOOLS = " \
    alsa-utils \
    alsa-lib-dev \
"

# Camera and multimedia validation
AAEON_MULTIMEDIA_TOOLS = " \
    v4l-utils \
    media-ctl \
"

# Kernel modules
AAEON_KERNEL_TOOLS = " \
    kernel-modules \
"

RDEPENDS:${PN} = " \
    ${AAEON_SYSTEM_TOOLS} \
    ${AAEON_BUILD_TOOLS} \
    ${AAEON_STRESS_TOOLS} \
    ${AAEON_STORAGE_TOOLS} \
    ${AAEON_NETWORK_TOOLS} \
    ${AAEON_HARDWARE_TOOLS} \
    ${AAEON_DISPLAY_TOOLS} \
    ${AAEON_AUDIO_TOOLS} \
    ${AAEON_MULTIMEDIA_TOOLS} \
    ${AAEON_KERNEL_TOOLS} \
"

RDEPENDS:${PN} += " \
    python3 \
    python3-pyserial \
    libusb1 \
    libusb1-dev \
"

# Factory test currently ships the uCOM-IMX95 hardware configuration.
RDEPENDS:${PN}:append:ucom-imx95 = " aaeon-test"
