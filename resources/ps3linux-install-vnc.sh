#!/bin/bash

DISP=:1
PORT=5901
RUNDIR=/run/ps3install
PW=HACKTHEPLANET

mkdir -p "$RUNDIR"

# Random per-boot password, shown only on the PS3's own console
#PW=$(tr -dc 'a-z0-9' </dev/urandom | head -c 8)
printf '%s\n' "$PW" | vncpasswd -f > "$RUNDIR/vncpasswd"
chmod 600 "$RUNDIR/vncpasswd"

Xvnc "$DISP" -geometry 800x600 -depth 16 -dpi 96 -rfbport "$PORT" -SecurityTypes VncAuth -rfbauth "$RUNDIR/vncpasswd" -nolisten tcp -extension GLX &
XVNC_PID=$!
trap 'kill $XVNC_PID 2>/dev/null' EXIT

# Wait for the X socket
until [ -S /tmp/.X11-unix/X1 ]; do
    kill -0 "$XVNC_PID" 2>/dev/null || { echo "Xvnc died" >&2; exit 1; }
    sleep 0.2
done

export DISPLAY="$DISP"
openbox &

IP=$(ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1 | head -n1)
echo ""
echo "GUI Installer ready."
echo "Access it remotely with a VNC client (like TigerVNC). Address is ${IP}:${PORT}"

python3 /usr/sbin/ps3linux-install-gui.py

