#!/bin/sh

set -euo pipefail

CHROOT_PATH=$(pwd)/PS3LINUX_ppc64_chroot

# Check if we have root privileges
if [ $(id -u) -ne 0 ]; then
    echo "Error: This script must be run as root." >&2
    exit 1
fi

# Check if chroot directory exists
if [[ ! -d $CHROOT_PATH ]]; then
    echo "Error: Directory $CHROOT_PATH does not exist. You must first run 'PS3LINUX_Live_ISO_gen.sh --keep'." >&2
    exit 1
fi

# Mount virtual filesystems for chroot
mount -t proc /proc $CHROOT_PATH/proc
mount -t sysfs /sys $CHROOT_PATH/sys
mount -o bind /dev $CHROOT_PATH/dev
mount -o bind /dev/pts $CHROOT_PATH/dev/pts
mount -t tmpfs tmpfs $CHROOT_PATH/run
mount -t tmpfs tmpfs $CHROOT_PATH/tmp

# Enter chroot
/bin/bash -c "chroot $CHROOT_PATH /usr/bin/env -i ARCH=powerpc HOME=/root TERM=$TERM PS1='\u:\w\$ ' PATH=/root/.local/bin:/usr/lib64/ccache:/usr/bin:/usr/sbin:/bin:/sbin /bin/bash --login"

# Unmount virtual filesystems for chroot
umount $CHROOT_PATH/tmp
umount $CHROOT_PATH/run
umount $CHROOT_PATH/dev/pts
umount $CHROOT_PATH/dev
umount $CHROOT_PATH/sys
umount $CHROOT_PATH/proc

