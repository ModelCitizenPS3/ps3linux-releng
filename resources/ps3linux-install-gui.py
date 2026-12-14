#!/usr/bin/python3

import os
import queue
import subprocess
import sys
import threading
import time
import re
import collections
import tkinter.font as tkfont
import tkinter as tk
from tkinter import messagebox, ttk
from functools import partial

UI_FONT_SIZE = 13
DISK = "/dev/ps3dd"
AUTO_SWAP_PART = 1
AUTO_ROOT_PART = 2
SWAP_SIZE = "2G"
DRY_RUN = "--dry-run" in sys.argv
OUR_SWAP = []
IMAGE_DIR = "/usr/share/ps3linux-install-gui"
CELL_IMAGE = os.path.join(IMAGE_DIR, "PlayStation-3-Cell-BE-CPU.gif")
BOOT_DEVICE = {
        "downgraded": "/dev/ps3da",
        "custom": "/dev/ps3dd",
}
TARGET = "/mnt/target"
RELEASEVER = "28"
LOG_PATH = "/tmp/ps3linux-install.log"
REBOOT_COMMAND = ["reboot"]
EXCLUDES = """
    plymouth audit grubby policycoreutils selinux-policy-targeted
    ppc64-utils initial-setup uboot-images-armv7 uboot-images-armv8
    uboot-tools plymouth-system-theme xorg-x11-drv-geode fedora-release
    generic-release
""".split()
PACKAGES = """
    basesystem bash coreutils curl dhcp-client dnf-yum e2fsprogs filesystem
    glibc hostname initscripts iproute iputils kbd less man-db ncurses
    openssh-server parted passwd procps-ng rootfiles rpm setup shadow-utils
    sudo systemd util-linux NetworkManager kernel kernel-core kernel-modules
    kernel-headers NetworkManager-wifi NetworkManager-tui wpa_supplicant
    linux-firmware iw rfkill ca-certificates wireless-tools chrony
    bash-completion nfs-utils vim terminus-fonts-console
""".split()
VIRTUAL_MOUNTS = [
    (["-t", "proc", "/proc"], "proc"),
    (["-t", "sysfs", "/sys"], "sys"),
    (["-o", "bind", "/dev"], "dev"),
    (["-o", "bind", "/dev/pts"], "dev/pts"),
    (["-t", "tmpfs", "tmpfs"], "run"),
    (["-t", "tmpfs", "tmpfs"], "tmp"),
]
SERVICE_ACTIONS = [
    ("set-default", "multi-user.target"),
    ("enable", "NetworkManager.service"),
    ("enable", "NetworkManager-dispatcher.service"),
    ("enable", "chronyd.service"),
    ("enable", "sshd.service"),
    ("disable", "NetworkManager-wait-online.service"),
    ("disable", "systemd-networkd.service"),
    ("disable", "systemd-networkd.socket"),
    ("disable", "firewalld.service"),
    ("disable", "sssd-secrets.socket"),
    ("disable", "sssd.service"),
    ("disable", "timedatex.service"),
    ("disable", "auditd.service"),
    ("disable", "dnf-makecache.timer"),
]
DOWNLOAD_RE = re.compile(r"^\((\d+)/(\d+)\):")
INSTALL_RE = re.compile(r"^\s*(?:Installing|Upgrading|Reinstalling)\s*:.*?(\d+)/(\d+)\s*$")


class CommandError(Exception):
    pass

def apply_fonts(size):
    """Set the size of every standard Tk font."""
    for name in ("TkDefaultFont", "TkTextFont", "TkMenuFont",
                 "TkHeadingFont", "TkCaptionFont", "TkTooltipFont",
                 "TkFixedFont"):
        tkfont.nametofont(name).configure(size=size)

def deactivate_installer_swap():
    for dev in list(OUR_SWAP):
        run(["swapoff", dev])
        OUR_SWAP.remove(dev)

def check_partitions_unused(numbers):
    deactivate_installer_swap()
    devices = [part_dev(n) for n in numbers]

    if not DRY_RUN:
        for dev in devices:
            if not os.path.exists(dev):
                raise CommandError("%s does not exist." % dev)

    in_use = set()
    for path in ("/proc/mounts", "/proc/swaps"):
        with open(path) as f:
            for line in f:
                fields = line.split()
                if fields:
                    in_use.add(fields[0])

    for dev in devices:
        if dev in in_use:
            raise CommandError("%s is mounted or in use as swap." % dev)

def format_swap(number):
    dev = part_dev(number)
    run(["mkswap", dev])
    run(["swapon", "-p", "50", dev])
    OUR_SWAP.append(dev)

def format_root(number):
    run(["mkfs.ext4", "-F", part_dev(number)])

def format_steps(root, swap):
    return [
        ("Checking that the partitions are not in use",
         partial(check_partitions_unused, [swap, root])),
        ("Creating swap space on %s" % part_dev(swap),
         partial(format_swap, swap)),
        ("Formatting %s as ext4" % part_dev(root),
         partial(format_root, root)),
    ]

def part_dev(number):
    return "%s%d" % (DISK, number)

def run(cmd, input_text=None):
    print("+", " ".join(cmd))
    if DRY_RUN:
        time.sleep(1)
        return ""
    extra = {}
    if input_text is None:
        extra["stdin"] = subprocess.DEVNULL
    else:
        extra["input"] = input_text

    result = subprocess.run(cmd,
                            stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT,
                            universal_newlines=True,
                            **extra)
    if result.returncode != 0:
        raise CommandError("%s failed (exit status %d):\n%s"
                           % (cmd[0], result.returncode, result.stdout))
    return result.stdout

def check_disk_unused():
    deactivate_installer_swap()
    if not DRY_RUN and not os.path.exists(DISK):
        raise CommandError("%s was not found." % DISK)
    for path in ("/proc/mounts", "/proc/swaps"):
        with open(path) as f:
            for line in f:
                fields = line.split()
                if fields and fields[0].startswith(DISK):
                    raise CommandError("%s is in use (see %s)."
                                       % (fields[0], path))

def create_partitions():
    run(["swapoff", "-a"])
    run(["wipefs", "--all", DISK])
    script = "label: dos\n,%s,S\n,,L\n" % SWAP_SIZE
    run(["sfdisk", DISK], input_text=script)

def wait_for_partitions():
    if DRY_RUN:
        time.sleep(1)
        return
    for attempt in range(50):
        if os.path.exists(part_dev(AUTO_SWAP_PART)) and os.path.exists(part_dev(AUTO_ROOT_PART)):
            return
        time.sleep(0.2)
    raise CommandError("The new partitions never appeared under /dev.")

def auto_partition_steps():
    return [
        ("Checking that %s is not in use" % DISK, check_disk_unused),
        ("Creating the partition table", create_partitions),
        ("Waiting for the new partitions", wait_for_partitions),
        ("Creating swap space on %s" % part_dev(AUTO_SWAP_PART),
         partial(format_swap, AUTO_SWAP_PART)),
        ("Formatting %s as ext4" % part_dev(AUTO_ROOT_PART),
         partial(format_root, AUTO_ROOT_PART)),
    ]

def blend(start, end, fraction):
    channels = [int(s + (e - s) * fraction) for s, e in zip(start, end)]
    return "#{:02x}{:02x}{:02x}".format(*channels)

def make_yaboot_conf(state):
    boot = BOOT_DEVICE[state["firmware"]]
    return "boot=%s\npartition=%d\n" % (boot, state["root_part"])

def finish_yaboot_conf(path, state):
    append = 'append="video=ps3fb:mode:1669 root=%s"' \
             % part_dev(state["root_part"])

    with open(path) as f:
        text = f.read()

    pattern = re.compile(r'^[ \t]*append=\s*""[ \t]*$', re.MULTILINE)

    new_text, count = pattern.subn(lambda match: "\t" + append, text)

    if count == 0:
        raise CommandError("No empty append= line in %s. Did the kernel "
                           "package's post-install script run?" % path)

    with open(path, "w") as f:
        f.write(new_text)

def join_lines(*items):
    """join_lines("a", "b") returns "a\\nb\\n". The *items parameter collects
    any number of positional arguments into a tuple."""
    return "\n".join(items) + "\n"

def target_path(relative):
    return os.path.join(TARGET, relative)

def write_file(relative, text, append=False):
    """Write text to a file inside the new system."""
    path = target_path(relative)
    print("+ write", path)
    if DRY_RUN:
        return
    with open(path, "a" if append else "w") as f:
        f.write(text)

def fake_dnf_output():
    """Used in --dry-run mode to imitate dnf. A function containing "yield"
    is a GENERATOR: it hands back one value at a time, pausing between
    them, a lot like a lazy Java Iterator."""
    total = 12
    for i in range(1, total + 1):
        yield "(%d/%d): fake-package-%d.ppc64.rpm  1.2 MB/s | 1.0 MB  00:01" \
              % (i, total, i)
    for i in range(1, total + 1):
        yield "  Installing       : fake-package-%d-1.fc28.ppc64   %d/%d" \
              % (i, i, total)

def run_streaming(cmd, on_line):
    """Like run(), but calls on_line(text) for each line as it is printed,
    instead of waiting until the command ends."""
    print("+", " ".join(cmd))
    if DRY_RUN:
        for line in fake_dnf_output():
            on_line(line)
            time.sleep(0.15)
        return

    # deque(maxlen=25) is a list that silently drops its oldest item when
    # full, so it always holds the last 25 lines. They go in the error message.
    tail = collections.deque(maxlen=25)

    # dnf is a Python program. Python buffers stdout in big blocks when it
    # is a pipe, so we would see nothing for minutes. PYTHONUNBUFFERED=1
    # turns that off. dict(a, KEY=value) copies dict a with one key added.
    env = dict(os.environ, PYTHONUNBUFFERED="1")

    with open(LOG_PATH, "a") as log:
        log.write("$ %s\n" % " ".join(cmd))
        proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT,
                                universal_newlines=True, env=env)
        # Iterating over the pipe yields one line at a time. With
        # universal_newlines a bare "\r" also ends a line, which is what
        # progress meters use.
        for line in proc.stdout:
            line = line.rstrip()
            log.write(line + "\n")
            log.flush()
            tail.append(line)
            on_line(line)
        proc.wait()

    if proc.returncode != 0:
        raise CommandError("%s failed (exit status %d):\n%s"
                           % (cmd[0], proc.returncode, "\n".join(tail)))


class Installation:
    """Everything done to the new system, one method per step. Contains no
    GUI code: it reports progress through two callbacks it is given."""

    def __init__(self, state, on_progress, on_detail):
        self.state = state
        self.on_progress = on_progress    # on_progress(fraction 0.0 - 1.0)
        self.on_detail = on_detail        # on_detail("text")
        self.mounted = []                 # what we mounted, oldest first

    def steps(self):
        """(description, weight, function) for each step, in order. Each
        function is a bound method: it remembers which object it belongs to."""
        return [
            ("Mounting the new root filesystem", 1, self.mount_target),
            ("Installing the base system", 10, self.install_base),
            ("Mounting virtual filesystems", 1, self.mount_virtual),
            ("Writing early configuration files", 1, self.write_early_config),
            ("Installing the kernel and packages", 70, self.install_packages),
            ("Finishing the bootloader configuration", 1,
             self.finish_bootloader),
            ("Writing system configuration", 2, self.write_late_config),
            ("Cleaning package caches", 2, self.clean_dnf),
            ("Configuring services", 4, self.configure_services),
            ("Setting the root password", 1, self.set_root_password),
            ("Unmounting the new system", 3, self.finish),
        ]

    # ----- mounting -----

    def mount(self, args, target):
        run(["mount"] + args + [target])     # list + list joins them
        self.mounted.append(target)

    def unmount_all(self, ignore_errors=False):
        # Newest first, so nested mounts (dev/pts inside dev) come off in
        # the right order. mounted[-1] is the last element.
        while self.mounted:
            target = self.mounted[-1]
            try:
                run(["umount", target])
            except CommandError:
                if not ignore_errors:
                    raise            # a bare "raise" re-raises the error
            self.mounted.pop()

    def mount_target(self):
        if not DRY_RUN:
            os.makedirs(TARGET, exist_ok=True)
        self.mount(["-t", "ext4", part_dev(self.state["root_part"])], TARGET)

    def mount_virtual(self):
        # Removing a stray /dev/null file keeps the bind mount clean,
        # as the shell script did.
        null = target_path("dev/null")
        if not DRY_RUN and os.path.exists(null):
            os.remove(null)
        for args, relative in VIRTUAL_MOUNTS:
            self.mount(args, target_path(relative))

    # ----- dnf -----

    def dnf(self, args):
        run_streaming(["dnf", "-y"] + args, self._on_dnf_line)

    def _on_dnf_line(self, line):
        self.on_detail(line)
        match = DOWNLOAD_RE.match(line)
        if match:
            done, total = int(match.group(1)), int(match.group(2))
            self.on_progress(0.3 * done / total)
            return
        match = INSTALL_RE.match(line)
        if match:
            done, total = int(match.group(1)), int(match.group(2))
            self.on_progress(0.3 + 0.7 * done / total)

    def install_base(self):
        self.on_detail("Building the dnf metadata cache. "
                       "This can take several minutes...")
        self.dnf(["--releasever=" + RELEASEVER,
                  "--exclude=" + ",".join(EXCLUDES),
                  "--installroot=" + TARGET,
                  "install", "filesystem", "ps3linux-release"])

    def install_packages(self):
        self.dnf(["--exclude=" + ",".join(EXCLUDES),
                  "--installroot=" + TARGET, "install"] + PACKAGES)

    def clean_dnf(self):
        run(["dnf", "--installroot=" + TARGET, "clean", "all"])

    # ----- configuration files -----

    def write_early_config(self):
        """Files that must exist BEFORE the kernel package is installed."""
        root = self.state["root_part"]
        swap = self.state["swap_part"]
        write_file("etc/fstab", join_lines(
            "%s / ext4 noatime 0 1" % part_dev(root),
            "%s none swap pri=1 0 0" % part_dev(swap),
            "spufs /spu spufs defaults 0 0"))
        write_file("etc/resolv.conf", join_lines("nameserver 8.8.8.8", "nameserver 8.8.4.4"))
        write_file("etc/yaboot.conf", make_yaboot_conf(self.state))

    def finish_bootloader(self):
        if DRY_RUN:
            print("+ finish_yaboot_conf (skipped in dry-run)")
            return
        finish_yaboot_conf(target_path("etc/yaboot.conf"), self.state)

    def write_late_config(self):
        write_file("etc/hostname", join_lines(self.state["hostname"]))

        write_file("root/.bashrc", join_lines(
            "",
            "alias ll='ls -lh --color=auto'",
            "alias lla='ls -lah --color=auto'",
            "",
            r"PS1='\[\e[01;31m\]\h\[\e[01;34m\] \w $\[\e[00m\] '",
            "EDITOR=vim",
            "export PS1 EDITOR"), append=True)

        write_file("etc/modules-load.d/ps3vram.conf", join_lines("ps3vram"))
        write_file("etc/udev/rules.d/10-ps3vram.rules", join_lines(
            'KERNEL=="ps3vram", ACTION=="add", '
            'RUN+="/sbin/mkswap /dev/ps3vram", '
            'RUN+="/sbin/swapon -p 2 /dev/ps3vram"'))

        write_file("etc/sysctl.d/98-ps3linux.conf", join_lines(
            "kernel.yama.ptrace_scope = 1",
            "vm.min_free_kbytes = 4096",
            "vm.watermark_scale_factor = 50",
            "vm.vfs_cache_pressure = 150",
            "net.core.rmem_max = 262144",
            "net.core.wmem_max=262144",
            "net.ipv4.tcp_rmem = 4096 65536 262144"))

        write_file("etc/X11/xorg.conf.d/99-ps3linux.conf", join_lines(
            'Section "ServerFlags"',
            '    Option          "Xinerama" "0"',
            '    Option          "OffTime" "0"',
            '    Option          "BlankTime" "0"',
            '    Option          "SuspendTime" "0"',
            '    Option          "StandbyTime" "0"',
            'EndSection'))

        write_file("etc/vconsole.conf", join_lines(
            'FONT="ter-124n"',
            'KEYMAP="us"'))

    def configure_services(self):
        for number, (verb, unit) in enumerate(SERVICE_ACTIONS, start=1):
            run(["chroot", TARGET, "/usr/bin/systemctl", verb, unit])
            self.on_progress(number / len(SERVICE_ACTIONS))

    def set_root_password(self):
        # The password travels on standard input, NOT in the command line,
        # so it cannot appear in the console echo, the process list or any log.
        run(["chroot", TARGET, "/usr/sbin/chpasswd"],
            input_text="root:%s\n" % self.state["root_password"])

    def finish(self):
        self.unmount_all()
        deactivate_installer_swap()


class ProgressDialog(tk.Toplevel):
    def __init__(self, parent, steps):
        super().__init__(parent)
        self.steps = steps
        self.success = False
        self.messages = queue.Queue()

        self.title("Preparing the drive")
        self.resizable(False, False)
        self.transient(parent)
        self.protocol("WM_DELETE_WINDOW", lambda: None)

        self.status = ttk.Label(self, text="Starting...", width=56)
        self.status.pack(padx=20, pady=(20, 8))
        self.bar = ttk.Progressbar(self, length=400, maximum=len(steps))
        self.bar.pack(padx=20, pady=(0, 20))

        self.error_label = ttk.Label(self, wraplength=400, justify="left")
        self.close_button = ttk.Button(self, text="Close", command=self.destroy)

        self.update_idletasks()
        x = parent.winfo_rootx() + (parent.winfo_width() - self.winfo_reqwidth()) // 2
        y = parent.winfo_rooty() + (parent.winfo_height() - self.winfo_reqheight()) // 2
        self.geometry("+%d+%d" % (x, y))

        self.wait_visibility()
        self.grab_set()

        threading.Thread(target=self._worker, daemon=True).start()
        self.after(100, self._poll)

    def _worker(self):
        try:
            for number, (description, function) in enumerate(self.steps, start=1):
                self.messages.put(("step", number, description))
                function()
            self.messages.put(("done",))
        except Exception as error:
            self.messages.put(("error", str(error)))

    def _poll(self):
        while True:
            try:
                message = self.messages.get_nowait()
            except queue.Empty:
                break
            kind = message[0]
            if kind == "step":
                _, number, description = message
                self.status.config(text="Step %d of %d: %s"
                                   % (number, len(self.steps), description))
                self.bar["value"] = number - 1
            elif kind == "done":
                self.success = True
                self.destroy()
                return
            elif kind == "error":
                self.status.config(text="The drive could not be prepared:")
                self.error_label.config(text=message[1][-600:])
                self.error_label.pack(padx=20, pady=(0, 10))
                self.close_button.pack(pady=(0, 20))
                self.protocol("WM_DELETE_WINDOW", self.destroy)
                return
        self.after(100, self._poll)


class Page(ttk.Frame):
    title=""
    next_label = "Next"

    def __init__(self, parent, state):
        super().__init__(parent)
        self.state = state
        self.on_change = None

    def is_complete(self):
        return True

    def notify_change(self):
        if self.on_change is not None:
            self.on_change()

    def on_show(self):
        pass

    def validate(self):
        return True

    def can_go_back(self):
        return True


class Banner(tk.Canvas):

    def __init__(self, parent, width=800, height=90, text="PS3 Linux"):
        super().__init__(parent, width=width, height=height, highlightthickness=0, bd=0)

        top = (96, 98, 104)
        bottom = (44, 45, 50)

        for row in range(height):
            color = blend(top, bottom, row / height)
            self.create_rectangle(0, row, width, row + 1, fill=color, outline="")

        circles = [
                (70, 30, 55, "#6b6d73"),
                (190, 75, 40, "#64666c"),
                (330, 20, 28, "#5f6167"),
                (460, 70, 45, "#5a5c62"),
        ]
        for cx, cy, r, color in circles:
            self.create_oval(cx - r, cy - r, cx + r, cy + r, fill=color, outline="")

        self.create_text(width - 30, height // 2, text=text, anchor="e", fill="white", font=("sans", 28, "bold"))


class RootPasswordPage(Page):
    title = "Root password"
    next_label = "Install"

    def __init__(self, parent, state):
        super().__init__(parent, state)

        ttk.Label(self, wraplength=700, justify="left",
                  text="The root account is used for administering the "
                       "system. Enter a password for the root user."
                  ).pack(anchor="w", padx=30, pady=(25, 12))

        form = ttk.Frame(self)
        form.pack(anchor="w", padx=30)
        self.password = tk.StringVar()
        self.confirm = tk.StringVar()

        ttk.Label(form, text="Root Password:").grid(
            row=0, column=0, sticky="w", pady=4)
        self.entry = ttk.Entry(form, textvariable=self.password,
                               show="*", width=30)
        self.entry.grid(row=0, column=1, padx=(8, 0), pady=4)

        ttk.Label(form, text="Confirm:").grid(
            row=1, column=0, sticky="w", pady=4)
        ttk.Entry(form, textvariable=self.confirm, show="*", width=30).grid(
            row=1, column=1, padx=(8, 0), pady=4)

        self.message = ttk.Label(self, text="")
        self.message.pack(anchor="w", padx=30, pady=(8, 0))

        for var in (self.password, self.confirm):
            var.trace_add("write", lambda *args: self._on_text_change())

    def _on_text_change(self):
        mismatch = self.confirm.get() != "" and \
                   self.confirm.get() != self.password.get()
        self.message.config(text="The passwords do not match." if mismatch
                            else "")
        self.notify_change()

    def on_show(self):
        self.entry.focus_set()

    def is_complete(self):
        pw = self.password.get()
        return pw != "" and pw == self.confirm.get()

    def validate(self):
        self.state["root_password"] = self.password.get()
        return True


class InstallPage(Page):
    title = "Installing"
    next_label = "Reboot"

    def __init__(self, parent, state):
        super().__init__(parent, state)
        # Declare every field here so the class's data is visible in one place.
        self.running = False
        self.succeeded = False
        self.started = 0.0
        self.messages = queue.Queue()      # worker thread -> GUI
        self.installation = None
        self._step_start = 0.0             # where the current step begins (0-1)
        self._step_share = 0.0             # how much of the bar it covers (0-1)

        center = ttk.Frame(self)
        center.pack(expand=True)

        self.status = ttk.Label(center, text="", width=50, anchor="center",
                                font=("sans", UI_FONT_SIZE + 2, "bold"))
        self.status.pack(pady=(0, 12))
        self.bar = ttk.Progressbar(center, length=640, maximum=100)
        self.bar.pack()
        self.detail = ttk.Label(center, text="", width=70, anchor="w",
                                foreground="#666666")
        self.detail.pack(pady=(8, 0))
        self.elapsed = ttk.Label(center, text="Elapsed: 0:00")
        self.elapsed.pack(pady=(4, 0))
        # Not packed until something goes wrong.
        self.error_label = ttk.Label(center, wraplength=700, justify="left",
                                     foreground="#a00000")

    # ----- Page interface -----

    def can_go_back(self):
        return not self.running and not self.succeeded

    def is_complete(self):
        return self.succeeded

    def on_show(self):
        if not self.running and not self.succeeded:
            self._start()

    def validate(self):
        """Called when the user presses Reboot."""
        try:
            run(REBOOT_COMMAND)
        except CommandError as error:
            messagebox.showerror("Reboot failed", str(error), parent=self)
            return False
        return True

    # ----- starting -----

    def _start(self):
        self.running = True
        self.state["install_started"] = True    # see PartitionPage.validate
        self.messages = queue.Queue()           # fresh queue for each attempt
        self.error_label.pack_forget()
        self.status.config(text="Starting...")
        self.detail.config(text="")
        self.bar["value"] = 0
        self.started = time.time()
        self.installation = Installation(self.state, self._inner_progress,
                                         self._detail)
        threading.Thread(target=self._worker, daemon=True).start()
        self.after(250, self._poll)
        self.notify_change()                    # Back and Next become ghosted

    # ----- runs in the BACKGROUND THREAD (never touch widgets here) -----

    def _inner_progress(self, fraction):
        overall = self._step_start + self._step_share * fraction
        self.messages.put(("progress", 100.0 * overall))

    def _detail(self, text):
        self.messages.put(("detail", text.strip()[:90]))

    def _worker(self):
        try:
            steps = self.installation.steps()
            # A generator expression: like a list comprehension, but it
            # feeds sum() one value at a time instead of building a list.
            total = sum(step[1] for step in steps)
            finished = 0
            for number, (description, weight, function) in enumerate(
                    steps, start=1):
                self.messages.put(("status", "Step %d of %d: %s"
                                   % (number, len(steps), description)))
                self._step_start = finished / total
                self._step_share = weight / total
                function()
                finished += weight
                self.messages.put(("progress", 100.0 * finished / total))
            self.messages.put(("done",))
        except Exception as error:
            # Release the mounts BEFORE telling the GUI, so they are free
            # by the time the user can press Back.
            self.installation.unmount_all(ignore_errors=True)
            self.messages.put(("error", str(error)))

    # ----- runs in the GUI THREAD -----

    def _poll(self):
        # dnf can print hundreds of lines a second, and every label update
        # must be redrawn and sent over VNC. So drain the queue, keep only
        # the NEWEST message of each kind (a later one overwrites an earlier
        # one in the dict), and update each widget once per poll.
        latest = {}
        while True:
            try:
                message = self.messages.get_nowait()
            except queue.Empty:
                break
            latest[message[0]] = message

        if "status" in latest:
            self.status.config(text=latest["status"][1])
        if "progress" in latest:
            self.bar["value"] = latest["progress"][1]
        if "detail" in latest:
            self.detail.config(text=latest["detail"][1])
        if "done" in latest:
            self._finish(True)
            return
        if "error" in latest:
            self._finish(False, latest["error"][1])
            return

        # divmod(125, 60) returns the tuple (2, 5): minutes and seconds,
        # which fits the two %d fields.
        minutes_seconds = divmod(int(time.time() - self.started), 60)
        self.elapsed.config(text="Elapsed: %d:%02d" % minutes_seconds)
        self.after(250, self._poll)

    def _finish(self, success, error_text=""):
        self.running = False
        self.succeeded = success
        if success:
            self.bar["value"] = 100
            self.status.config(text="Installation complete.")
            self.detail.config(text="PS3 Linux is installed. "
                                    "You may reboot your PlayStation 3.")
            # pop(key, None) removes the key and doesn't mind if it is absent.
            self.state.pop("root_password", None)
        else:
            self.status.config(text="The installation failed.")
            self.error_label.config(
                text="%s\n\nThe full log is in %s.\nPress Back to return to "
                     "an earlier page and try again." % (error_text[-600:],
                                                         LOG_PATH))
            self.error_label.pack(pady=(12, 0))
        self.notify_change()


class PartitionPage(Page):
    title = "Partitioning"

    MODE_CHOICES = [
            ("Auto-partition the whole device (/dev/ps3dd)", "auto"),
            ("Use existing partitions (/dev/ps3dd is already partitioned)", "existing"),
    ]

    def __init__(self, parent, state):
        super().__init__(parent, state)
        self.prepared_key = None

        ttk.Label(self, wraplength=700, justify="left",
                  text="Installation requires partitioning of your hard "
                  "drive. Choose how the installer should treat "
                  "/dev/ps3dd.").pack(anchor="w", padx=30, pady=(25, 10))

        self.mode = tk.StringVar(value="")

        for label, value in self.MODE_CHOICES:
            ttk.Radiobutton(self, text=label, value=value,
                            variable=self.mode,
                            command=self._on_mode_change).pack(
                                    anchor="w", padx=40, pady=3)

        self.details = ttk.LabelFrame(self, text="Existing partitions")

        self.root_num = tk.StringVar()
        self.swap_num = tk.StringVar()

        ttk.Label(self.details, text="Root partition number:").grid(
                row=0, column=0, sticky="w", padx=10, pady=(10, 4))
        ttk.Entry(self.details, textvariable=self.root_num, width=6).grid(
                row=0, column=1, sticky="w", pady=(10, 4))

        ttk.Label(self.details, text="Swap partition number:").grid(
                row=1, column=0, sticky="w", padx=10, pady=4)
        ttk.Entry(self.details, textvariable=self.swap_num, width=6).grid(
                row=1, column=1, sticky="w", pady=4)

        self.preview = ttk.Label(self.details, text="")
        self.preview.grid(row=2, column=0, columnspan=2, sticky="w",
                          padx=10, pady=(4, 10))

        for var in (self.root_num, self.swap_num):
            var.trace_add("write", lambda *args: self._on_text_change())

    @staticmethod
    def _parse(text):
        text = text.strip()
        if text.isdecimal() and int(text) > 0:
            return int(text)
        return None

    def _numbers(self):
        return (self._parse(self.root_num.get()),
                self._parse(self.swap_num.get()))

    def _on_mode_change(self):
        if self.mode.get() == "existing":
            self.details.pack(anchor="w", fill="x", padx=40, pady=(20, 0))
        else:
            self.details.pack_forget()
        self.notify_change()


    def _on_text_change(self):
        root, swap = self._numbers()
        if root is not None and swap is not None and root == swap:
            self.preview.config(text="Root and swap must be different "
                                "partitions.")
        else:
            root_text = "/dev/ps3dd%d" % root if root else "?"
            swap_text = "/dev/ps3dd%d" % swap if swap else "?"
            self.preview.config(text="Root: %s    Swap: %s"
                                % (root_text, swap_text))
        self.notify_change()

    def is_complete(self):
        mode = self.mode.get()
        if mode == "auto":
            return True
        if mode == "existing":
            root, swap = self._numbers()
            return root is not None and swap is not None and root != swap
        return False

    def validate(self):
        mode = self.mode.get()
        if mode == "auto":
            root, swap = AUTO_ROOT_PART, AUTO_SWAP_PART
        else:
            root, swap = self._numbers()

        key = (mode, root, swap)
        if key != self.prepared_key or self.state.get("install_started"):
            if not self._confirm_and_prepare(mode, root, swap):
                return False
            self.prepared_key = key
            self.state["install_started"] = False

        self.state["partition_mode"] = mode
        self.state["root_part"] = root
        self.state["swap_part"] = swap
        return True

    def _confirm_and_prepare(self, mode, root, swap):
        if mode == "auto":
            title = "Erase the drive?"
            warning = ("ALL DATA on %s will be permanently erased and "
                       "replaced with a swap partition and an ext4 root "
                       "partition.\n\nContinue?" % DISK)
            steps = auto_partition_steps()
        else:
            title = "Erase these partitions?"
            warning = ("ALL DATA on %s (root) and %s (swap) will be "
                       "permanently erased. The partitions will be "
                       "reformatted as ext4 and swap. Other partitions are "
                       "not touched.\n\nContinue?"
                       % (part_dev(root), part_dev(swap)))
            steps = format_steps(root, swap)

        if not messagebox.askyesno(title, warning, icon=messagebox.WARNING,
                                   default=messagebox.NO, parent=self):
            return False

        dialog = ProgressDialog(self.winfo_toplevel(), steps)
        self.wait_window(dialog)
        return dialog.success


class WelcomePage(Page):
    title = ""

    def __init__(self, parent, state):
        super().__init__(parent, state)

        center = ttk.Frame(self)
        center.pack(expand=True)

        self.cell_image = self._load_image(CELL_IMAGE)

        if self.cell_image is not None:
            ttk.Label(center, image=self.cell_image).pack()
        else:
            ttk.Label(center, text="[ Cell Broadband Engine ]").pack()

        ttk.Label(center, wraplength=520, justify="center",
                  text="Welcome to PS3 Linux.\n\n"
                  "This program will guide you through installing "
                  "PS3 Linux on your system.").pack(pady=(20, 0))

    @staticmethod
    def _load_image(path):
        """Return a PhotoImage for path, or None if it can't be loaded."""
        try:
            return tk.PhotoImage(file=path)
        except tk.TclError:
            return None


class NetworkPage(Page):
    title = "Network"

    FIRMWARE_CHOICES = [
            ("Downgraded", "downgraded"),
            ("Custom Firmware", "custom"),
    ]

    def __init__(self, parent, state):
        super().__init__(parent, state)

        intro = ttk.Frame(self)
        intro.pack(anchor="w", padx=30, pady=(25, 0))

        icon = tk.Canvas(intro, width=48, height=48, highlightthickness=0)
        icon.create_rectangle(6, 6, 42, 30, fill="#8a8d93", outline="#333333")
        icon.create_rectangle(10, 10, 38, 26, fill="#3d6fa5", outline="")
        icon.create_rectangle(20, 30, 28, 36, fill="#8a8d93", outline="")
        icon.create_rectangle(14, 36, 34, 40, fill="#8a8d93", outline="#333333")
        icon.pack(side="left")

        ttk.Label(intro, wraplength=340, justify="left",
                  text="Please name this computer. The hostname identifies "
                  "the computer on a network.").pack(side="left",
                                                     padx=(12, 0))

        row = ttk.Frame(self)
        row.pack(anchor="w", padx=30, pady=(12, 0))
        ttk.Label(row, text="Hostname:").pack(side="left")
        self.hostname = tk.StringVar(value="localhost")
        self.entry = ttk.Entry(row, textvariable=self.hostname, width=32)
        self.entry.pack(side="left", padx=(8, 0))

        box = ttk.LabelFrame(self, text="PS3 firmware")
        box.pack(anchor="w", fill="x", padx=30, pady=(30, 0))

        ttk.Label(box, text="Which firmware is this PS3 running?").pack(
                anchor="w", padx=10, pady=(8, 4))

        self.firmware = tk.StringVar(value="")

        for label, value in self.FIRMWARE_CHOICES:
            ttk.Radiobutton(box, text=label, value=value,
                            variable=self.firmware,
                            command=self.notify_change).pack(
                                    anchor="w", padx=20, pady=3)

    def on_show(self):
        self.entry.focus_set()
        self.entry.select_range(0, tk.END)

    def is_complete(self):
        return bool(self.firmware.get())

    def validate(self):
        name = self.hostname.get().strip() or "localhost"
        self.state["hostname"] = name
        self.state["firmware"] = self.firmware.get()
        return True


class Installer(tk.Tk):
    PAGES = [WelcomePage, NetworkPage, PartitionPage, RootPasswordPage, InstallPage]

    def __init__(self):
        super().__init__(className="ps3installer")
        apply_fonts(UI_FONT_SIZE)
        self.geometry("800x600")
        self.resizable(False, False)
        self.state = {}

        Banner(self).pack(fill="x")

        self.body = ttk.Frame(self)
        self.body.pack(fill="both", expand=True)

        bar = ttk.Frame(self)
        bar.pack(fill="x", padx=10, pady=10)
        self.back = ttk.Button(bar, text="Back", command=self.go_back)
        self.back.pack(side="left")
        self.next = ttk.Button(bar, text="Next", command=self.go_next)
        self.next.pack(side="right")

        self.pages = [P(self.body, self.state) for P in self.PAGES]
        for page in self.pages:
            page.on_change = self.update_buttons
        self.index = 0
        self.show(0)

    def update_buttons(self):
        page = self.pages[self.index]
        can_back = self.index > 0 and page.can_go_back()
        self.back.state(["!disabled"] if can_back else ["disabled"])
        self.next.state(["!disabled"] if page.is_complete() else ["disabled"])

    def show(self, i):
        for p in self.pages:
            p.pack_forget()
        self.index = i
        page = self.pages[i]
        page.pack(fill="both", expand=True)
        self.back.state(["!disabled"] if i > 0 else ["disabled"])
        self.next.config(text=page.next_label)
        self.update_buttons()
        page.on_show()

    def go_next(self):
        if not self.pages[self.index].validate():
            return
        if self.index < len(self.pages) - 1:
            self.show(self.index + 1)
        else:
            self.destroy()

    def go_back(self):
        self.show(self.index - 1)


if __name__ == "__main__":
    Installer().mainloop()

