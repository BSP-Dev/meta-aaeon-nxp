# uCOM-iMX93 common machine configuration

MACHINEOVERRIDES =. "ucom-imx93:"

# Kernel devicetree
KERNEL_DEVICETREE:append:ucom-imx93 = " \
  freescale/imx93-11x11-evk-ucom-imx93.dtb \
"
