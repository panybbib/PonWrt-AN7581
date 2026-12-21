# Nokia XG-040G-MD UBI image profile (Airoha AN7581).

define Device/FitImageLzma
	KERNEL_SUFFIX := -uImage.itb
	KERNEL = kernel-bin | lzma | fit lzma $$(KDIR)/image-$$(DEVICE_DTS).dtb
	KERNEL_NAME := Image
endef

define Device/nokia_xg-040g-md-common
  $(call Device/FitImageLzma)
  DEVICE_VENDOR := Nokia
  DEVICE_MODEL := XG-040G-MD
  BLOCKSIZE := 128k
  PAGESIZE := 2048
  UBINIZE_OPTS := -E 5
  DEVICE_PACKAGES := kmod-gpio-button-hotplug kmod-leds-gpio \
    kmod-phy-airoha-en8811h kmod-regulator-userspace-consumer \
    kmod-usb-ledtrig-usbport kmod-usb3 kmod-airoha-en7572 \
    kmod-airoha-xpon airoha-ponctl airoha-pond \
    $(AIROHA_USB_STORAGE_PACKAGES)
endef

define Device/nokia_xg-040g-md-ubi-images
  UBOOTENV_IN_UBI := 1
  KERNEL_IN_UBI := 1
  KERNEL := kernel-bin | gzip
  KERNEL_INITRAMFS := kernel-bin | lzma | \
	fit lzma $$(KDIR)/image-$$(DEVICE_DTS).dtb with-initrd | pad-to 128k
  KERNEL_INITRAMFS_SUFFIX := -recovery.itb
  IMAGES := sysupgrade.itb
  IMAGE/sysupgrade.itb := append-kernel | \
	fit gzip $$(KDIR)/image-$$(DEVICE_DTS).dtb external-static-with-rootfs | \
	append-metadata
  DEVICE_PACKAGES += fitblk
endef

define Device/nokia_xg-040g-md-ubi
  $(call Device/nokia_xg-040g-md-common)
  DEVICE_VARIANT := (UBI)
  DEVICE_DTS := an7581-nokia_xg-040g-md-ubi
  $(call Device/nokia_xg-040g-md-ubi-images)
endef
TARGET_DEVICES += nokia_xg-040g-md-ubi
