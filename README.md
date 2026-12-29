# AAEON NXP Manifest README
- This repo is dedicated to the NXP IMX-based modules. Here you can find the Yocto BSP recipes for AAEON.
- You can follow the same steps to build your own customized BSP based on your interests.
- For example, for i.MX Linux BSP releases based on Yocto Project `Wrynose`, the branch is `wrynose`
## Install the `repo` utility:
- To use this manifest repo, the `repo` tool must be installed first.
```bash
mkdir ~/bin
curl http://commondatastorage.googleapis.com/git-repo-downloads/repo  > ~/bin/repo
chmod a+x ~/bin/repo
PATH=${PATH}:~/bin
```
## Install essential host packages
- Your Build Host must install required packages for the Yocto build. Reference to the section "Build Host Packages" in the document "Yocto Project Quick build".
    - [Build-Host-Packages](https://docs.yoctoproject.org/wrynose/brief-yoctoprojectqs/index.html#build-host-packages)

## Download the Yocto Project BSP
```plaintext
mkdir <release> && cd <release>
repo init -u https://github.com/BSP-Dev/aaeon-manifest.git -b <branch name> [ -m <release manifest>]
repo sync
```
- Each branch has detailed READMEs describing exact syntax.

- Please see the corresponding sections below for details.

### Support Devices

| Machine     | DDR   |
| ----------- | ----- |
| uCOM-IMX95  | 16G   |

### Build uCOM-IMX95 BSP
- (1)	Download Yocto BSP with kernel 6.18.20
    ```bash!
    repo init -u https://github.com/BSP-Dev/aaeon-manifest.git -b wrynose -m aaeon-imx-6.18.20-2.0.0.xml
    ```
- (2)	Setup the build folder for a BSP release:
    ```bash!
	[MACHINE=<machine>] [DISTRO=fsl-imx-<backend>] source ./aaeon-imx-setup-release.sh -b bld-<backend>
	<machine>   defaults to `ucom-imx93-v1`
	<backend>   Graphics backend type
    xwayland    Wayland with X11 support - default distro
    wayland     Wayland
    fb          Framebuffer (not supported for mx8)
    ```
	Examples:
	- Setup for Xwayland
	```bash
	MACHINE=ucom-imx95-lpddr5 DISTRO=fsl-imx-xwayland source ./aaeon-imx-setup-release.sh -b build-ucom-imx95
	```
    
- (3)	Build an image:
    ```bash!
	bitbake <image recipe>
    ```
- Some image recipe:
	| Image Name | Description |
	| -------- | -------- |
	| imx-image-core | core image with basic graphics and no multimedia |
	| imx-image-multimedia | image with multimedia and graphics |
	| imx-image-full | image with multimedia and machine learning and Qt |

### Note: If compilation fails during the linux-libc-headers do_package task, downgrade the host tar package to 1.34+dfsg-1build3 and rebuild:
	sudo apt install tar=1.34+dfsg-1build3
- See NXP Community Discussion for details (https://community.nxp.com/t5/S32G/Compilation-failure-occurs-with-BSP46-paired-with-linux-libc/m-p/2394142#M16601)
