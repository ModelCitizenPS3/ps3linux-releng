#!/bin/bash

set -eo pipefail

# Variables
BOOT_DEV=
ROOT_PART=
SWAP_PART=
HOST_NAME="localhost"
EXCLUDES=plymouth,audit,grubby,policycoreutils,selinux-policy-targeted,ppc64-utils,initial-setup,uboot-images-armv7,uboot-images-armv8,uboot-tools,plymouth-system-theme,xorg-x11-drv-geode,fedora-release,generic-release

# Usage message
usage() {
    cat << EOF

Usage: ps3linux-install <OPTIONS>

OPTIONS:
  --boot <DEVICE>           your PS3's hard disk device name (as seen by petitboot)
                            use /dev/ps3da if your PS3 is running a Sony Firmware <= 3.15
                            use /dev/ps3dd if your PS3 is on a custom firmware like Rebug or Evilnat

  --root <PARTITION>        HDD partition number where PS3LINUX will be installed (will be formatted as ext4)

  --swap <PARTITION>        HDD partition number to be used as as swap (will be activated during the install)

  --hostname <HOSTNAME>     hostname for your new PS3LINUX installation (optional: defaults to "localhost")

  --help                    show this help

EXAMPLE: ps3linux-install --boot /dev/ps3da --root 2 --swap 1 --hostname ps3linux

NOTE: This script should only be run after your PS3's HDD has been partitioned
      and it contains at least one root partition and one swap partition. You can
      partition the drive by running "fdisk /dev/ps3dd".
    
Suggested layout: Name          Type         Size
                  /dev/ps3dd1   Linux Swap   2 GiB (2048 MiB)
                  /dev/ps3dd2   Linux        remainder of drive

EOF
}

# Call this function if a command fails while chroot virtual filesystems are mounted
umounts() {
    umount /mnt/target/tmp
    umount /mnt/target/run
    umount /mnt/target/dev/pts
    umount /mnt/target/dev
    umount /mnt/target/sys
    umount /mnt/target/proc
    echo "Command failed. Unmounted virtual filesystemd from chroot."
    exit 1
}

# Check if we have root privileges
if [ $(id -u) -ne 0 ]; then
    echo "Error: This script must be run as root." >&2
    exit 1
fi

# Parse command line arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        --boot)
            BOOT_DEV="$2"
            shift 2
            ;;
        --root)
            ROOT_PART="$2"
            shift 2
            ;;
        --swap)
            SWAP_PART="$2"
            shift 2
            ;;
        --hostname)
            HOST_NAME="$2"
            shift 2
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage
            exit 1
            ;;
    esac
done

# Make sure all necessary variables are not empty
if [ -z $BOOT_DEV ]; then
	echo "Error: No boot device provided."
	usage
	exit 1
fi
if [ -z $ROOT_PART ]; then
	echo "Error: No root partition provided."
	usage
	exit 1
fi
if [ -z $SWAP_PART ]; then
	echo "Error: No swap partition provided."
	usage
	exit 1
fi

# Make sure user provided block devices exist
if [ ! -b /dev/ps3dd ]; then
	echo "Error: Could not find HDD device /dev/ps3dd."
	exit 1
fi
if [ ! -b /dev/ps3dd$ROOT_PART ]; then
	echo "Error: Could not find root partition /dev/ps3dd$ROOT_PART."
	exit 1
fi
if [ ! -b /dev/ps3dd$SWAP_PART ]; then
	echo "Error: Could not find swap partition /dev/ps3dd$SWAP_PART."
	exit 1
fi

# Activate HDD swap partition
mkswap /dev/ps3dd$SWAP_PART
swapon -p 50 /dev/ps3dd$SWAP_PART

# Format and mount target root partition
echo ""
echo "Root partition /dev/ps3dd$ROOT_PART will now be formatted. ALL DATA ON /dev/ps3dd$ROOT_PART WILL BE DESTROYED."
read -r -p "Are you sure you want to continue? [y/N] " answer
if [[ "$answer" != "y" && "$answer" != "Y" ]]; then
    echo "Installation aborted."
    exit 0
fi
mkfs -t ext4 /dev/ps3dd$ROOT_PART
mount -t ext4 /dev/ps3dd$ROOT_PART /mnt/target

echo ""
echo "Building dnf metadata cache. This can take several minutes..."
echo ""

# Install root file system
dnf -y --releasever=28 --exclude=$EXCLUDES --installroot=/mnt/target install filesystem ps3linux-release

# Mount virtual file systems
rm -f /mnt/target/dev/null
mount -t proc /proc /mnt/target/proc
mount -t sysfs /sys /mnt/target/sys
mount -o bind /dev /mnt/target/dev
mount -o bind /dev/pts /mnt/target/dev/pts
mount -t tmpfs tmpfs /mnt/target/run
mount -t tmpfs tmpfs /mnt/target/tmp

# Create fstab and enable network in chroot
cat > /mnt/target/etc/fstab << EOF || umounts
/dev/ps3dd$ROOT_PART / ext4 noatime 0 1
/dev/ps3dd$SWAP_PART none swap pri=1 0 0
spufs /spu spufs defaults 0 0
EOF
echo "nameserver 8.8.8.8" > /mnt/target/etc/resolv.conf || umounts
echo "nameserver 8.8.4.4" >> /mnt/target/etc/resolv.conf || umounts

# Prepare bootloader config file
cat > /mnt/target/etc/yaboot.conf << EOF || umounts
boot=$BOOT_DEV
partition=$ROOT_PART
EOF

# Install kernel and additional packages
dnf -y --exclude=$EXCLUDES --installroot=/mnt/target install basesystem bash coreutils curl dhcp-client dnf-yum e2fsprogs filesystem glibc hostname initscripts iproute iputils kbd less man-db ncurses openssh-server parted passwd procps-ng rootfiles rpm setup shadow-utils sudo systemd util-linux NetworkManager kernel kernel-core kernel-modules kernel-headers NetworkManager-wifi NetworkManager-tui wpa_supplicant linux-firmware iw rfkill ca-certificates wireless-tools chrony bash-completion nfs-utils vim || umounts

# Complete bootloader config file yaboot.conf
sed -i "s|append=\"\"|append=\"video=ps3fb:mode:1669 root=/dev/ps3dd$ROOT_PART\"|" /mnt/target/etc/yaboot.conf || umounts

# Set hostname
echo "$HOST_NAME" > /mnt/target/etc/hostname || umounts

# Configure root's bashrc file
cat >> /mnt/target/root/.bashrc << EOF || umounts

alias ll='ls -lh --color=auto'
alias lla='ls -lah --color=auto'

PS1='\[\e[01;31m\]\h\[\e[01;34m\] \w $\[\e[00m\] '
EDITOR=vim
export PS1 EDITOR
EOF

# Disable selinux
#sed -i 's/SELINUX=enforcing/SELINUX=disabled/g' /mnt/target/etc/selinux/config || umounts

# Enable ps3vram swap
echo "ps3vram" > /mnt/target/etc/modules-load.d/ps3vram.conf || umounts
echo 'KERNEL=="ps3vram", ACTION=="add", RUN+="/sbin/mkswap /dev/ps3vram", RUN+="/sbin/swapon -p 2 /dev/ps3vram"' > /mnt/target/etc/udev/rules.d/10-ps3vram.rules || umounts

cat > /mnt/target/etc/sysctl.d/98-ps3linux.conf << EOF || umounts
kernel.yama.ptrace_scope = 1
vm.min_free_kbytes = 4096
vm.watermark_scale_factor = 50
vm.vfs_cache_pressure = 150
net.core.rmem_max = 262144
net.core.wmem_max=262144
net.ipv4.tcp_rmem = 4096 65536 262144
EOF

# Remove dnf caches
dnf --installroot=/mnt/target clean all || umounts

# Some X11 configs
cat > /mnt/target/etc/X11/xorg.conf.d/99-ps3linux.conf << EOF || umounts
Section "ServerFlags"
    Option          "Xinerama" "0"
    Option          "OffTime" "0"
    Option          "BlankTime" "0"
    Option          "SuspendTime" "0"
    Option          "StandbyTime" "0"
EndSection
EOF

# Set initial systemd services
chroot /mnt/target /usr/bin/systemctl set-default multi-user.target || umounts
chroot /mnt/target /usr/bin/systemctl enable NetworkManager.service || umounts
chroot /mnt/target /usr/bin/systemctl enable NetworkManager-dispatcher.service || umounts
chroot /mnt/target /usr/bin/systemctl enable chronyd.service || umounts
chroot /mnt/target /usr/bin/systemctl enable sshd.service || umounts
chroot /mnt/target /usr/bin/systemctl disable NetworkManager-wait-online.service || umounts
chroot /mnt/target /usr/bin/systemctl disable systemd-networkd.service || umounts
chroot /mnt/target /usr/bin/systemctl disable systemd-networkd.socket || umounts
chroot /mnt/target /usr/bin/systemctl disable firewalld.service || umounts
chroot /mnt/target /usr/bin/systemctl disable sssd-secrets.socket || umounts
chroot /mnt/target /usr/bin/systemctl disable sssd.service || umounts
chroot /mnt/target /usr/bin/systemctl disable timedatex.service || umounts
chroot /mnt/target /usr/bin/systemctl disable auditd.service || umounts
chroot /mnt/target /usr/bin/systemctl disable dnf-makecache.timer || umounts

# Set root password
echo "" || umounts
echo "Set a root password." || umounts
echo "" || umounts
chroot /mnt/target /usr/bin/passwd root || umounts

# Unmount filesystems
umount /mnt/target/tmp
umount /mnt/target/run
umount /mnt/target/dev/pts
umount /mnt/target/dev
umount /mnt/target/sys
umount /mnt/target/proc
umount /mnt/target

# Deactivate HDD swap
swapoff /dev/ps3dd$SWAP_PART

echo ""
echo "PS3LINUX install is complete."
echo "You may reboot your Playstation 3."
echo ""

exit 0

