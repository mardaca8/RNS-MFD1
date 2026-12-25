#!/bin/bash
# RNS-MFD1 wireless Android Auto installer for Raspberry Pi 3B+ (Raspberry Pi OS Lite trixie)
#
#   git clone https://github.com/maltsevvv/repository.git
#   sudo bash repository/androidauto/install.sh
#
# Builds opencardev/aasdk + opencardev/openauto on the Pi (takes 1-3 hours on a 3B+).

user="$SUDO_USER"
SRC="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$SRC")"
BUILD=/opt/openauto-build

# Versions this setup was written against
AASDK_REF=9bf6adf933665dee26532201719fac14a047ccf1
OPENAUTO_REF=4cc739b813622739b09352655581072fc4d39280

# Settings (no questions asked). Override one for a single run, e.g.
#   sudo VIDEO=jack WIFI_BAND=2.4 bash androidauto/install.sh
CAN_OSC=${CAN_OSC:-8000000}   # MCP2515 crystal in Hz: 8000000 or 16000000
VIDEO=${VIDEO:-hdmi}          # hdmi (HDMI-VGA adapter) or jack (composite from the 3.5 mm jack)
COUNTRY=${COUNTRY:-LT}        # Wi-Fi country code
WIFI_BAND=${WIFI_BAND:-5}     # hotspot band: 5 or 2.4 (some phones refuse wireless Android Auto on 2.4)
MIC=${MIC:-phone}             # voice input and calls: phone (its own microphone) or pi (USB microphone)
REBUILD=${REBUILD:-auto}      # openauto: auto (only when versions or patches changed), yes, no
READONLY=${READONLY:-yes}     # read-only SD card after the next reboot (safe to cut power): yes or no

# Function for green text output
green() {
    printf "\033[32m%s\033[0m\n" "$1"
}
# Function for red text output
red() {
    printf "\033[31m%s\033[0m\n" "$1"
}

if [ -z "$SUDO_USER" ]; then
    red "Error: The script must be run with sudo. Example: sudo bash androidauto/install.sh"
    exit 1
fi

if [ -e /boot/firmware/config.txt ]; then
    CONFIG=/boot/firmware/config.txt
    CMDLINE=/boot/firmware/cmdline.txt
else
    CONFIG=/boot/config.txt
    CMDLINE=/boot/cmdline.txt
fi

check_system() {
    . /etc/os-release
    green "OS: $PRETTY_NAME"
    if [ "$VERSION_CODENAME" != "trixie" ]; then
        red "     Raspberry Pi OS Lite trixie is required (aasdk only supports trixie). ❌"
        exit 1
    fi
    if grep -q 'overlayroot=tmpfs' /proc/cmdline; then
        red "     The SD card is read-only now: everything this installer changes would be lost at power-off. ❌"
        red "     First run: sudo rns-rw   then: sudo reboot   then run the installer again."
        exit 1
    fi
    MODEL=$(tr -d '\0' < /proc/device-tree/model)
    green "$MODEL"
    echo "$MODEL" | grep -q "Raspberry Pi 3 Model B Plus" || red "     Made for Raspberry Pi 3B+ (needs its 5 GHz Wi-Fi). Continuing anyway. ⚠️"
}

rpi_backup() {
    echo "Create backup config.txt / cmdline.txt"
    [ -e $CONFIG.backup ] || cp $CONFIG $CONFIG.backup
    [ -e $CMDLINE.backup ] || cp $CMDLINE $CMDLINE.backup
    green "     Backups: $CONFIG.backup $CMDLINE.backup ✅"
}

install_packages() {
    echo "Installing packages..."
    # "/" is mounted as /dev/root, so the initramfs build with MODULES=dep fails ("failed to determine
    # device for /") and every apt run after it fails too. SD card and ext4 are built into the Pi
    # kernel; the overlayroot hook (rpi_readonly) adds the overlay module itself.
    mkdir -p /etc/initramfs-tools/conf.d
    echo "MODULES=list" > /etc/initramfs-tools/conf.d/rns-modules
    apt-get update
    apt-get install -y \
        python3-can python3-evdev can-utils alsa-utils pulseaudio pulseaudio-utils bluez bluez-firmware bluez-tools bluez-alsa-utils pi-bluetooth hostapd rfkill \
        gstreamer1.0-plugins-base gstreamer1.0-alsa gstreamer1.0-tools gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-libav \
        build-essential cmake ninja-build pkg-config git file dpkg-dev fakeroot \
        libboost-all-dev libprotobuf-dev protobuf-compiler libusb-1.0-0-dev libssl-dev libabsl-dev \
        libblkid-dev libgps-dev libtag1-dev librtaudio-dev \
        qtbase5-dev qtmultimedia5-dev qttools5-dev qttools5-dev-tools qtconnectivity5-dev \
        libqt5multimedia5-plugins libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
        || { red "     Package installation failed. ❌"; exit 1; }
    green "     Packages installed. ✅"
}

# 1 GB RAM is not enough to compile openauto
swap_on() {
    if [ ! -f /var/openauto-build.swap ]; then
        fallocate -l 2G /var/openauto-build.swap
        chmod 600 /var/openauto-build.swap
        mkswap /var/openauto-build.swap > /dev/null
    fi
    swapon /var/openauto-build.swap 2> /dev/null
}

swap_off() {
    swapoff /var/openauto-build.swap 2> /dev/null
    rm -f /var/openauto-build.swap
}

checkout() {
    # $1 = repo, $2 = dir, $3 = commit
    if [ ! -d "$2/.git" ]; then
        git clone "https://github.com/$1.git" "$2" || { red "     Clone of $1 failed. ❌"; exit 1; }
    fi
    git -C "$2" reset -q --hard  # drop a previously applied patch
    git -C "$2" fetch -q origin
    git -C "$2" checkout -q "$3" || { red "     Checkout $3 failed. ❌"; exit 1; }
}

# Low-latency video: openauto's QMediaPlayer output lagged ~30 s and used ~175 % CPU on a 3B+
apply_openauto_patch() {
    cp -r "$SRC/openauto-patch/include" "$SRC/openauto-patch/src" $BUILD/openauto/
    cat "$SRC/openauto-patch/CMakeLists.rns.txt" >> $BUILD/openauto/CMakeLists.txt
    # No openauto/crankshaft menu: black splash (or /etc/openauto/splash.png) until Android Auto starts
    git -C $BUILD/openauto apply "$SRC/openauto-patch/autoapp-splash.patch" || { red "     autoapp splash patch failed. ❌"; exit 1; }
    # The phone lists the car as "RNS-MFD" instead of "Crankshaft"; left-hand drive (side bar on the left)
    git -C $BUILD/openauto apply "$SRC/openauto-patch/vehicle-name.patch" || { red "     vehicle name patch failed. ❌"; exit 1; }
    # Silence instead of the last bit of music on repeat while the phone sends no audio (voice assistant)
    git -C $BUILD/openauto apply "$SRC/openauto-patch/audio-silence.patch" || { red "     audio silence patch failed. ❌"; exit 1; }
    # RNS_MIC=phone (set by configure_openauto): voice input uses the phone's own microphone
    git -C $BUILD/openauto apply "$SRC/openauto-patch/phone-mic.patch" || { red "     phone microphone patch failed. ❌"; exit 1; }
    # media-status.patch (phone's "now playing" for the cluster) must NOT be applied: with that
    # service announced the phone sent no video at all (black screen, 2026-11-28)
    green "     openauto patches applied (low-latency video, splash, vehicle name, left-hand drive, audio silence, phone microphone). ✅"
}

# Fingerprint of what the openauto build depends on: pinned versions + every patch file
build_stamp() {
    { echo "$AASDK_REF $OPENAUTO_REF"; find "$SRC/openauto-patch" -type f | LC_ALL=C sort | xargs sha256sum | cut -d' ' -f1; } | sha256sum | cut -d' ' -f1
}

build_openauto() {
    STAMP_FILE=$BUILD/.rns-build-stamp
    if command -v autoapp > /dev/null && command -v btservice > /dev/null; then
        if [ "$REBUILD" = no ]; then
            # Keep the installed build and mark it as current (e.g. it was built before stamps existed)
            build_stamp > $STAMP_FILE
            green "     openauto rebuild skipped (REBUILD=no), installed build marked as current. ✅"
            return
        fi
        if [ "$REBUILD" = auto ] && [ "$(cat $STAMP_FILE 2> /dev/null)" = "$(build_stamp)" ]; then
            green "     openauto is up to date, no rebuild. ✅"
            return
        fi
    fi
    green "Building aasdk + openauto. This takes 1-3 hours on a Pi 3B+. ☕"
    mkdir -p $BUILD
    swap_on
    # nproc (used by the build scripts) honours OMP_NUM_THREADS; 2 jobs fit in RAM+swap
    export OMP_NUM_THREADS=2 JOBS=2

    if ! ldconfig -p | grep -q libaasdk; then
        checkout opencardev/aasdk $BUILD/aasdk $AASDK_REF
        (cd $BUILD/aasdk && bash build.sh release package install) || { red "     aasdk build failed. ❌"; swap_off; exit 1; }
        find $BUILD/aasdk -maxdepth 3 -name "*.deb" -newer $BUILD/aasdk/CMakeLists.txt -exec apt-get install -y --allow-downgrades {} +
        ldconfig
    fi

    checkout opencardev/openauto $BUILD/openauto $OPENAUTO_REF
    apply_openauto_patch
    # Only the new package: the build script copies every .deb it finds, old ones too
    rm -rf $BUILD/debs $BUILD/openauto/build-release/*.deb
    (cd $BUILD/openauto && bash build.sh release --package --output-dir $BUILD/debs) || { red "     openauto build failed. ❌"; swap_off; exit 1; }
    # The version is just the date + commit: without --reinstall apt skips a second build of the same day
    apt-get install -y --reinstall --allow-downgrades $BUILD/debs/*.deb || { red "     openauto package install failed. ❌"; swap_off; exit 1; }
    swap_off
    build_stamp > $BUILD/.rns-build-stamp

    # Fall back to the source tree's units if the package did not ship them
    for unit in openauto.service openauto-btservice.service; do
        if [ ! -e /lib/systemd/system/$unit ] && [ ! -e /etc/systemd/system/$unit ]; then
            cp $BUILD/openauto/packaging/systemd/$unit /etc/systemd/system/
        fi
    done
    green "     openauto installed. ✅"
}

rpi_add_can0() {
    echo "Adding MCP2515 can0 ($1 Hz crystal)"
    sed -i '/dtoverlay=mcp2515-can0/d' "$CONFIG"
    sed -i '/dtoverlay=spi-bcm2835/d' "$CONFIG"
    sed -i 's/^#\?dtparam=spi=on/dtparam=spi=on/' "$CONFIG"
    grep -q '^dtparam=spi=on' "$CONFIG" || echo "dtparam=spi=on" >> "$CONFIG"
    echo "dtoverlay=mcp2515-can0,oscillator=$1,interrupt=25" >> "$CONFIG"
    echo "dtoverlay=spi-bcm2835" >> "$CONFIG"

    # VAG infotainment CAN = 100 kbit
    cat > /etc/systemd/network/80-can.network << EOF
[Match]
Name=can0

[CAN]
BitRate=100000
EOF
    systemctl enable systemd-networkd
    green "     can0 @ 100 kbit configured. ✅"
}

rpi_vga() {
    # rpi480i27.bin: 480i as HDMI sends it (VIC 6, each pixel twice = 27 MHz). The MFD gets the
    # same 15.7 kHz timing, but HDMI-VGA adapters don't lock on the 13.5 MHz of rpi480i.bin.
    cp "$REPO/driver/rpi480i.bin" "$REPO/driver/rpi480i27.bin" "$REPO/driver/rpi240p.bin" /usr/lib/firmware/
    if ! grep -q "hdmi_vga_for_rns" "$CONFIG"; then
        echo " " >> "$CONFIG"
        echo "# hdmi_vga_for_rns" >> "$CONFIG"
        echo "hdmi_ignore_edid=0xa5000080" >> "$CONFIG"
        echo "hdmi_force_hotplug=1" >> "$CONFIG"
        echo "hdmi_group=2" >> "$CONFIG"
        echo "hdmi_mode=87" >> "$CONFIG"
        echo "hdmi_timings=640 0 16 88 64 480 0 6 5 13 0 0 0 60 1 12700000 1" >> "$CONFIG"
        sed -i '/enable_tvout/d' $CONFIG
        sed -i -r 's/(.+),composite/\1/' $CONFIG
    fi
    sed -i -e 's/video=HDMI-A-1:NTSC,/video=HDMI-A-1:720x480@60i,/' -e 's/HDMI-A-1:rpi480i\.bin/HDMI-A-1:rpi480i27.bin/' "$CMDLINE"
    if ! grep -q 'video=HDMI-A-1:720x480@60i' "$CMDLINE"; then
        sed -i 's/^/video=HDMI-A-1:720x480@60i,margin_left=44,margin_right=3,margin_top=5,margin_bottom=10 /' "$CMDLINE"
        sed -i 's/$/ drm.edid_firmware=HDMI-A-1:rpi480i27.bin/' "$CMDLINE"
    fi
    # No HDMI audio card, so the 3.5 mm jack is the only sound card
    sed -i 's/^dtoverlay=vc4-kms-v3d.*/dtoverlay=vc4-kms-v3d,noaudio/' $CONFIG
    green "     HDMI-VGA (RGB) video output configured. ✅"
}

rpi_composite() {
    # Pi 3B+ 3.5 mm jack is TRRS: audio L/R + composite video on one plug
    grep -q 'Composite-1' $CMDLINE || sed -i "s/^/video=Composite-1:720x480@60ie /" $CMDLINE
    grep -q 'vc4.tv_norm=' $CMDLINE || sed -i "s/$/ vc4.tv_norm=NTSC/" $CMDLINE
    sed -i 's/^#\?dtoverlay=vc4-kms-v3d.*/dtoverlay=vc4-kms-v3d,composite/' $CONFIG
    grep -q 'enable_tvout' $CONFIG || sed -i '/dtoverlay=vc4-kms-v3d/a\enable_tvout=1' $CONFIG
    sed -i '/hdmi_/d' $CONFIG
    green "     Composite video output (3.5 mm jack) configured. ✅"
}

rpi_audio_jack() {
    sed -i 's/^#\?dtparam=audio=on/dtparam=audio=on/' $CONFIG
    grep -q '^dtparam=audio=on' $CONFIG || echo "dtparam=audio=on" >> $CONFIG
    sed -i "/.*hifiberry-dac.*/d" $CONFIG
    # The firmware adds dither noise to the PWM jack output, audible as hiss in silence at high volume
    grep -q '^disable_audio_dither=1' $CONFIG || echo "disable_audio_dither=1" >> $CONFIG
    # Straight to the jack: bcm2835 has 8 hardware subdevices, so media + navigation + calls
    # can play together without dmix (dmix stalls on bcm2835)
    cat > /etc/asound.conf << 'EOF'
pcm.!default {
    type plug
    slave.pcm "hw:Headphones"
    # listed by name hints, so Qt picks it instead of the first card (e.g. HDMI)
    hint {
        show on
        description "3.5 mm jack"
    }
}
ctl.!default {
    type hw
    card Headphones
}
EOF
    # openauto's RtAudio output uses PulseAudio. Run one system-wide server that only
    # knows the jack (Qt's own audio output never opened the card here).
    systemctl --global disable pulseaudio.service pulseaudio.socket 2> /dev/null
    cat > /etc/pulse/system.pa << 'EOF'
load-module module-alsa-sink device=hw:Headphones sink_name=jack tsched=0 rate=48000
load-module module-native-protocol-unix auth-anonymous=1
set-default-sink jack
EOF
    cat > /etc/systemd/system/pulseaudio-system.service << 'EOF'
[Unit]
Description=PulseAudio system server (3.5 mm jack)
After=sound.target

[Service]
ExecStart=/usr/bin/pulseaudio --system --disallow-exit --log-target=journal
Restart=always

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable pulseaudio-system.service
    green "     Analog 3.5 mm audio output configured. ✅"
}

# The phone joins this hotspot for wireless Android Auto.
# openauto's btservice reads ssid / wpa_passphrase from /etc/hostapd/hostapd.conf
wifi_hotspot() {
    # Pi 3B+ is dual band. 5 GHz channel 36 (no radar/DFS wait) is what wireless Android Auto prefers.
    if [ "$WIFI_BAND" != 2.4 ]; then
        BAND="hw_mode=a\nchannel=36\nieee80211n=1\nieee80211ac=1"
    else
        BAND="hw_mode=g\nchannel=6\nieee80211n=1"
    fi
    if grep -q '^wpa_passphrase=' /etc/hostapd/hostapd.conf 2> /dev/null; then
        PASS=$(grep '^wpa_passphrase=' /etc/hostapd/hostapd.conf | cut -d= -f2)
    else
        PASS=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 16)
    fi
    cat > /etc/hostapd/hostapd.conf << EOF
interface=wlan0
driver=nl80211
ssid=RNS-AndroidAuto
country_code=$COUNTRY
$(echo -e "$BAND")
wmm_enabled=1
auth_algs=1
wpa=2
wpa_key_mgmt=WPA-PSK
rsn_pairwise=CCMP
wpa_passphrase=$PASS
EOF
    # wlan0 belongs to hostapd, not NetworkManager
    mkdir -p /etc/NetworkManager/conf.d
    cat > /etc/NetworkManager/conf.d/99-rns-hotspot.conf << 'EOF'
[keyfile]
unmanaged-devices=interface-name:wlan0
EOF
    # Static address + DHCP for the phone from systemd-networkd
    cat > /etc/systemd/network/90-wlan0-hotspot.network << 'EOF'
[Match]
Name=wlan0

[Network]
Address=10.0.0.1/24
DHCPServer=yes

[DHCPServer]
PoolOffset=10
PoolSize=20
EmitDNS=no
EOF
    # 5 GHz channels stay disabled until the kernel knows the country
    sed -i 's/ \?cfg80211.ieee80211_regdom=[A-Z]*//' $CMDLINE
    sed -i "s/$/ cfg80211.ieee80211_regdom=$COUNTRY/" $CMDLINE
    rfkill unblock wlan
    systemctl unmask hostapd
    systemctl enable hostapd systemd-networkd
    green "     Hotspot RNS-AndroidAuto on wlan0 (10.0.0.1) configured. ✅"
}

# Pi 3B+ Bluetooth sits on the UART and only appears as hci0 once hciuart attached it.
# btservice gives up if it starts before that, so make it wait for the adapter.
configure_bluetooth() {
    sed -i '/^dtoverlay=\(pi3-\)\?disable-bt/d' $CONFIG
    sed -i 's/^#\?AutoEnable=.*/AutoEnable=true/' /etc/bluetooth/main.conf
    grep -q '^AutoEnable=' /etc/bluetooth/main.conf || sed -i '/^\[Policy\]/a AutoEnable=true' /etc/bluetooth/main.conf
    sed -i 's/^#\? \?DiscoverableTimeout *=.*/DiscoverableTimeout = 0/' /etc/bluetooth/main.conf
    sed -i 's/^#\? \?AlwaysPairable *=.*/AlwaysPairable = true/' /etc/bluetooth/main.conf
    sed -i 's/^#\? \?JustWorksRepairing *=.*/JustWorksRepairing = always/' /etc/bluetooth/main.conf
    # Classic Bluetooth only (else BlueZ may try LE), and look like car audio to the phone
    sed -i 's/^#\? \?ControllerMode *=.*/ControllerMode = bredr/' /etc/bluetooth/main.conf
    sed -i 's/^#\? \?Class *=.*/Class = 0x200408/' /etc/bluetooth/main.conf
    grep -q '^Class' /etc/bluetooth/main.conf || sed -i '/^\[General\]/a Class = 0x200408' /etc/bluetooth/main.conf
    # Name the phone shows (not the hostname). BlueZ's hostname plugin prefers PRETTY_HOSTNAME over
    # main.conf, and a stored adapter alias beats both, so rns-bt-ready also sets the alias.
    sed -i 's/^#\? \?Name *=.*/Name = RNS-MFD/' /etc/bluetooth/main.conf
    grep -q '^Name' /etc/bluetooth/main.conf || sed -i '/^\[General\]/a Name = RNS-MFD' /etc/bluetooth/main.conf
    touch /etc/machine-info
    sed -i '/^PRETTY_HOSTNAME=/d' /etc/machine-info
    echo 'PRETTY_HOSTNAME=RNS-MFD' >> /etc/machine-info

    # The phone only starts wireless Android Auto after a hands-free connection
    # (also carries call audio). bluez-alsa provides HFP/HSP; no A2DP, media goes via Android Auto.
    mkdir -p /etc/systemd/system/bluealsa.service.d
    printf '[Service]\nExecStart=\nExecStart=/usr/bin/bluealsa -S -p hfp-hf -p hsp-hs\n' > /etc/systemd/system/bluealsa.service.d/rns.conf
    systemctl disable bluealsa-aplay.service 2> /dev/null
    # Qt plays to the first ALSA device in the name-hint list; bluealsa's PCM would come
    # before "default" and swallow Android Auto audio
    rm -f /etc/alsa/conf.d/20-bluealsa.conf
    rfkill unblock bluetooth

    cat > /usr/local/bin/rns-bt-ready << 'EOF'
#!/bin/sh
# Wait for hci0, unblock and power it, store its address in openauto.ini
rfkill unblock bluetooth
for i in $(seq 30); do
    [ -e /sys/class/bluetooth/hci0 ] && break
    sleep 1
done
[ -e /sys/class/bluetooth/hci0 ] || { echo "no Bluetooth adapter (hci0)"; exit 1; }
bluetoothctl power on
bluetoothctl system-alias RNS-MFD
BT_ADDR=$(hciconfig hci0 2> /dev/null | awk '/BD Address/ {print $3}')
[ -z "$BT_ADDR" ] && BT_ADDR=$(bluetoothctl list | awk '/Controller/ {print $2; exit}')
[ -n "$BT_ADDR" ] && sed -i "s/^AdapterAddress=.*/AdapterAddress=$BT_ADDR/" /etc/openauto/openauto.ini
exit 0
EOF
    chmod +x /usr/local/bin/rns-bt-ready

    mkdir -p /etc/systemd/system/openauto-btservice.service.d
    cat > /etc/systemd/system/openauto-btservice.service.d/rns.conf << 'EOF'
[Unit]
Wants=bluetooth.service hciuart.service
After=bluetooth.service hciuart.service

[Service]
WorkingDirectory=/etc/openauto
ExecStartPre=/usr/local/bin/rns-bt-ready
Restart=always
EOF
    # btservice registers no pairing agent, so without one BlueZ rejects the
    # phone's passkey ("incorrect PIN"). NoInputNoOutput = accept without a PIN.
    cat > /etc/systemd/system/rns-bt-agent.service << 'EOF'
[Unit]
Description=Bluetooth pairing agent (accept phone without PIN)
Requires=bluetooth.service
After=bluetooth.service openauto-btservice.service

[Service]
ExecStartPre=/usr/local/bin/rns-bt-ready
ExecStartPre=/usr/bin/bluetoothctl pairable on
ExecStartPre=/usr/bin/bluetoothctl discoverable on
ExecStart=/usr/bin/bt-agent --capability=NoInputNoOutput
Restart=always
RestartSec=5
KillSignal=SIGUSR1

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    install -m 755 "$SRC/rns-bt-reconnect" /usr/local/bin/rns-bt-reconnect
    cp "$SRC/rns-bt-reconnect.service" /etc/systemd/system/rns-bt-reconnect.service
    systemctl daemon-reload
    systemctl enable bluealsa.service rns-bt-agent.service rns-bt-reconnect.service
    # Calls: refuse the call audio link, so the phone uses its own microphone and speaker
    install -m 755 "$SRC/rns-phone-mic" /usr/local/bin/rns-phone-mic
    cp "$SRC/rns-phone-mic.service" /etc/systemd/system/rns-phone-mic.service
    systemctl daemon-reload
    if [ "$MIC" = phone ]; then
        systemctl enable rns-phone-mic.service
    else
        systemctl disable rns-phone-mic.service 2> /dev/null
    fi
    green "     Bluetooth (hciuart, wait for hci0, pairing agent, always discoverable) configured. ✅"
}

configure_openauto() {
    mkdir -p /etc/openauto
    if [ ! -f /etc/openauto/openauto.ini ]; then
        cp "$SRC/openauto.ini" /etc/openauto/openauto.ini
    fi
    BT_ADDR=$(bluetoothctl list 2> /dev/null | awk '/Controller/ {print $2; exit}')
    [ -n "$BT_ADDR" ] && sed -i "s/^AdapterAddress=.*/AdapterAddress=$BT_ADDR/" /etc/openauto/openauto.ini
    # Loading screen shown by the splash patch (autoapp.cpp) until Android Auto starts
    cp "$SRC/splash.png" /etc/openauto/splash.png

    # rnsaa (Type=simple) counts as started before Python has created its virtual keyboard. If
    # openauto opened the input devices first, the MFD buttons did nothing on some boots.
    cat > /usr/local/bin/rns-wait-keys << 'EOF'
#!/bin/sh
# Wait (max 15 s) for rnsaa's virtual keyboard, so openauto finds it at start
for i in $(seq 30); do
    grep -q rns-mfd-keys /proc/bus/input/devices && exit 0
    sleep 0.5
done
echo "rns-mfd-keys not found, starting openauto without MFD buttons"
EOF
    chmod +x /usr/local/bin/rns-wait-keys

    # openauto reads openauto.ini from its working directory
    mkdir -p /etc/systemd/system/openauto.service.d
    cat > /etc/systemd/system/openauto.service.d/rns.conf << 'EOF'
[Unit]
After=rnsaa.service hostapd.service pulseaudio-system.service

[Service]
ExecStartPre=/usr/local/bin/rns-wait-keys
WorkingDirectory=/etc/openauto
Environment="QT_QPA_EGLFS_HIDECURSOR=1"
Environment="PULSE_SERVER=unix:/run/pulse/native"
EOF
    echo "Environment=\"RNS_MIC=$MIC\"" >> /etc/systemd/system/openauto.service.d/rns.conf
    systemctl enable bluetooth hciuart openauto.service openauto-btservice.service
    green "     openauto configured (/etc/openauto/openauto.ini). ✅"
}

install_bridge() {
    echo "Installing MFD button bridge..."
    mkdir -p /opt/rnsaa
    rm -rf /opt/rnsaa/rnsaa
    cp -r "$SRC/rnsaa" /opt/rnsaa/
    [ -f /etc/rnsaa.conf ] || cp "$SRC/rnsaa.conf" /etc/rnsaa.conf
    cp "$SRC/rnsaa.service" /etc/systemd/system/rnsaa.service
    grep -q '^uinput' /etc/modules || echo "uinput" >> /etc/modules
    systemctl daemon-reload
    systemctl enable rnsaa.service
    green "     rnsaa service installed. ✅"
}

# openauto and the hotspot waited ~18 s for NetworkManager (network.target) and ~6 s for cloud-init.
# Ethernet (SSH, updates) moves to systemd-networkd, which already runs wlan0 and can0.
rpi_fast_boot() {
    cat > /etc/systemd/network/80-eth0.network << 'EOF'
[Match]
Name=eth0

[Network]
DHCP=yes
EOF
    systemctl disable NetworkManager.service NetworkManager-wait-online.service systemd-networkd-wait-online.service &> /dev/null
    # cloud-init only matters on the first boot (user/password from Raspberry Pi Imager)
    [ -d /etc/cloud ] && touch /etc/cloud/cloud-init.disabled
    grep -q '^disable_splash=' $CONFIG || echo "disable_splash=1" >> $CONFIG
    grep -q '^boot_delay=' $CONFIG || echo "boot_delay=0" >> $CONFIG
    # local-fs.target waited ~3 s for the /var/swap file (loop setup + resize); zram alone is enough at runtime
    if [ -d /etc/rpi ]; then
        mkdir -p /etc/rpi/swap.conf.d
        printf '[Main]\nMechanism=zram\n' > /etc/rpi/swap.conf.d/90-rns.conf
    fi
    # No fsck of the FAT boot partition on every boot (~1.3 s)
    sed -i -E '/[[:space:]]\/boot\/firmware[[:space:]]/ s/[[:space:]]+[0-9]+[[:space:]]*$/ 0/' /etc/fstab
    # Not needed in the car: ext4 scrub cleanup, mDNS, console keymap
    systemctl disable e2scrub_reap.service avahi-daemon.service avahi-daemon.socket keyboard-setup.service &> /dev/null
    # (The initramfs stays on: the read-only overlay is set up there, see rpi_readonly.)
    green "     Fast boot: NetworkManager -> systemd-networkd, cloud-init, wait-online, swap file, boot fsck off. ✅"
}

# The car cuts the Pi's power with the ignition. With the overlay file system (overlayroot, the
# same as raspi-config's "Overlay File System") the SD card is never written: changes go to RAM and
# vanish at power-off, so a power cut cannot corrupt it. rns-rw / rns-ro switch it off / on.
rpi_readonly() {
    if ! dpkg -s overlayroot &> /dev/null; then
        # The Pi often has no internet: the verified Debian trixie packages are in offline-debs/
        apt-get install -y --no-install-recommends overlayroot &> /dev/null || dpkg -i "$SRC"/offline-debs/*.deb
    fi
    # Finish an earlier attempt whose initramfs trigger failed
    dpkg --configure -a
    if ! dpkg -s overlayroot &> /dev/null; then
        red "     overlayroot install failed, SD card stays writable. ❌"
        return
    fi
    lsinitramfs /boot/firmware/initramfs8 2> /dev/null | grep -q overlayroot || update-initramfs -u
    if ! lsinitramfs /boot/firmware/initramfs8 2> /dev/null | grep -q overlayroot; then
        red "     initramfs without overlayroot, SD card stays writable. ❌"
        return
    fi
    # overlayroot runs in the initramfs, so the firmware has to load it
    if grep -q '^auto_initramfs=' $CONFIG; then
        sed -i 's/^auto_initramfs=.*/auto_initramfs=1/' $CONFIG
    else
        echo "auto_initramfs=1" >> $CONFIG
    fi

    cat > /usr/local/bin/rns-ro << 'EOF'
#!/bin/sh
# Read-only SD card from the next boot: changes go to RAM, so cutting the power is harmless
[ "$(id -u)" = 0 ] || { echo "Run with sudo: sudo rns-ro"; exit 1; }
if grep -q 'overlayroot=tmpfs' /proc/cmdline; then
    echo "The SD card is already read-only."
    exit 0
fi
raspi-config nonint do_overlayfs 0   # overlay on + boot partition read-only
echo "Read-only from the next boot: sudo reboot"
EOF
    cat > /usr/local/bin/rns-rw << 'EOF'
#!/bin/sh
# Writable SD card from the next boot: to rerun the installer, pair a new phone or change settings
[ "$(id -u)" = 0 ] || { echo "Run with sudo: sudo rns-rw"; exit 1; }
raspi-config nonint do_overlayfs 1   # overlay off (and boot partition writable, if not booted read-only)
if grep -q 'overlayroot=tmpfs' /proc/cmdline; then
    # Booted read-only: /etc/fstab here is in RAM, so make the boot partition writable on the real root
    overlayroot-chroot sed -i -E 's#^(.*/boot/firmware.*)defaults,ro#\1defaults#' /etc/fstab
    echo "Writable from the next boot: sudo reboot"
else
    echo "The SD card is writable now. When done: sudo rns-ro"
fi
EOF
    chmod +x /usr/local/bin/rns-ro /usr/local/bin/rns-rw
    if [ "$READONLY" = yes ]; then
        rns-ro > /dev/null
        green "     Read-only SD card from the next boot (sudo rns-rw to make changes). ✅"
    else
        green "     Read-only SD card available, not switched on (sudo rns-ro). ✅"
    fi
}

rpi_quiet_console() {
    # Nothing but Android Auto on the MFD: no cursor, no login prompt, no boot logo
    grep -q 'vt.global_cursor_default' $CMDLINE || sed -i 's/$/ vt.global_cursor_default=0 consoleblank=0 logo.nologo/' $CMDLINE
    # No boot text on the MFD: kernel console to tty3, kernel/systemd/udev messages off
    sed -i 's/console=tty1/console=tty3/' $CMDLINE
    grep -q ' quiet' $CMDLINE || sed -i 's/$/ quiet loglevel=3 systemd.show_status=false udev.log_level=3 rd.udev.log_level=3/' $CMDLINE
    systemctl disable getty@tty1.service &> /dev/null
    if systemctl list-unit-files kodi.service &> /dev/null; then
        systemctl disable --now kodi.service &> /dev/null
        red "     Kodi service disabled (it would fight openauto for the screen)."
    fi
}

green "RNS-MFD1 wireless Android Auto installation 🚀"
check_system
rpi_backup
install_packages
build_openauto

green "Settings: CAN crystal $CAN_OSC Hz, video $VIDEO, country $COUNTRY, hotspot $WIFI_BAND GHz, microphone $MIC, rebuild $REBUILD"
rpi_add_can0 $CAN_OSC

if [ "$VIDEO" = jack ]; then
    rpi_composite
else
    rpi_vga
fi

rpi_audio_jack
wifi_hotspot
configure_bluetooth
configure_openauto
install_bridge
rpi_fast_boot
rpi_quiet_console
rpi_readonly

green "Done! 🎉"
green "After reboot: MFD -> TV, then on the phone pair Bluetooth with this Pi ($(hostname))."
green "Wi-Fi: RNS-AndroidAuto  password: $PASS   (the phone joins it automatically)"
red "Note: wlan0 is now a hotspot - the Pi no longer joins your home Wi-Fi. Use Ethernet or ssh $user@10.0.0.1"
green "Reboot to apply: sudo reboot"
