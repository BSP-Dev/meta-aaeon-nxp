#!/usr/bin/env bash
#
# i.MX Yocto Project Build Environment Setup Script
#
# Copyright (C) 2011-2016 Freescale Semiconductor
# Copyright 2017, 2019-2024 NXP
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA  02110-1301  USA

# Source from the BSP root after repo sync.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    echo "Use source ./aaeon-imx-setup-release.sh" >&2
    exit 1
fi

aaeon_setup() {
    local root=$PWD aaeon_layer build='' machine=${MACHINE:-} distro=${DISTRO:-fsl-imx-xwayland}
    local option OPTIND=1 OPTARG file
    local -a machines=()
    aaeon_layer=$root/sources/meta-aaeon-imx
    if [[ ! -f $aaeon_layer/conf/layer.conf ]]; then
        aaeon_layer=$(dirname "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")")
    fi
    for file in "$aaeon_layer"/conf/machine/*.conf; do
        [[ -f $file ]] || continue
        file=${file##*/}
        machines+=("${file%.conf}")
    done

    while getopts ':hb:' option; do
        case $option in
            h)
                echo 'Usage: MACHINE=<machine> DISTRO=<distro> source ./aaeon-imx-setup-release.sh [-b build-dir]'
                echo 'AAEON machines'
                printf '  %s\n' "${machines[@]}"
                echo 'NXP distros (default fsl-imx-xwayland)'
                for file in "$root"/sources/meta-imx/*/conf/distro/*.conf; do
                    [[ -f $file ]] || continue
                    file=${file##*/}
                    echo "  ${file%.conf}"
                done
                return 0 ;;
            b) build=$OPTARG ;;
            *) echo 'Use -h for help' >&2; return 1 ;;
        esac
    done
    shift "$((OPTIND - 1))"
    if (( $# )) || [[ -n $build && ( $build == /* || $build == *[[:space:]]* ) ]]; then
        echo 'Use a relative build directory without spaces' >&2
        return 1
    fi
    if [[ ! -f ./setup-environment ]]; then
        echo 'Run repo sync in the BSP root first' >&2
        return 1
    fi
    if [[ -z $machine && ${#machines[@]} == 1 ]]; then
        machine=${machines[0]}
    fi
    if [[ -z $build ]]; then
        if [[ -z $machine ]]; then
            echo 'Set MACHINE or specify an existing build with -b' >&2
            return 1
        fi
        build=build-$machine
    fi

    local new_build=true
    if [[ -f $build/conf/local.conf && -f $build/conf/bblayers.conf ]]; then
        new_build=false
    elif [[ -e $build/conf/local.conf || -e $build/conf/bblayers.conf ]]; then
        echo "Incomplete configuration in $build/conf" >&2
        return 1
    fi

    if [[ $new_build == true ]]; then
        if [[ -z $machine || $machine == */* || ! -f $aaeon_layer/conf/machine/$machine.conf ]]; then
            echo 'Select an AAEON MACHINE listed by -h' >&2
            return 1
        fi
        if [[ $machine != imx6* && $machine != imx7* && $distro != *wayland* ]]; then
            echo "Only Wayland distros are supported for $machine" >&2
            return 1
        fi
        source ./sources/meta-imx/tools/setup-utils.sh || return 1
        local MACHINE=$machine DISTRO=$distro
    fi

    local FSL_EULA_FILE=$root/sources/meta-imx/LICENSE.txt
    source ./setup-environment "$build" || return 1
    if [[ ! $PWD -ef $root/$build || ! -f conf/local.conf || ! -f conf/bblayers.conf ]]; then
        echo "Setup did not initialize $build" >&2
        return 1
    fi

    if [[ $new_build == true ]]; then
        cp conf/local.conf conf/local.conf.org || return 1
        cp conf/bblayers.conf conf/bblayers.conf.org || return 1
        cat >> conf/local.conf <<EOF || return 1

# AAEON development image
MACHINE = "$machine"
DISTRO = "$distro"
PACKAGE_CLASSES = "package_deb"
EXTRA_IMAGE_FEATURES += "package-management"
EOF

        # NXP i.MX release layers
        for file in \
            meta-imx/meta-imx-bsp \
            meta-imx/meta-imx-sdk \
            meta-imx/meta-imx-ml \
            meta-imx/meta-imx-v2x \
            meta-nxp-demo-experience \
            meta-nxp-connectivity/meta-nxp-matter-baseline \
            meta-nxp-connectivity/meta-nxp-openthread
        do
            hook_in_layer "$file" || return 1
        done

        for file in \
            meta-arm/meta-arm \
            meta-arm/meta-arm-toolchain \
            meta-clang \
            meta-openembedded/meta-gnome \
            meta-openembedded/meta-networking \
            meta-openembedded/meta-filesystems \
            meta-openembedded/meta-perl \
            meta-qt6 \
            meta-security/meta-parsec \
            meta-security/meta-tpm \
            meta-virtualization \
            meta-freescale-ml
        do
            printf 'BBLAYERS += "${BSPDIR}/sources/%s"\n' "$file" >> conf/bblayers.conf || return 1
        done
    fi

    # Keep existing AAEON layer registrations when reopening a build.
    if ! grep -Eq '(^|/)(meta-aaeon-imx|meta-aaeon-nxp)(/|[[:space:]"]|$)' conf/bblayers.conf; then
        if [[ $aaeon_layer == "$root/sources/meta-aaeon-imx" ]]; then
            aaeon_layer='${BSPDIR}/sources/meta-aaeon-imx'
        fi
        printf '\nBBLAYERS += "%s"\n' "$aaeon_layer" >> conf/bblayers.conf || return 1
    fi

    if ! grep -Fxq '# AAEON build resource limits' conf/local.conf; then
        cat >> conf/local.conf <<'EOF' || return 1

# AAEON build resource limits
BB_NUMBER_THREADS = "3"
BB_NUMBER_PARSE_THREADS = "3"
PARALLEL_MAKE = "-j 3"
PARALLEL_MAKEINST = "-j 3"
BB_TASK_NICE_LEVEL = "10"
BB_TASK_IONICE_LEVEL = "2.7"
EOF
    fi

    if [[ $new_build == true ]]; then
        echo 'Development image with empty root password'
        bitbake-config-build enable-fragment core/yocto/root-login-with-empty-password || return 1
    fi
    echo "Build directory: $PWD"
}

aaeon_setup "$@"
