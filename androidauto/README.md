# RNS-MFD1 wireless Android Auto (Raspberry Pi 3B+, no dongle)

Wireless Android Auto on the VW **RNS-MFD (MFD1)**, using the MFD's TV input and the MFD's own buttons.
- **Android Auto head unit:** [opencardev/openauto](https://github.com/opencardev/openauto) and [aasdk](https://github.com/opencardev/aasdk). openauto has its own Bluetooth service and a Wi-Fi hotspot handshake, so no dongle is needed.
- **MFD side** (this folder): TV-tuner emulation on CAN, plus a virtual keyboard that sends the MFD buttons to openauto.

```
 Android phone ──Bluetooth (pairing + Wi-Fi handshake)──┐
               ──Wi-Fi hotspot "RNS-AndroidAuto"────────┤ Raspberry Pi 3B+
                                                        │  openauto ──HDMI-VGA or composite──> MFD TV video in
                                                        │       └────3.5 mm jack (audio)─────> MFD TV audio in
                                                        │  rnsaa ◄──MCP2515 / CAN 100k──────── MFD buttons
                                                        │    └─ virtual keyboard ─> openauto     (+ TV-tuner emulation)
```

## Hardware
| Part | Notes |
|---|---|
| Raspberry Pi 3B+ | **Raspberry Pi OS Lite trixie**: aasdk's build only supports trixie. The built-in dual-band Wi-Fi (5 GHz hotspot) and Bluetooth are used. |
| MCP2515 + SN65HVD230 CAN module | Wired as **CAN0** in the [main README](../README.md#raspberry-PI-connect-modules) |
| Video: HDMI→VGA adapter **or** a 3.5 mm TRRS breakout | Same options as the main project. The Pi 3B+ jack carries audio L/R **and** composite video. |
| 3.5 mm jack → MFD TV audio L/R/GND | Use a **ground-loop isolator** |
| Optional USB microphone | Not needed: the phone's own microphone is used, see [Microphone](#microphone) |
| Phone | Android 11 or newer, with wireless Android Auto |

## Install
The Pi needs internet during the install. Use Ethernet: wlan0 becomes the hotspot.
```bash
sudo apt install -y git
git clone https://github.com/maltsevvv/repository.git
sudo bash repository/androidauto/install.sh
```
It asks no questions. Defaults: 8 MHz MCP2515 crystal, HDMI→VGA video, country LT, 5 GHz hotspot. Voice input and calls use the phone's microphone (`MIC=phone`). Change one for a single run, e.g. `sudo CAN_OSC=16000000 VIDEO=jack WIFI_BAND=2.4 COUNTRY=DE bash repository/androidauto/install.sh`.

The installer:
1. builds and installs aasdk and openauto, pinned to tested commits. This takes **1–3 hours** on a 3B+ and uses a temporary 2 GB swap file. On later runs it rebuilds only when the pinned versions or the files in `openauto-patch/` changed (`REBUILD=yes` forces it, `REBUILD=no` skips it and marks the installed build as current).
2. sets up `can0` at 100 kbit.
3. sets up 480i video. With the HDMI→VGA adapter it uses `driver/rpi480i27.bin` (480i with each pixel sent twice, 27 MHz on HDMI), because adapters don't lock onto the 13.5 MHz the main installer uses.
4. sets audio to the 3.5 mm jack.
5. creates the hotspot `RNS-AndroidAuto` (10.0.0.1) with a random password, on 5 GHz channel 36 by default (`WIFI_BAND=2.4` for channel 6). openauto reads the password from `/etc/hostapd/hostapd.conf`.
6. writes `/etc/openauto/openauto.ini`: 800×480 at 30 fps, touchscreen off, all buttons and the rotary knob enabled.
7. installs `rnsaa.service` (the MFD bridge) and turns off Kodi, the cursor and the tty1 login.
8. makes the SD card read-only from the next boot (`READONLY=no` to skip), see below.

## Read-only SD card (power cut by the ignition)
The car cuts the Pi's power without a shutdown. To keep the SD card safe, it runs read-only: all changes go to RAM and are gone after a power-off, so cutting the power cannot damage anything. This is Raspberry Pi OS's "Overlay File System" (`overlayroot`). The packages are in `offline-debs/`, so it also installs without internet.

To change anything (rerun the installer, **pair a new phone**, edit `/etc/rnsaa.conf`), make the card writable first:
```bash
sudo rns-rw
sudo reboot
```
make the change, then lock it again:
```bash
sudo rns-ro
sudo reboot
```
The installer refuses to run while the card is read-only. Bluetooth pairing made in read-only mode is forgotten at power-off, so pair new phones in writable mode.

**First connection:** on the MFD select **TV**. On the phone, pair Bluetooth with the Pi. The phone then joins the hotspot by itself and Android Auto starts.
After that `rns-bt-reconnect.service` connects to the trusted phone automatically once openauto is ready. If the phone is connected over Bluetooth but no Android Auto session starts within 30 s, it disconnects and reconnects the phone.

## MFD buttons → Android Auto (default)
| MFD | short | long (> 0.4 s) |
|---|---|---|
| Right knob turn | rotary scroll (Android Auto's native knob mode) | |
| Right knob press | select | Google Assistant |
| Arrow button next to NAVI | back | home |
| AS | Google Assistant | |
| SCAN | play / pause | navigation |
| ◁ / ▷ (top left) | previous / next track | left / right |
| 1 / 2 / 3 | answer call / end call / home | |
| 4 / 5 / 6 | up / down / navigation | |

The preset keys 1–6 send only a press (no release), so they have no long press.
NAVI, AUDIO, ♪, INFO, TIM, ↩, ⚑ and the left knob (volume, power) stay with the RNS.

Change these in `/etc/rnsaa.conf`, then run `sudo systemctl restart rnsaa`.

## Text on the instrument cluster (off)
With `fis = true` in `/etc/rnsaa.conf`, rnsaa sends `fis_line1` / `fis_line2` (8 characters each) the way the Kodi skin does on RNS-E/RNS-D cars (0x265 / 0x267, plus 0x665 to activate the display).
On the RNS-MFD1 this does nothing: the CAN bus the Pi is on carries only the MFD and the TV tuner (IDs 001, 218, 248, 264, 418, 448, 464), and the MFD probably sends its own cluster text (TV/VIDEO) over a separate 3-wire line. So it is off by default.
`fis_nowplaying` would need `openauto-patch/media-status.patch`, which the installer does not apply: with it the phone sent no video at all (black screen).

## Checking the buttons
```bash
sudo systemctl stop rnsaa
cd /opt/rnsaa && sudo python3 -m rnsaa --learn
```
Switch the MFD to TV and press buttons. Each raw `464#...` frame is printed, with the decoded button below it.

## Testing without the MFD (keyboard over SSH)
```bash
cd /opt/rnsaa && sudo python3 -m rnsaa --keyboard
```
Keys typed in this terminal act as MFD buttons. They go through the same `[buttons]` mapping as the real ones, so this also tests `/etc/rnsaa.conf`. No CAN module needed.

| Key | MFD button | Android Auto (default) |
|---|---|---|
| ← / → | right knob turn | rotary scroll |
| Enter | right knob press | select |
| Backspace | arrow next to NAVI | back |
| v / h | long knob press / long arrow | Google Assistant / home |
| a | AS | Google Assistant |
| , / . | ◁ / ▷ | previous / next track |
| < / > | long ◁ / ▷ | left / right |
| Space / n | SCAN / long SCAN | play-pause / navigation |
| 1 … 6 (↑ / ↓ = 4 / 5) | preset keys | call / end call / home / up / down / navigation |
| q | quit | |

A USB keyboard plugged into the Pi also works directly in openauto: arrows, Enter = select, Esc = back, H = home.

## Microphone
The Pi has no microphone, so by default (`MIC=phone`) the phone's own one is used. Keep the phone in a holder, not in a pocket.
- **Voice input:** Android Auto always records through the car, except on a motorcycle that announces no microphone. So openauto presents itself as one (`openauto-patch/phone-mic.patch`, switched on by `RNS_MIC=phone` in the `openauto.service` drop-in). The phone sees a new vehicle, so confirm the connection on the phone once.
- **Calls:** Bluetooth hands-free can't split a call: microphone and speaker are always on the same device. `rns-phone-mic.service` refuses the call audio link to the Pi, so the call stays on the phone and **the caller is heard from the phone, not the car speakers**. Turn on the phone's loudspeaker if it doesn't do so by itself.

With a USB microphone on the Pi, run the installer with `MIC=pi`: Android Auto then records through the Pi. That covers voice input only; call audio is not connected to the Pi's microphone and jack.

## Logs
```bash
journalctl -u rnsaa -u openauto -u openauto-btservice -u rns-bt-reconnect -u hostapd -f
```

## Known limits
- **5 GHz hotspot:** if `hostapd` fails to start (`journalctl -u hostapd`), check the country code in `/etc/hostapd/hostapd.conf`. Then try removing `ieee80211ac=1`, or use another non-DFS channel such as 40, 44 or 48.
- **Video latency:** the installer patches openauto's video output (`openauto-patch/`). Stock openauto plays through QMediaPlayer, which lagged ~30 s behind and used ~175 % CPU on a 3B+. The patch pushes each frame through appsrc → h264parse → avdec_h264 (one thread) → appsink with `sync=false` and keeps only the newest frame, drawn with OpenGL. The Pi's hardware decoder (v4l2h264dec) is not used: it only releases a frame after several more arrive, which caused the lag. To try another decode chain without rebuilding, set `OPENAUTO_VIDEO_PIPELINE` in a drop-in of `openauto.service` (it must end in raw video, e.g. `h264parse ! v4l2h264dec ! videoconvert`).
- **Rattle while the voice assistant listens:** stock openauto keeps its audio stream running when the phone stops sending music, and repeats the last ~43 ms. `openauto-patch/audio-silence.patch` plays silence instead.
- **Black MFD screen with a racing line (HDMI→VGA):** the adapter isn't locking onto the HDMI signal. `cat /proc/cmdline` must contain `video=HDMI-A-1:720x480@60i` and `drm.edid_firmware=HDMI-A-1:rpi480i27.bin`. Check with `sudo grep -h 'mode: "[0-9]' /sys/kernel/debug/dri/*/state`: the mode must be `720x480i` ending in `0x101a` (0x1000 = pixel doubling).
- **Picture position:** if the picture is cut off or shifted, change the `margin_*` values in `cmdline.txt` (same as the main project), or `MarginWidth`/`MarginHeight` in `openauto.ini`.

## Tests (no hardware)
```bash
cd androidauto && python3 -m unittest discover tests
```
