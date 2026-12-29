# i.MX95 15x15 B0 + LPDDR5 16 GiB (custom board)
# Install DDR Tool output into the OEI LPDDR5 board directory.
# The machine conf must set:
#   OEI_BOARD = "mx95lp5"
#   OEI_DDR_CONFIG = "imx95_15x15_lpddr5_16gb_timing"
# Only for MACHINE=ucom-imx95-lpddr5.

FILESEXTRAPATHS:prepend:ucom-imx95 := "${THISDIR}/files:"

SRC_URI:append:ucom-imx95 = " file://imx95_15x15_lpddr5_16gb_timing.c"

do_configure:prepend:ucom-imx95() {
    timing_name="imx95_15x15_lpddr5_16gb_timing.c"
    timing_src="${UNPACKDIR}/${timing_name}"

    # Compatibility fallback for Yocto releases unpacking local files to WORKDIR.
    if [ ! -f "${timing_src}" ]; then
        timing_src="${WORKDIR}/${timing_name}"
    fi

    if [ ! -f "${timing_src}" ]; then
        bbfatal "Cannot locate custom LPDDR5 timing file: ${timing_name}"
    fi

    timing_dir="${S}/boards/mx95lp5/ddr"
    if [ ! -d "${timing_dir}" ]; then
        bbfatal "OEI LPDDR5 board directory missing: ${timing_dir}"
    fi

    install -m 0644 "${timing_src}" "${timing_dir}/${timing_name}"
    bbnote "Installed custom LPDDR5 timing: ${timing_dir}/${timing_name}"
}
