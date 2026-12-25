# RNS-MFD1 wireless Android Auto: project context

Fork of maltsevvv "RNSPI" (Kodi skin + installer for VAG RNS, Unlicense / public domain).
The user's goal: a Raspberry Pi **3B+** that gives a VW **RNS-MFD (MFD1)** wireless Android Auto **without a dongle**:
- video into the MFD's TV input
- audio from the Pi's **3.5 mm jack** into the MFD TV audio input
- the MFD's own buttons control Android Auto

Default country code: **LT** (Lithuania).

## History / decisions (don't re-litigate)
- **CarPlay is not possible without a dongle.** It needs an Apple MFi auth chip, and react-carplay / node-carplay need a Carlinkit CPC200 dongle. A first `carplay/` folder was built, then deleted.
- **DiPlay** (shihabal3amri/DiPlay) was reviewed and rejected:
  - it's an Android APK for BYD head units, with no Pi/Linux support;
  - it uses an auth identity extracted from Carlinkit firmware, which has legal problems and can be revoked by any iOS update.
- **Current direction:** `androidauto/` on **opencardev/openauto + aasdk**. These support true wireless Android Auto: a btservice does the Bluetooth handshake, and a hostapd hotspot carries the session.
- For iPhone, the only realistic option is a Carlinkit dongle as a second mode. Not built.

## Layout
- `install.sh`, `driver/`, `kodi20|21/`: the original RNSPI project. **Don't change it**; only reuse its helper style (green/red, rpi_vga, rpi_composite, rpi_audio).
- `README.md` (root): the original README, plus an appended section "RNS-MFD1 wireless Android Auto setup" (TOC item 9).
- `androidauto/`:
  - `install.sh`: installer for Pi OS Lite **trixie** (aasdk only supports trixie).
  - `rnsaa/`: Python MFD bridge.
    - `mfd.py`: CAN tuner emulation + button decoding.
    - `keys.py`: uinput virtual keyboard.
    - `config.py`: default button map and config loading.
    - `__main__.py`: CLI; `--learn` prints raw frames and decoded buttons.
  - `rnsaa.conf` → `/etc/rnsaa.conf`; `rnsaa.service` (WorkingDirectory=/opt/rnsaa).
  - `openauto.ini` → `/etc/openauto/openauto.ini`. openauto reads the ini from its working directory, which a drop-in sets.
  - `tests/test_rnsaa.py`: run with `cd androidauto && python3 -m unittest discover tests`. 10 tests, all passing.
  - `README.md`: the androidauto guide.

## MFD CAN protocol
Recovered from the skin's compiled control.pyc. 100 kbit infotainment CAN, MCP2515 as can0.
- **IDs:** the MFD sends on **0x464**; the emulated TV tuner replies on **0x264**.
- **Handshake replies:**
  - E00100 → E00100 (resets the counter)
  - A300 → E101
  - E101 → 10150100020000, then `{0x10+c}270200`
- **Ack:** any other frame longer than 1 byte gets `((d0+1)&0xF)+0xB0`.
- **Extra replies** (each increments the counter):
  - 3-byte frame `xx0001` → `{0x10+c}0101`
  - 3-byte frame `xx0002` → `{0x10+c}0102`
  - 4-byte frame `xx08..` → `{0x20+c}090142500231`
- **Buttons:** `[seq] 20 [01 press|02 release] [code16]`.
  - Encoder: `0100FF` = left, `0101FF` = right.
  - Codes: 0005/0300 ok, 0020 up, 0010 down, 0400 prev, 0500 next, 0040/2000 exit, 3000/0002 scan, 0200 key1, 0100 key2.
  - Long vs short press is decided on release (> 0.4 s = long).
  - Buttons are only sent while the MFD is in TV mode.

## Buttons → openauto keys
openauto's InputDevice; every `[Input]` button must be set `true` in openauto.ini.
- 1/2 = rotary left/right
- Enter = select, Esc = back, H = home, arrows = DPAD
- B = play/pause, N = next, V = prev, X = play, C = pause
- M = assistant, F = navigation, P = call, O = end call

Default MFD map:

| MFD button | short | long |
|---|---|---|
| knob turn | rotary | |
| ok | select | voice |
| exit | back | home |
| up / down | up / down | |
| prev | prev | left |
| next | next | right |
| scan | play_pause | navigation |
| key1 | call | |
| key2 | end_call | |

## Pi setup (androidauto/install.sh)
- **Pinned commits:** AASDK_REF / OPENAUTO_REF, built in /opt/openauto-build with a temporary 2 GB swap. The build is skipped if `autoapp` and `btservice` already exist, so reruns are fast.
- **can0:** MCP2515 (8 or 16 MHz crystal), interrupt GPIO25.
- **Video:**
  - HDMI-VGA 480i: `video=HDMI-A-1:NTSC,margin_*` + `drm.edid_firmware=HDMI-A-1:rpi480i.bin`, `vc4-kms-v3d,noaudio`.
  - or composite: `video=Composite-1:720x480@60ie`, `vc4.tv_norm=NTSC`, `enable_tvout=1`. The Pi 3B+ jack is TRRS (audio + composite).
- **Audio:** ALSA dmix on hw:Headphones.
- **Hotspot:** hostapd SSID `RNS-AndroidAuto`, 10.0.0.1/24.
  - systemd-networkd DHCPServer; NetworkManager is told wlan0 is unmanaged.
  - 5 GHz ch36 by default, 2.4 GHz optional; random 16-char password.
  - `cfg80211.ieee80211_regdom=LT` on the cmdline.
  - btservice reads ssid/pass from hostapd.conf.
- **configure_bluetooth** (added during debugging):
  - installs bluez-firmware, bluez-tools, pi-bluetooth; enables hciuart;
  - removes any disable-bt overlay;
  - main.conf: AutoEnable, DiscoverableTimeout 0, AlwaysPairable, JustWorksRepairing always;
  - `/usr/local/bin/rns-bt-ready` (ExecStartPre of the btservice drop-in): waits for hci0, unblocks, powers on, writes AdapterAddress into openauto.ini;
  - `rns-bt-agent.service` runs `bt-agent --capability=NoInputNoOutput`. btservice registers **no pairing agent**, which gave the phone "incorrect PIN".
- **Other:** rnsaa installed in /opt/rnsaa; uinput added to /etc/modules; Kodi, the tty1 getty and the cursor are disabled.

## Current status (2026-11-18), debugging on the user's Pi (hostname `malina`)
- Phone ↔ Pi Bluetooth pairing works, after adding the bt-agent.
- hostapd is running (AP-ENABLED).
- btservice is healthy: adapter B8:27:EB:F3:0E:72, profile 4de17a00-52cb-11e6-bdf4-0800200c9a66 registered on RFCOMM port 1.
- Fixed since: `ControllerMode = bredr` (connect had tried LE), `Class = 0x200408`, and bluez-alsa running as `bluealsa -S -p hfp-hf -p hsp-hs`. Without a hands-free profile, `bluetoothctl connect` failed with br-connection-profile-unavailable and the phone never opened the Android Auto RFCOMM. All of these are now in the installer.
- The phone now says "Android Auto connected", but the screen is white. Then "select Android Auto on your vehicle screen", and after about 10 s `TCP_TRANSFER` (33) / eof: the phone hangs up. No "Initial buffering complete", so no video data arrived.
- **Cause found:** `RtAudioOutput: No output devices found`. RtAudio prefers PulseAudio, which Pi OS Lite doesn't run. Fix: `[Audio] OutputBackendType=1` (Qt/ALSA), now in openauto.ini. Waiting on the user's retest; if the screen is still white, check the H.264 decoders with `gst-inspect-1.0` (v4l2h264dec vs avdec_h264).
- The user is testing on a regular HDMI monitor: the 480i cmdline/config entries were removed, with backups in `cmdline.txt.mfd` / `config.txt.mfd`; a USB keyboard stands in for the MFD buttons.
- Nothing has been tested on the MFD itself yet.
- The `androidauto/install.sh` Bluetooth changes are **uncommitted**: the Pi can't `git pull` them, so fixes have been given as manual commands. Commit d87a3b1 "android auto mode" holds the earlier work.

## Notes for working with the user
- The user pastes multi-command text literally. Give each command on its own line or in its own code block, never joined with "and".
- Pi user `malina`; Pi OS trixie with `/boot/firmware/`.
- Commit or push only when asked.

### Update: video works, fixing audio
- `OutputBackendType=1` worked: the session stays up, the Android Auto screen shows on the monitor, and the phone says connected.
- The jack is silent. `speaker-test -D plughw:Headphones` plays, but `-D default` (dmix) hangs: dmix picked period 6000 / buffer 18000 and stalls on bcm2835. Explicit `period_size`/`buffer_size` didn't help, so dmix is dropped: asound.conf is now just `plug` → `hw:Headphones` (bcm2835 has 8 hardware subdevices, so streams play together without dmix).
- Qt 5 prefers `libqtmedia_pulse.so`, and no PulseAudio runs, so the installer now moves it aside with `dpkg-divert` (to `.disabled`). Both fixes are in install.sh `rpi_audio_jack`. Waiting on the retest.
- Next audio finding: Qt (alsa plugin) creates the outputs but opens nothing on card0. Qt5 picks the first entry from ALSA's name hints, and a `pcm.!default` without `hint { show on }` isn't listed, so it probably went to vc4hdmi (card1, back on during the monitor test because `noaudio` was removed). Fix: add a `hint` block to asound.conf (now in the installer). Waiting on the retest.
- Real cause: Qt5 alsa uses the FIRST device in `aplay -L` (skipping null), which was `bluealsa` (added by bluez-alsa-utils via /etc/alsa/conf.d/20-bluealsa.conf). The installer now removes that link (the bluealsa daemon for HFP keeps running). The `hint` block keeps `default` (3.5 mm jack) listed.
- Qt audio still never opened /dev/snd (no fd, no ALSA error; the log has "PulseAudioService: pa_context_connect() failed"). **Switched to plan B:** a system-wide PulseAudio (`pulseaudio-system.service`, system.pa = alsa-sink hw:Headphones `sink_name=jack` + native-protocol-unix `auth-anonymous=1`), openauto `PULSE_SERVER=unix:/run/pulse/native`, `OutputBackendType=0` (RtAudio). Per-user pulseaudio is disabled globally. The Qt pulse-plugin dpkg-divert was removed from the installer. Waiting on the test.
- Restarting only openauto leaves the phone saying "press Android Auto button in car". Reboot, or restart openauto + openauto-btservice and do bluetoothctl disconnect/connect.
- **2026-11-18: audio WORKS** (Spotify through the jack) with plan B: system PulseAudio + RtAudio. The video and the Android Auto session work on the HDMI monitor. On the Pi there's a leftover manual dpkg-divert of `libqtmedia_pulse.so` (harmless). Next: commit, go back to the MFD video config (`cmdline.txt.mfd` / `config.txt.mfd`), test the MFD buttons over CAN (`--learn`), (auto-reconnect added: `rns-bt-reconnect` + `.service`, which connects the first trusted phone every 15 s while none is connected).
- Added `python3 -m rnsaa --keyboard` (rnsaa/terminal.py): SSH terminal keys become MFD (button, kind) events through the normal [buttons] map (←/→ knob, ↑/↓, Enter ok, Backspace exit, v/h long, ,/. prev/next, </> long, Space/n scan, 1/2 call). 13 tests.
- **Video lag:** about 30 s behind from the start, autoapp at ~175 % CPU, even at 720x480; audio and input were instant. The cause is stock QtVideoOutput (QMediaPlayer + SequentialBuffer). Fix: `androidauto/openauto-patch/`, a replacement QtVideoOutput.hpp/.cpp (same class and API, so ServiceFactory is unchanged): appsrc(is-live, do-timestamp) ! h264parse ! v4l2h264dec ! videoconvert ! BGRx ! appsink(sync=false, max-buffers=1, drop) → a QOpenGLWidget that keeps the newest frame. The chain can be overridden with the env `OPENAUTO_VIDEO_PIPELINE`. `CMakeLists.rns.txt` is appended to link gstreamer-1.0/app/video. The installer's `apply_openauto_patch` runs after checkout (checkout now does `reset --hard`), aasdk is skipped if libaasdk is installed, and libgstreamer1.0-dev + libgstreamer-plugins-base1.0-dev were added. **Not compiled yet** (no Qt/GStreamer on the Mac); waiting on the build on the Pi.
- **Video lag SOLVED (2026-11-18):** the patch builds and runs on the Pi. The lag was the v4l2h264dec hardware decoder holding frames until more arrive (Android Auto sends few frames on a still screen), not QMediaPlayer. Tested via env: `capssetter alignment=au ! h264parse ! avdec_h264 max-threads=1 ! videoconvert`, and the picture follows the keys immediately; autoapp at ~127 % CPU on the 1080p monitor. That's now the patch default (appsrc caps `alignment=au`, chain `h264parse ! avdec_h264 max-threads=1 ! videoconvert`). The user's Pi still has a drop-in `/etc/systemd/system/openauto.service.d/video.conf` with the env override; remove it after the next rebuild.
- **Auto-reconnect fix:** at boot the script connected the phone 1 s after start, before openauto listened on :5000. The phone stayed BT-connected without Android Auto, and the old script then did nothing. The new script waits for `ss` to show a listener on :5000, does nothing while an established :5000 session exists, and disconnects+reconnects if the phone is connected but has no session for 30 s (5 s loop). Note: if the user ends Android Auto on the phone, it gets reconnected after ~30 s.
- **2026-11-18: auto-connect after reboot WORKS** with the new rns-bt-reconnect. On the HDMI monitor everything works: auto-connect, picture without lag, Spotify audio on the jack, keyboard control. Next: commit, MFD video config, test the MFD buttons over CAN.
- **Boot speed:** rnsaa.service had `Wants/After=sys-subsystem-net-devices-can0.device`, so without a CAN module systemd waits the 90 s device timeout and openauto (After=rnsaa) waits too. Removed; rnsaa now retries can0 every 5 s and keeps its uinput keyboard alive. Next: get `systemd-analyze` / `critical-chain openauto.service` / `blame` from the user for further tuning.
- systemd-analyze on the Pi: openauto @32 s. The critical chain is hostapd ← network.target ← NetworkManager (+18 s) ← cloud-init (~6 s); wait-online services 20 s / 5 s. Added `rpi_fast_boot` to the installer: eth0 via networkd `80-eth0.network` (DHCP), NetworkManager + both wait-online services disabled, `/etc/cloud/cloud-init.disabled`, `disable_splash=1`, `boot_delay=0`. resolv.conf stays as NM last wrote it (no systemd-resolved). Fallback SSH: join RNS-AndroidAuto, then `ssh malina@10.0.0.1`.
- **MFD video test (2026-11-22), HDMI-VGA wired like image/rnsd.png:** MFD on TV shows black with a fast-moving red horizontal line, the same during boot and with openauto stopped. Unplugging VGA gives plain black, so the signal arrives but doesn't lock. The Pi sends 720x480i 13.5 MHz (flags 0x1a); 240p (`rpi240p.bin`, 640x240 13.05 MHz) is the same; H-sync only (pin 14 off) is the same; the urandom→fb0 noise test showed nothing. Suspect: the adapter doesn't handle a TMDS clock under 25 MHz. Trying `driver/rpi480i27.bin`: base DTD 1440x480i 27 MHz (per-field values, H-/V-) + CEA VDB VIC 6 (720x480i DBLCLK → vc4 pixel repetition, 27 MHz on HDMI). Test A: `video=HDMI-A-1:720x480@60i,margins` (expect flags with 0x1000); Test B: `video=HDMI-A-1:1440x480@60i` (horizontal margins x2). If neither works → composite from the jack (the user's chosen next step).
- **2026-11-22: PICTURE ON THE MFD WORKS** with Test A (`rpi480i27.bin` + `video=HDMI-A-1:720x480@60i,margin_*`, VIC 6 pixel doubling → 27 MHz on HDMI). The 13.5 MHz mode (NTSC named mode + rpi480i.bin) gave the racing line: the adapter can't lock under 25 MHz. Now the default in `androidauto/install.sh rpi_vga` (it also migrates old NTSC/rpi480i.bin cmdlines); README known limits updated. Next on the MFD: audio, buttons (`--learn`), margins.
- Margins tuned on the user's MFD with the 27 MHz mode: `margin_left=44,margin_right=3,margin_top=5,margin_bottom=10` (now the androidauto installer default; the main installer's 39/21/17/27 is for the old 13.5 MHz mode).
- **MFD buttons recorded with --learn (2026-11-23):** in TV mode only these reach CAN: arrow button next to NAVI 0040, right knob turn 0100FF/0101FF and press 0005, AS 0300, SCAN 3000, ◁/▷ 0400/0500 (which is which not yet confirmed), presets 1=0200 2=0100 3=2000 4=0020 5=0010 6=0002. **Presets send only a press frame, no release**, so they fire "short" on press (PRESS_ONLY in mfd.py). NAVI, AUDIO, ♪, INFO, TIM, ↩, ⚑ and the left knob (volume/power) stay with the RNS. Buttons are now named physically (ok, exit, as, scan, prev, next, key1..key6). Defaults: arrow = back/home, knob = rotary/select/voice, AS = voice, SCAN = play_pause/navigation, ◁▷ = prev/next (long: left/right), 1 call, 2 end_call, 3 home, 4 up, 5 down, 6 navigation. Knob direction to confirm (first turn "left" logged as 0101FF). 15 tests.
- Android Auto HOME opens the app grid, not the main screen (dashboard); home+home and home+back don't reach it either, only the bottom-right rail button does. The user **declined** multi-key actions and a virtual touchscreen: key3 stays `home`.
- **Clean boot (requested 2026-11-23):** the user saw boot text, then the openauto/crankshaft "OpenCarOS" main window, then Android Auto. Fix: (1) `rpi_quiet_console` moves console=tty1 to tty3 and adds `quiet loglevel=3 systemd.show_status=false udev.log_level=3 rd.udev.log_level=3`; (2) `openauto-patch/autoapp-splash.patch` (git apply in apply_openauto_patch) replaces `mainWindow.showFullScreen()` in autoapp.cpp with a fullscreen black QLabel (or `/etc/openauto/splash.png`, scaled). MainWindow is still constructed but never shown; InputDevice filters on QApplication, so keys still work. The splash also shows between sessions. Needs an openauto rebuild (Pi with internet).
- **Fixed a revert bug (2026-11-23):** after the touchscreen revert, `__main__.py` still called `VirtualKeyboard(taps=cfg.taps)`, so rnsaa crashed on start in the code the user copied to the Pi. Fixed.
- **Song on the cluster (FIS), requested 2026-11-23:** the cluster showed TV/VIDEO. Protocol taken from the skin's `sendcan.pyc` (Python 3.13 bytecode, disassembled with `uv run --python 3.13`): every ~1 s `265#<line1 8 ASCII>`, `267#<line2 8 ASCII>`, then `665#6F200000300020` (FIS activation). Upper case; longer text scrolls one char per tick. Stock openauto never registers MediaPlaybackStatusService (and its class doesn't implement onMetadataUpdate/onPlaybackUpdate), so the phone sends no metadata. Patch: `openauto-patch/.../MediaPlaybackStatusService.{hpp,cpp}` (writes `state/song/artist/album` key=value to `/dev/shm/openauto-nowplaying`, temp file + rename; re-arms `channel_->receive` after each message) and `media-status.patch` (ServiceFactory::create adds it). rnsaa `fis.py` (FisText thread, started in run() when `[can] fis = true`) sends artist/song only while state=playing. Needs the openauto rebuild; untested on the car. Unknown: whether the RNS's own TV/VIDEO frames fight ours (flicker).
- **2026-11-28, after the rebuild:** the screen stayed black while Android Auto played (audio OK): the splash QLabel covered the video window. Fix: the splash has objectName `rnsSplash`; QtVideoOutput hides it in onStartPlayback and shows it again in onStopPlayback. Needs another rebuild. The user asked to **disable now playing on the cluster for now** and show fixed text: `[can] fis_line1 = Android`, `fis_line2 = Auto` (default), `fis_nowplaying = false` (default). Untested: whether the fixed text also overwrites the radio text when the RNS is on another source. 17 tests.
- **Splash v2 (2026-11-28):** hiding the top-level splash during video ("Splash hidden" logged, pipeline playing) still left the screen black. Probably the first top-level window owns the screen on the Pi's Qt platform and the video only composites onto it. Now the stock MainWindow is shown again (as in the working build) and the splash is a child QLabel covering it; the setSplashVisible code was removed. QtVideoOutput logs "First frame decoded: WxH" once per session, to tell decode problems from window problems. Needs a rebuild.
- **Black screen SOLVED (2026-11-28):** cause was `media-status.patch`. With MediaPlaybackStatusService in the service discovery, the phone opened the video channel but sent **zero video frames** (`grep -c "VideoMediaSinkService\] onMediaWithTimestampIndication"` = 0; the plain `onMediaWithTimestampIndication` count is mostly audio, don't be fooled). The splash was a red herring. The installer no longer applies the patch, and video works with the child-QLabel splash. The overlay files and patch stay in the repo, unused. "Now playing" on the cluster would need another source (not that service). The cluster shows fixed `ANDROID` / `AUTO`.
- **Cluster text does not work on the MFD1 (2026-11-29):** candump on can0 for 10 s shows only IDs 001, 218, 248, 264 (ours), 418, 448, 464 (MFD), and our 265/267/665 frames at 1 Hz with the right bytes. The cluster still shows TV/VIDEO: the Pi's CAN is a private MFD <-> tuner bus, and the MFD1 probably drives the cluster over the 3-wire line, not CAN. `fis` now defaults to false. Possible only with extra hardware (tapping the cluster's 3-wire line), not pursued.
- **Buttons sometimes dead after boot: fixed (2026-11-29)** with `/usr/local/bin/rns-wait-keys` (openauto ExecStartPre waits up to 15 s for the `rns-mfd-keys` uinput device). rnsaa is Type=simple, so openauto had sometimes started before the keyboard existed. 3 of 3 boots OK.
- **Boot 2026-11-29:** 4.1 s kernel + 10.2 s userspace, openauto @9.6 s. The user asked about a custom image: a Buildroot image isn't worth it (~5 s gain, days of work); pi-gen with prebuilt openauto was offered. `rpi_fast_boot` now also sets `/etc/rpi/swap.conf.d/90-rns.conf` Mechanism=zram (no /var/swap loop file), stops fsck of /boot/firmware (fstab passno 0), disables e2scrub_reap/avahi/keyboard-setup, and sets `auto_initramfs=0`. Untested on the Pi; check that the rpi-swap conf format matches `/etc/rpi/swap.conf`.
- **Vehicle name (2026-11-29):** the phone listed the car as "Crankshaft" (make from AndroidAutoEntity::onServiceDiscoveryRequest). `openauto-patch/vehicle-name.patch` sets display_name/make "RNS-MFD", model "RNS-MFD1", head unit "Raspberry Pi" / "RNS-MFD Android Auto"; vehicle_id unchanged. Needs a rebuild. The same patch changes `DRIVER_POSITION_RIGHT` to `LEFT` (user's choice: LT is left-hand drive, so the Android Auto side bar moves to the left).
- **Bluetooth name (2026-11-29):** was the hostname (`malina`). configure_bluetooth now sets main.conf `Name = RNS-MFD`, `/etc/machine-info` PRETTY_HOSTNAME=RNS-MFD, and rns-bt-ready runs `bluetoothctl system-alias RNS-MFD` on every btservice start.
- **Audio noise in silence (2026-11-30):** hiss from the car speakers at high volume when nothing plays; the user already added a GND wire Pi <-> MFD, noise unchanged. Installer now adds `disable_audio_dither=1` (firmware dither on the PWM jack). Not yet tested. Next if it persists: decide by noise type (constant hiss = Pi jack, use a USB sound card or I2S DAC; whine following engine RPM = ground loop/power, use a ground-loop isolator / better DC-DC); gain staging (Pi/phone volume high, MFD lower).
- **Splash install (2026-12-21):** the installer now copies `androidauto/splash.png` to `/etc/openauto/splash.png` (before, it was only on the user's Pi by hand). Pi check 2026-12-21 over SSH (key login as malina, sudo needs a password): Pi repo at 57e8def, so the name/left-hand patch, Bluetooth name, boot optimisation and dither were not installed yet; `/etc/rnsaa.conf` still `fis = true`.
- **Installer asks nothing (2026-12-21, user's request):** whiptail prompts replaced by settings at the top of `androidauto/install.sh`, overridable per run via env: `CAN_OSC=8000000`, `VIDEO=hdmi|jack`, `COUNTRY=LT`, `WIFI_BAND=5|2.4`, `REBUILD=auto|yes|no`. auto rebuilds openauto only when `build_stamp` (sha256 of AASDK_REF/OPENAUTO_REF + all `openauto-patch/` files) differs from `/opt/openauto-build/.rns-build-stamp` (written after a successful build); no stamp yet means rebuild. No reboot prompt: it prints `sudo reboot`. The Pi has no internet: sync code with a git bundle over scp (`git bundle create`, `scp`, `git pull --ff-only ~/rns.bundle master`); the offline rerun works because all packages, aasdk and the openauto source are already on the Pi.
- **Pi check 2026-12-21 (after the user ran the OLD interactive installer):** all installed and working: autoapp has RNS-MFD strings (built Nov 29 by Pi clock), BT name RNS-MFD, dither off, auto_initramfs=0, /boot fsck off, zram swap, fis=false, boot 11.0 s. `malina.local` no longer resolves because rpi_fast_boot disables avahi-daemon (mDNS): use `ssh malina@10.0.0.1` (hotspot) or the eth0 IP. hciuart.service fails ("Can't open serial port") but hci0 works (kernel serdev attaches it): harmless. No build stamp yet: run the new installer once with `REBUILD=no` to write it.
- **After the vehicle-name rebuild (2026-12-21):** the phone treated the Pi as a new car ("RNS-MFD"): BT connected, but no Android Auto RFCOMM, no Wi-Fi join, HFP `RFCOMM poll timeout`, and rns-bt-reconnect cycled every 30 s. Fixed on the phone: the user tapped connect to RNS-MFD, then it worked. If the name/vehicle identity changes again, expect this one-time confirmation on the phone. Don't probe :5000 with nc while debugging: openauto treats it as a phone and logs a failed session.
- **Read-only SD card (2026-12-21, user chose it):** the ignition cuts power without shutdown. Installer `rpi_readonly` (last step, `READONLY=yes` default) installs overlayroot (apt, else `offline-debs/`: overlayroot 0.18.debian14, cryptsetup + cryptsetup-bin 2:2.7.5-2 arm64, SHA256 checked against the Pi's apt lists), turns `auto_initramfs=1` back on (rpi_fast_boot no longer turns it off; overlayroot runs in the initramfs), writes `/usr/local/bin/rns-ro` (`raspi-config nonint do_overlayfs 0`: overlayroot=tmpfs + boot partition ro in fstab) and `rns-rw` (do_overlayfs 1, plus `overlayroot-chroot sed` to un-ro the real /etc/fstab when booted read-only). check_system exits if overlayroot=tmpfs is active. Pairing a new phone needs writable mode. Untested on the Pi yet.
- **Read-only, first try (2026-12-21):** dpkg installed the packages but the initramfs trigger failed: `mkinitramfs: failed to determine device for /` (MODULES=dep; / is mounted as /dev/root, which has no device node). Fix in rpi_readonly: `/etc/initramfs-tools/conf.d/rns-modules` = MODULES=list (MMC, SDHCI-iproc, bcm2835 and ext4 are =y in the rpi-v8 kernel; the overlayroot hook adds overlay), then `dpkg --configure -a`, and auto_initramfs=1 only once initramfs8 contains overlayroot. If the Pi doesn't boot: set auto_initramfs=0 and remove overlayroot=tmpfs in the SD card's bootfs (config.txt / cmdline.txt) from the Mac.
- **Read-only WORKS (2026-12-21):** after the reboot / is `overlayroot` (lower /dev/mmcblk0p2 ro), /boot/firmware vfat ro, initramfs8 contains overlayroot, Android Auto session with video, buttons, BT name RNS-MFD; boot 12.6 s (initramfs back on, +~1.5 s). `systemd-remount-fs.service` fails ("overlay: No changes allowed in reconfigure") because it remounts / with fstab options: cosmetic, root is mounted correctly; left alone (masking it would also drop noatime in writable mode).
- **Rattle during voice assistant / voice input (2026-12-25):** music paused but a ~43 ms piece looped. Cause in stock `RtAudioOutput.cpp`: `suspend()` is empty, so the stream keeps running, and `audioBufferReadHandler` left the output buffer untouched when no data was queued, so the old samples played again. Fix: `openauto-patch/audio-silence.patch` (fills the missing part with silence), applied by the installer; the build stamp changes, so the next installer run rebuilds openauto. Checked: applies to the Pi's source, `g++ -fsyntax-only` with the real flags on the Pi, and an old/new callback test on the Mac. Built on the Pi and confirmed by the user, see below.
- **First retest of the rattle was on the old build (2026-12-25):** the bundle was made before the patch was committed, so the Pi still had c94b554. The user's recording confirms the cause: the sound repeats exactly every 42.7 ms (2048 frames at 48 kHz). Two installer bugs found on the way and fixed: (1) the openauto package version is only date + commit, and the Pi's clock is wrong/slow without internet, so apt skipped a second build of the same day ("already the newest version"): now `--reinstall`, and old .debs are removed before the build; (2) `build_stamp` used a locale-dependent `sort` (en_GB vs C gave different stamps, so a needless rebuild): now `LC_ALL=C sort`.
- **Rattle SOLVED (2026-12-25):** after the rebuild with `audio-silence.patch` the user confirmed that everything works as it should (voice assistant during music). The offline installer run rebuilt only the changed files, and `--reinstall` replaced the package of the same version.
- **Phone microphone (2026-12-25, user's request):** the Pi has no microphone. Installer setting `MIC=phone` (default) or `pi`. (1) Voice input: Gearhead records with the phone's own microphone only if the head unit claims a **motorcycle** (HeadUnitInfo field 9 = 3, missing from aasdk's proto, so added as an unknown field) and announces no microphone service; both are needed, otherwise setup aborts with "No audio/mic" (source: andreknieriem/open-headunit, issue 784 has a user confirmation). `openauto-patch/phone-mic.patch` does it at runtime when `RNS_MIC=phone` (openauto drop-in), with vehicle_id `...-moto`, because the phone keeps the type stored for a known id: expect the one-time confirmation on the phone again. (2) Calls: HFP must stay connected (it starts wireless Android Auto), but the phone would send call audio (SCO) to the Pi, where nothing plays or records it. `rns-phone-mic` (+ `.service`, before bluealsa) holds hci0's only SCO listening socket and rejects each link, so bluealsa's dispatcher fails with "Couldn't listen on SCO socket: Address already in use" (expected, HFP control still works). The caller is then heard from the phone: HFP can't split microphone and speaker. If voice input fails, set `RNS_MIC=pi` in the drop-in (no rebuild). Needs an openauto rebuild.
- **Phone microphone WORKS (2026-12-25, Pixel 6a):** installed on the Pi (1ee1711), Android Auto connects as a motorcycle with video, no microphone service announced. The user confirmed that voice search works and that the other side hears them in calls. The caller is heard from the phone, not in the car, as expected (see above). To get the caller into the car speakers: USB microphone on the Pi + a new SCO <-> microphone/jack bridge (not built; `MIC=pi` alone doesn't do it). Not checked: the `rns-phone-mic` log lines during a call (the Mac lost the hotspot). bluealsa logs `RFCOMM poll timeout` every second; not investigated.
