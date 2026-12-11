### AnyKernel3 Ramdisk Mod Script
## op15r-kernel - OnePlus 15R (CPH2767), GKI boot image (header v4, ramdisk in init_boot)

properties() { '
kernel.string=op15r-kernel for OnePlus 15R (Linux 6.12.69, GKI android16) @VARIANT@
do.devicecheck=1
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
device.name1=OP612DL1
device.name2=CPH2767
device.name3=CPH2767IN
device.name4=macan
device.name5=OnePlus15R
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; } # end properties

### AnyKernel install
BLOCK=boot;
IS_SLOT_DEVICE=auto;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

. tools/ak3-core.sh;

ui_print " ";
ui_print "op15r-kernel (OnePlus 15R / CPH2767)";
ui_print "Linux 6.12.69 - build @VARIANT@";
ui_print "KernelSU @KSUVER@, SUSFS, NoMount, Baseband Guard";
ui_print "Requires firmware CPH2767_17.0.1.200";
ui_print "Manager: install the KernelSU APK from the same build";
ui_print " ";

# The kernel lives in boot. The ramdisk lives in init_boot and is left untouched.
split_boot;
flash_boot;
