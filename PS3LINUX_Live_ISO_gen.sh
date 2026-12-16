#!/bin/bash

set -eo pipefail

# Variables
KEEP=0
JOBS=1
KVER=6.18.64
CHROOT_PATH=$(pwd)/PS3LINUX_ppc64_chroot
LIVE_ISO_PATH=$(pwd)/PS3LINUX_Live_ISO
INITRAMFS_PATH=$(pwd)/initramfs
RESOURCES_PATH=$(pwd)/resources
EXCLUDES=plymouth,sssd,sssd-common,firewalld,audit,grubby,openssh-clients,dnf-plugins-core,dracut-config-rescue,policycoreutils,selinux-policy-targeted,ppc64-utils,dracut-config-generic,initial-setup,uboot-images-armv7,uboot-images-armv8,uboot-tools,plymouth-system-theme,xorg-x11-drv-geode

# Usage message
usage() {
   cat << EOF
Usage: PS3LINUX_Live_ISO_gen.sh [options]

Options:
    --keep      Do not delete the ppc64 chroot directory generated during the build.
                You can use this chroot for developing and packaging software for PS3LINUX.

    --jobs N    Compile kernel wih N parallel jobs. Default is N=1.

    --help      Show this help

EOF
}

# Call this function if a command fails while chroot virtual filesystems are mounted
umounts() {
    umount $CHROOT_PATH/tmp
    umount $CHROOT_PATH/run
    umount $CHROOT_PATH/dev/pts
    umount $CHROOT_PATH/dev
    umount $CHROOT_PATH/sys
    umount $CHROOT_PATH/proc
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
        --keep)
            KEEP=1
            shift 1
            ;;
        --jobs)
            if [[ -z "$2" || "$2" == -* ]]; then
                echo "Error: --jobs requires a numeric argument." >&2
                usage
                exit 1
            fi
            JOBS="$2"
            shift 2
            ;;
        --help)
            usage
            exit 0
            ;;
        *)
            echo "Error. Unknown argument: $1"
            usage
            exit 1
            ;;
    esac
done

# Check if needed programs are installed
if ! command -v powerpc64-linux-gnu-gcc >/dev/null 2>&1; then
    echo "Error: powerpc64-linux-gnu-gcc is not installed." >&2
    echo "Please install gcc-powerpc64-linux-gnu and binutils-powerpc64-linux-gnu." >&2
    exit 1
fi
if ! command -v cpio >/dev/null 2>&1; then
    echo "Error: cpio is not installed. Please install cpio." >&2
    exit 1
fi
if ! command -v gzip >/dev/null 2>&1; then
    echo "Error: gzip is not installed. Please install gzip." >&2
    exit 1
fi
if ! command -v mksquashfs >/dev/null 2>&1; then
    echo "Error: mksquashfs is not installed. Please install squashfs-tools." >&2
    exit 1
fi
if ! command -v mkisofs >/dev/null 2>&1; then
    echo "Error: mkisofs is not installed. Please install xorriso." >&2
    exit 1
fi
if [[ ! -f "/proc/sys/fs/binfmt_misc/qemu-ppc64" ]]; then
    echo "Error: '/proc/sys/fs/binfmt_misc/qemu-ppc64' does not exist." >&2
    echo "Please install qemu-user-static-ppc and enable the proc-sys-fs-binfmt_misc.mount systemd unit." >&2
    exit 1
fi

# Check if subdirectories for build already exist
if [ -d $CHROOT_PATH ]; then
    echo "Error: Directory $CHROOT_PATH exists. Please delete it." >&2
    exit 1
fi
if [ -d $INITRAMFS_PATH ]; then
    echo "Error: Directory $INITRAMFS_PATH exists. Please delete it." >&2
    exit 1
fi
if [ -d $LIVE_ISO_PATH ]; then
    echo "Error: Directory $LIVE_ISO_PATH exists. Please delete it." >&2
    exit 1
fi
if [ -d $(pwd)/linux-$KVER ]; then
    echo "Error: Directory linux-$KVER exists. Please delete it." >&2
    exit 1
fi
if [ -d $(pwd)/kmods ]; then
    echo "Error: Directory kmods exists. Please delete it." >&2
    exit 1
fi

# Cross compile a kernel
wget https://www.kernel.org/pub/linux/kernel/v6.x/linux-$KVER.tar.xz
tar xf linux-$KVER.tar.xz
pushd linux-$KVER
patch -p1 < $RESOURCES_PATH/0001-ps3stor-multiple-regions.patch
patch -p1 < $RESOURCES_PATH/0002-spufs-fix-deadlock-and-dir-lifetimes.patch
cp -f $RESOURCES_PATH/config-live .config
ARCH=powerpc CROSS_COMPILE=powerpc64-linux-gnu- make olddefconfig
ARCH=powerpc CROSS_COMPILE=powerpc64-linux-gnu- make -j$JOBS zImage modules
ARCH=powerpc CROSS_COMPILE=powerpc64-linux-gnu- INSTALL_MOD_PATH=$(pwd)/../kmods INSTALL_MOD_STRIP=1 make modules_install
popd

# Create chroot directory. This will become our live ISO's root filesystem.
mkdir -p "$CHROOT_PATH"

# Install root filesystem into chroot directory
dnf -y --use-host-config --releasever=28 --forcearch=ppc64 --disable-repo=* --enable-repo=fedora --setopt=install_weak_deps=False --setopt=tsflags=nodocs --installroot=$CHROOT_PATH --exclude=$EXCLUDES install filesystem

# Mount virtual filesystems
mount -t proc /proc $CHROOT_PATH/proc
mount -t sysfs /sys $CHROOT_PATH/sys
mount -o bind /dev $CHROOT_PATH/dev
mount -o bind /dev/pts $CHROOT_PATH/dev/pts
mount -t tmpfs tmpfs $CHROOT_PATH/run
mount -t tmpfs tmpfs $CHROOT_PATH/tmp

# Some packages look for this file 
touch $CHROOT_PATH/etc/fstab || umounts

# Enable networking in chroot
echo "nameserver 8.8.8.8" > $CHROOT_PATH/etc/resolv.conf || umounts
echo "nameserver 8.8.4.4" >> $CHROOT_PATH/etc/resolv.conf || umounts

# Install dnf package manager into chroot directory
dnf -y --releasever=28 --forcearch=ppc64 --disable-repo=* --enable-repo=fedora --setopt=install_weak_deps=False --setopt=tsflags=nodocs --installroot=$CHROOT_PATH --exclude=$EXCLUDES install dnf || umounts

# Install packages
chroot $CHROOT_PATH /usr/bin/dnf -y --releasever=28 --forcearch=ppc64 --disablerepo=* --enablerepo=fedora --setopt=install_weak_deps=False --setopt=tsflags=nodocs --exclude=$EXCLUDES install basesystem bash coreutils curl dhcp-client dnf-yum e2fsprogs filesystem glibc hostname initscripts iproute iputils kbd less man-db ncurses openssh-server parted passwd procps-ng rootfiles rpm setup shadow-utils sudo systemd util-linux vim-minimal NetworkManager glx-utils mesa-dri-drivers xorg-x11-drv-ati xorg-x11-drv-fbdev xorg-x11-drv-libinput xorg-x11-drv-nouveau xorg-x11-drv-qxl xorg-x11-drv-wacom xorg-x11-server-Xorg xorg-x11-utils xorg-x11-xauth xorg-x11-xinit udisks2-zram bash-completion nano lynx chrony NetworkManager-wifi NetworkManager-tui wpa_supplicant linux-firmware iw rfkill ca-certificates wireless-tools python3 python3-tkinter tigervnc-server-minimal xorg-x11-xkb-utils xkeyboard-config openbox xorg-x11-fonts-misc dejavu-sans-fonts feh xterm gparted htop terminus-fonts-console || umounts

# Configure PS3LINUX rpm repos for live session
cat > $CHROOT_PATH/etc/yum.repos.d/ps3linux.repo << EOF || umounts
[base]
name=PS3LINUX Base - ppc64
baseurl=https://ps3linux.net/ps3linux-repos/base/ppc64/
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-ps3linux-primary

[bulletstorm]
name=PS3LINUX Bulletstorm - ppc64
baseurl=https://ps3linux.net/ps3linux-repos/bulletstorm/ppc64/
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-ps3linux-primary
EOF

# Build dnf cache for Base repo; save it for ps3linux-install-gui.py to use during install
chroot $CHROOT_PATH /usr/bin/mkdir -p /usr/share/ps3linux-install-gui/dnf-cache || umounts
chroot $CHROOT_PATH /usr/bin/dnf -y --releasever=28 --disablerepo=* --enablerepo=base makecache || umounts
cp -a $CHROOT_PATH/var/cache/dnf/base* "$CHROOT_PATH/usr/share/ps3linux-install-gui/dnf-cache"/ || umounts

# Clear dnf metadata cache in chroot
chroot $CHROOT_PATH /usr/bin/dnf clean all || umounts

# Additional configurations for the live session
cat > $CHROOT_PATH/usr/sbin/zram-swap.sh << EOF || umounts
#!/bin/bash

set -e

echo "lz4" > /sys/block/zram0/comp_algorithm
echo 134217728 > /sys/block/zram0/disksize
mkswap /dev/zram0
swapon -p 100 /dev/zram0
EOF
cat > $CHROOT_PATH/etc/systemd/system/zram-swap.service << EOF || umounts
[Unit]
Description=ZRAM Swap Setup
DefaultDependencies=no
Before=swap.target
ConditionPathExists=/sys/block/zram0

[Service]
Type=oneshot
ExecStart=/usr/sbin/zram-swap.sh
RemainAfterExit=yes

[Install]
WantedBy=swap.target
EOF
chroot $CHROOT_PATH /usr/bin/mkdir -p /etc/systemd/system/getty@tty1.service.d || umounts
cat > $CHROOT_PATH/etc/systemd/system/getty@tty1.service.d/autologin.conf << EOF || umounts
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin root --noclear %I linux
EOF
cat > $CHROOT_PATH/etc/sysctl.d/98-ps3linux.conf << EOF || umounts
vm.swappiness = 10
kernel.yama.ptrace_scope = 1
vm.min_free_kbytes = 4096
vm.watermark_scale_factor = 50
vm.vfs_cache_pressure = 150
net.core.rmem_max = 262144
net.core.wmem_max=262144
net.ipv4.tcp_rmem = 4096 65536 262144
EOF
cat > $CHROOT_PATH/etc/X11/xorg.conf.d/99-ps3linux.conf << EOF || umounts
Section "ServerFlags"
    Option  "Xinerama" "0"
    Option  "OffTime" "0"
    Option  "BlankTime" "0"
    Option  "SuspendTime" "0"
    Option  "StandbyTime" "0"
EndSection
EOF
cat > $CHROOT_PATH/etc/vconsole.conf << EOF || umounts
FONT="ter-124n"
KEYMAP="us"
EOF
cat > $CHROOT_PATH/etc/X11/xinit/xinitrc << EOF || umounts
. /etc/X11/xinit/xinitrc-common
exec openbox-session
EOF
cat >> $CHROOT_PATH/etc/xdg/openbox/autostart << EOF || umounts
feh --bg-center /usr/share/openbox/playstation-minimalism-1920x1080.jpg &
/usr/bin/python3 /usr/sbin/ps3linux-install-gui.py &
EOF
cat > $CHROOT_PATH/etc/motd << EOF || umounts
PS3LINUX (Bulletstorm) Live Net Install ISO

***IMPORTANT***
If you do not have a wired ethernet connection, you should
configure and enable WIFI before running the net installer.

Run "nmtui" to configure WIFI if needed.

To run my PS3LINUX net installer in a GUI desktop, run "startx".

To run the net installer and control it remotely via VNC, run "ps3linux-install-vnc.sh".
You will need a VNC client to connect to the service; I reccomend TigerVNC.

Have fun!

EOF
chroot $CHROOT_PATH /usr/bin/echo "ps3live" > $CHROOT_PATH/etc/hostname || umounts
chroot $CHROOT_PATH /usr/bin/echo "ps3vram" > $CHROOT_PATH/etc/modules-load.d/ps3vram.conf || umounts
chroot $CHROOT_PATH /usr/bin/echo "export PS1='\[\e[01;31m\]\h\[\e[01;34m\] \w $\[\e[00m\] '" >> $CHROOT_PATH/root/.bashrc || umounts
chroot $CHROOT_PATH /usr/bin/echo 'KERNEL=="ps3vram", ACTION=="add", RUN+="/sbin/mkswap /dev/ps3vram", RUN+="/sbin/swapon -p 200 /dev/ps3vram"' > $CHROOT_PATH/etc/udev/rules.d/10-ps3vram.rules || umounts
chroot $CHROOT_PATH /usr/bin/mkdir -p /mnt/target || umounts
chroot $CHROOT_PATH /usr/bin/mkdir -p /usr/share/openbox || umounts
chroot $CHROOT_PATH /usr/bin/chmod 0755 /usr/sbin/zram-swap.sh || umounts
chroot $CHROOT_PATH /usr/bin/ssh-keygen -A || umounts
cp -f $RESOURCES_PATH/RPM-GPG-KEY-ps3linux-primary $CHROOT_PATH/etc/pki/rpm-gpg/RPM-GPG-KEY-ps3linux-primary || umounts
cp -f $RESOURCES_PATH/ps3linux-install-gui.py $CHROOT_PATH/usr/sbin/ps3linux-install-gui.py || umounts
cp -f $RESOURCES_PATH/ps3linux-install-vnc.sh $CHROOT_PATH/usr/sbin/ps3linux-install-vnc.sh || umounts
cp -f $RESOURCES_PATH/rc.xml $CHROOT_PATH/etc/xdg/openbox/rc.xml || umounts
cp -f $RESOURCES_PATH/PlayStation-3-Cell-BE-CPU.gif $CHROOT_PATH/usr/share/ps3linux-install-gui/PlayStation-3-Cell-BE-CPU.gif || umounts
cp -f $RESOURCES_PATH/playstation-minimalism-1920x1080.jpg $CHROOT_PATH/usr/share/openbox/playstation-minimalism-1920x1080.jpg || umounts
rm -f $CHROOT_PATH/etc/yum.repos.d/fedora* || umounts

chroot $CHROOT_PATH /usr/bin/systemctl set-default multi-user.target || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask fedora-import-state.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask fedora-readonly.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask fedora-domainname.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask fedora-loadmodules.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask NetworkManager-wait-online.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask rsyslog.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask udisks2.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask dnf-makecache.timer || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask plymouth-start.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask plymouth-quit.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask plymouth-quit-wait.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask plymouth-read-write.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-journal-catalog-update.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-update-done.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-machine-id-commit.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask xfs_scrub_all.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask xfs_scrub@.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask xfs_scrub_fail@.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-quotacheck.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask quotaon.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-hibernate.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-hybrid-sleep.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-suspend.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-hibernate-resume@.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-backlight@.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask wacom-inputattach@.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-rfkill.socket || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask mdmonitor.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask mdadm-grow-continue@.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask mdadm-last-resort@.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask mdadm-last-resort@.timer || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask mdmon@.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask multipathd.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask multipathd.socket || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask selinux-autorelabel.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask selinux-autorelabel-mark.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask selinux-autorelabel.target || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-coredump.socket || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-coredump@.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-networkd.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-networkd.socket || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-networkd-wait-online.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-resolved.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask systemd-timesyncd.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask sshd.socket || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask ebtables.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask rdisc.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl mask debug-shell.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl enable zram-swap.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl enable NetworkManager.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl enable NetworkManager-dispatcher.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl enable sshd.service || umounts
chroot $CHROOT_PATH /usr/bin/systemctl enable chronyd.service || umounts

# Unmount virtual filesystems from our ppc64 chroot
umount $CHROOT_PATH/tmp
umount $CHROOT_PATH/run
umount $CHROOT_PATH/dev/pts
umount $CHROOT_PATH/dev
umount $CHROOT_PATH/sys
umount $CHROOT_PATH/proc

# Remove stuff the live ISO doesn't need
rm -rf $CHROOT_PATH/usr/share/doc
rm -rf $CHROOT_PATH/usr/share/man

# Strip all binary and library files and delete all static libs
find $CHROOT_PATH -type f \( -perm -111 -o -name '*.so*' -o -name '*.ko' \) -exec file {} \; | grep 'ELF' | cut -d: -f1 | while read f; do echo "Stripping $f"; powerpc64-linux-gnu-strip --strip-unneeded "$f" || true; done
find $CHROOT_PATH/usr/lib64 -name '*.a' -delete

# Build an initramfs image to handle mounting squashfs root and setup overlayfs
mkdir -p $INITRAMFS_PATH/{dev,iso,lower,mnt,proc,run,sys,sysroot/{dev,proc,run,sys,tmp},tmp,usr/{bin,lib,lib64,sbin},upper/{upper,work}}
ln -s usr/bin $INITRAMFS_PATH/bin
ln -s usr/lib $INITRAMFS_PATH/lib
ln -s usr/lib64 $INITRAMFS_PATH/lib64
ln -s usr/sbin $INITRAMFS_PATH/sbin

# Copy kernel module(s) from our kernel build into initramfs and chroot directories
mkdir -p $INITRAMFS_PATH/lib/modules
cp -rf $(pwd)/kmods/lib/modules/$KVER $INITRAMFS_PATH/lib/modules/
rm $INITRAMFS_PATH/lib/modules/$KVER/build
cp -rf $(pwd)/kmods/lib/modules/$KVER $CHROOT_PATH/lib/modules/
rm $CHROOT_PATH/lib/modules/$KVER/build

# Copy in our custom minimal init script
cp -f $RESOURCES_PATH/init $INITRAMFS_PATH/

# Copy some bins and their dependent libs from our previously built ppc64 chroot directory
cp -f $CHROOT_PATH/usr/bin/mount $INITRAMFS_PATH/usr/bin/mount
cp -f $CHROOT_PATH/usr/bin/sleep $INITRAMFS_PATH/usr/bin/sleep
cp -f $CHROOT_PATH/usr/bin/echo $INITRAMFS_PATH/usr/bin/echo
cp -f $CHROOT_PATH/usr/bin/mkdir $INITRAMFS_PATH/usr/bin/mkdir
cp -f $CHROOT_PATH/usr/sbin/switch_root $INITRAMFS_PATH/usr/sbin/switch_root
cp -f $CHROOT_PATH/usr/bin/bash $INITRAMFS_PATH/usr/bin/bash
cp -f $CHROOT_PATH/lib64/libmount.so.1.1.0 $INITRAMFS_PATH/lib64/libmount.so.1.1.0
cp -f $CHROOT_PATH/lib64/libblkid.so.1.1.0 $INITRAMFS_PATH/lib64/libblkid.so.1.1.0
cp -f $CHROOT_PATH/lib64/libuuid.so.1.3.0 $INITRAMFS_PATH/lib64/libuuid.so.1.3.0
cp -f $CHROOT_PATH/lib64/librt-2.27.so $INITRAMFS_PATH/lib64/librt-2.27.so
cp -f $CHROOT_PATH/lib64/libselinux.so.1 $INITRAMFS_PATH/lib64/libselinux.so.1
cp -f $CHROOT_PATH/lib64/libc-2.27.so $INITRAMFS_PATH/lib64/libc-2.27.so
cp -f $CHROOT_PATH/lib64/ld-2.27.so $INITRAMFS_PATH/lib64/ld-2.27.so
cp -f $CHROOT_PATH/lib64/libpthread-2.27.so $INITRAMFS_PATH/lib64/libpthread-2.27.so
cp -f $CHROOT_PATH/lib64/libpcre2-8.so.0.7.0 $INITRAMFS_PATH/lib64/libpcre2-8.so.0.7.0
cp -f $CHROOT_PATH/lib64/libdl-2.27.so $INITRAMFS_PATH/lib64/libdl-2.27.so
cp -f $CHROOT_PATH/lib64/libtinfo.so.6.1 $INITRAMFS_PATH/lib64/libtinfo.so.6.1
ln -s bash $INITRAMFS_PATH/usr/bin/sh

# Create necessary library symlinks
ln -s libmount.so.1.1.0 $INITRAMFS_PATH/lib64/libmount.so.1
ln -s libblkid.so.1.1.0 $INITRAMFS_PATH/lib64/libblkid.so.1
ln -s libuuid.so.1.3.0 $INITRAMFS_PATH/lib64/libuuid.so.1
ln -s librt-2.27.so $INITRAMFS_PATH/lib64/librt.so.1
ln -s libc-2.27.so $INITRAMFS_PATH/lib64/libc.so.6
ln -s ld-2.27.so $INITRAMFS_PATH/lib64/ld64.so.1
ln -s libpthread-2.27.so $INITRAMFS_PATH/lib64/libpthread.so.0
ln -s libpcre2-8.so.0.7.0 $INITRAMFS_PATH/lib64/libpcre2-8.so.0
ln -s libdl-2.27.so $INITRAMFS_PATH/lib64/libdl.so.2
ln -s libtinfo.so.6.1 $INITRAMFS_PATH/lib64/libtinfo.so.6

# Create directory that will become our finished live ISO
mkdir -p $LIVE_ISO_PATH/{boot,etc,LiveOS}

# Compress initramfs and output to final live ISO directory
pushd $INITRAMFS_PATH
find . | cpio -H newc -o | gzip > $LIVE_ISO_PATH/boot/initramfs.img
popd

# Copy kernel and yaboot.conf files to final live ISO directories
cp -f $(pwd)/linux-$KVER/arch/powerpc/boot/zImage $LIVE_ISO_PATH/boot/vmlinuz
cp -f $RESOURCES_PATH/yaboot.conf $LIVE_ISO_PATH/etc/yaboot.conf

# Set root password to HACKTHEPLANET
chmod 600 $CHROOT_PATH/etc/shadow
sed -i 's|^root:[^:]*|root:$6$vLkcNQWDPD.b.sYD$IoVAZ/yNz6l/MSb5d1CfzBZqD.9FenbkFBD0PMc2op9yjX/QVlhw1L4yS3K9PITrnDjcKTLzLpe6cHIEG42FF1|' $CHROOT_PATH/etc/shadow
chmod 000 $CHROOT_PATH/etc/shadow

# Master ISO file from our live ISO directory
mksquashfs $CHROOT_PATH $LIVE_ISO_PATH/LiveOS/liveroot.img -comp lz4 -Xhc -b 128K -noappend
mkisofs -r -J -V PS3LIVE -o PS3LINUX_Live_ISO.iso $LIVE_ISO_PATH

# Remove directoies used during the build - keep $CHROOT_PATH if requested
rm -f $(pwd)/linux-$KVER.tar.xz
rm -rf $(pwd)/kmods $(pwd)/linux-$KVER $INITRAMFS_PATH $LIVE_ISO_PATH
if [ "$KEEP" -eq 0 ]; then
    rm -rf $CHROOT_PATH
fi

echo "Done."
echo "Live ISO image is PS3LINUX_Live_ISO.iso."
echo ""

exit 0

