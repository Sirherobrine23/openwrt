# SPDX-License-Identifier: GPL-2.0-only

OTHER_MENU:=Other modules


define KernelPackage/pwm-airoha
  SUBMENU:=$(OTHER_MENU)
  TITLE:=Airoha AN7581 and AN7583 PWM
  DEPENDS:=@TARGET_airoha_an7581||TARGET_airoha_an7583
  KCONFIG:= \
        CONFIG_PWM=y \
        CONFIG_PWM_AIROHA=y
  FILES:= \
        $(LINUX_DIR)/drivers/pwm/pwm-airoha.ko
  AUTOLOAD:=$(call AutoProbe,pwm-airoha)
endef

define KernelPackage/pwm-airoha/description
 Kernel module to use the PWM channel on Airoha SoC
endef

$(eval $(call KernelPackage,pwm-airoha))


define KernelPackage/xpon-diag
  SUBMENU:=$(OTHER_MENU)
  TITLE:=xPON Passive PLOAM/OMCI Diagnostic Tracer
  DEPENDS:=@TARGET_airoha
  KCONFIG:= \
	CONFIG_XPON_DIAG=m
  FILES:= \
	$(LINUX_DIR)/net/xpon/xpon-diag.ko
endef

define KernelPackage/xpon-diag/description
 Loadable passive diagnostic tracer for the Linux xPON subsystem.
 Hooks PLOAM RX/TX, O-state transitions, OMCI RX/TX (with full hex
 PDU dumps and faked-response flags), EPON OAM, link/LOS transitions,
 T-CONT and GEM port events via RCU into a spinlock-protected debugfs
 ring buffer (/sys/kernel/debug/xpon-diag) and optional xponmon0 capture
 netdev, with zero overhead when unloaded and no UART timing stalls.
endef

$(eval $(call KernelPackage,xpon-diag))

