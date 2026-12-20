k618_overrides_config = {
    # Qualcomm's TZ memory allocator mode on the phone (the kernel's choice, not in gki_defconfig)
    "CONFIG_QCOM_TZMEM_MODE_SHMBRIDGE": "y",
    # WALT is written against 6.12's scheduler internals: off until it is ported (or madrid's
    # 6.18 sched-walt.ko is used); the modules that use it have it behind this config
    "CONFIG_SCHED_WALT": "n",
    # the 13 Pro's (kalama's) USB 2 PHY: eUSB2 with a repeater; canoe has another
    "CONFIG_USB_MSM_EUSB2_PHY": "m",
    # kalama's CPU frequency driver, and Gunyah's virtual watchdog the 13 Pro loads at first stage
    "CONFIG_ARM_QCOM_CPUFREQ_HW": "m",
    "CONFIG_GH_VIRT_WATCHDOG": "m",
    # kalama's SoC drivers (kernel-6.18/k618_kalama.py)
    "CONFIG_ARCH_KALAMA": "y",
    "CONFIG_SM_GCC_KALAMA": "m",
    "CONFIG_SM_CAMCC_KALAMA": "m",
    "CONFIG_SM_DISPCC_KALAMA": "m",
    "CONFIG_SM_GPUCC_KALAMA": "m",
    "CONFIG_SM_TCSRCC_KALAMA": "m",
    "CONFIG_SM_VIDEOCC_KALAMA": "m",
    "CONFIG_SM_DEBUGCC_KALAMA": "m",
    "CONFIG_PINCTRL_KALAMA": "m",
    "CONFIG_INTERCONNECT_QCOM_KALAMA": "m",
    "CONFIG_PHY_QCOM_UFS_V4_KALAMA": "m",
}
