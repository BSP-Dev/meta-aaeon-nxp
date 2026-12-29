# Keep the original Weston installation and only edit the board configuration.
PACKAGE_ARCH:ucom-imx95 = "${MACHINE_ARCH}"

do_install:append:ucom-imx95() {
    WESTON_INI="${D}${sysconfdir}/xdg/weston/weston.ini"

    if [ ! -f "$WESTON_INI" ]; then
        bbfatal "weston.ini not found: $WESTON_INI"
    fi

    # Remove existing autolaunch section
    # Preserve all other Weston configurations
    awk '
        /^[[:space:]]*\[/ {
            skip = ($0 ~ /^[[:space:]]*\[autolaunch\][[:space:]]*$/)
        }
        !skip { print }
    ' "$WESTON_INI" > "$WESTON_INI.tmp"

    mv "$WESTON_INI.tmp" "$WESTON_INI"

    # Enable RCD Factory Test GUI
    printf '\n[autolaunch]\n' >> "$WESTON_INI"
    printf 'path=/rcd_looptest/test_scripts/powercycle-gui.sh\n' \
        >> "$WESTON_INI"
    printf 'watch=false\n' >> "$WESTON_INI"

    chmod 0644 "$WESTON_INI"
}
