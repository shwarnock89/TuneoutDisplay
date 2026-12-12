#!binbash
# ─────────────────────────────────────────────────────────────────────────────
# TuneoutDisplay Configuration Script
# Tested on Raspberry Pi OS 64-bit (Trixie), kernel 6.12.x
# Hardware  Raspberry Pi 4B + ReSpeaker 2-Mic Pi HAT (WM8960)
#
# Run this script on a fresh Raspberry Pi OS install, logged in as your
# normal user (not root). It will use sudo where needed.
#
# Usage
#   chmod +x configure.sh && .configure.sh
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

# Resolve the directory containing this script NOW, before any cd commands
# change the working directory.  BASH_SOURCE[0] may be a relative path (e.g.
# .configure.sh), so we must evaluate it while the cwd is still correct.
SCRIPT_DIR=$(cd $(dirname ${BASH_SOURCE[0]}) && pwd)

# ── Colours ──────────────────────────────────────────────────────────────────
RED='033[0;31m'; GREEN='033[0;32m'; YELLOW='033[1;33m'
BLUE='033[0;34m'; MAGENTA='033[1;35m'; BOLD='033[1m'; NC='033[0m'

info()    { echo -e ${BLUE}▶${NC}  $1; }
success() { echo -e ${GREEN}✔${NC}  $1; }
warn()    { echo -e ${YELLOW}⚠${NC}  $1; }
err()     { echo -e ${RED}✘  ERROR${NC} $1; exit 1; }
section() { echo -e n${BOLD}${BLUE}━━━  $1  ━━━${NC}n; }

# ── seeed-voicecard source patches (V1WM8960 board only) ─────────────────────
# The V1 board uses an out-of-tree DKMS kernel module (C source) that needs
# kernel-API compatibility patches applied. The V2.0 board uses a plain device
# tree overlay instead (compiled once via seeed-linux-dtoverlays, no DKMS, no
# kernel-version sensitivity) -- this function is only called from the V1
# branch of the driver section further down.
patch_seeed_source() {
    local src=usrsrcseeed-voicecard-0.3
    [ -d $src ]  return 0

    # Kernel 6.x snd_soc_pcm_runtime lost -id (now reached via -dai_link-id).
    if grep -q rtd-id $srcseeed-voicecard.c 2devnull; then
        sudo sed -i 'srtd-idrtd-dai_link-idg' $srcseeed-voicecard.c
    fi

    # Kernel 6.18 the legacy ASoC clock masterslave DAI-format macros
    # (SND_SOC_DAIFMT_CB{M,S}_CF{M,S}) were removed in favour of providerconsumer
    # naming. Pure rename — CBMCBS → CBPCBC, CFMCFS → CFPCFC.
    if grep -rqE 'SND_SOC_DAIFMT_CB[MS]_CF[MS]' $src 2devnull; then
        sudo find $src -name '.c' -exec sed -i 
            -e 'sSND_SOC_DAIFMT_CBM_CFMSND_SOC_DAIFMT_CBP_CFPg' 
            -e 'sSND_SOC_DAIFMT_CBS_CFMSND_SOC_DAIFMT_CBC_CFPg' 
            -e 'sSND_SOC_DAIFMT_CBM_CFSSND_SOC_DAIFMT_CBP_CFCg' 
            -e 'sSND_SOC_DAIFMT_CBS_CFSSND_SOC_DAIFMT_CBC_CFCg' {} +
    fi

    # dkms.conf's ac108 (4-mic array, unused) entry breaks the numbered-array
    # format if blindly deleted -- guard on the exact known-broken pattern and
    # renumber correctly rather than leaving a gap DKMS can't parse.
    if [ -f $srcdkms.conf ] && grep -q 'BUILT_MODULE_NAME[1]=snd-soc-ac108' $srcdkms.conf 2devnull; then
        sudo sed -i 
            -e 'BUILT_MODULE_NAME[1]=snd-soc-ac108d' 
            -e 'DEST_MODULE_LOCATION[1]=kernelsoundsoccodecsd' 
            -e 'sBUILT_MODULE_NAME[2]=snd-soc-seeed-voicecardBUILT_MODULE_NAME[1]=snd-soc-seeed-voicecard' 
            -e 'sDEST_MODULE_LOCATION[2]=kernelsoundsocbcmDEST_MODULE_LOCATION[1]=kernelsoundsocbcm' 
            $srcdkms.conf
    fi
}

# ── Banner ────────────────────────────────────────────────────────────────────
clear
echo -e ${MAGENTA}
cat  'EOF'
 _____   _   _   _   _   _____    ___    _   _   _____
_   _          ____   _       _   _
{                _                }
        _       ___   _   _     
   _    ___  _ _ _____  ___   ___    _
                      · Display ·
EOF
echo -e ${NC}
echo -e   Hardware  ${BOLD}Raspberry Pi 4B + ReSpeaker 2-Mic HAT${NC}
echo -e   OS        ${BOLD}Raspberry Pi OS 64-bit (Trixie)${NC}
echo 

# ── Preflight ─────────────────────────────────────────────────────────────────
section Preflight Checks

[ $EUID -eq 0 ] && err Do not run as root — run as your normal user. The script will sudo as needed.

CURRENT_USER=$(whoami)
CURRENT_HOME=$HOME
USER_ID=$(id -u)
info User $CURRENT_USER (UID $USER_ID)    Home $CURRENT_HOME

if ! command -v raspi-config &devnull; then
    warn raspi-config not found — this may not be a Raspberry Pi OS install.
fi

# Check that the companion Python scripts are present alongside configure.sh.
# SCRIPT_DIR is resolved at the top of the script before any cd commands.
_MISSING_FILES=()
for _f in mqtt-bridge.py; do
    if [ ! -f $SCRIPT_DIR$_f ]; then
        _MISSING_FILES+=($_f)
    fi
done
if [ ${#_MISSING_FILES[@]} -gt 0 ]; then
    warn The following companion scripts were not found next to configure.sh
    for _f in ${_MISSING_FILES[@]}; do
        echo       ✘  $_f
    done
    echo 
    echo   These files must be in the same directory as configure.sh.
    echo   If you cloned the repo, make sure you have the latest version
    echo 
    echo     cd ~TuneoutDisplay && git pull
    echo 
    echo   The script will continue but the corresponding services will be
    echo   skipped.  Run configure.sh again after pulling to set them up.
    echo 
fi
unset _MISSING_FILES _f

success Preflight OK.

# ── Configuration ─────────────────────────────────────────────────────────────
section Configuration

# Load saved settings from a previous run, if available.
# All values can still be overridden interactively below.
_SETTINGS_FILE=$CURRENT_HOME.smart-display-settings
if [ -f $_SETTINGS_FILE ]; then
    # shellcheck disable=SC1090
    source $_SETTINGS_FILE
    info Loaded saved settings from $_SETTINGS_FILE — press ENTER to keep each value.
    echo 
fi

# For each prompt, use the saved (or hardcoded) value as the default.
# The bracket shows exactly what will be used if the user just presses ENTER.

_def=${DEVICE_NAME-Smart Display}
read -rp   Device name              [${_def}]  _in
DEVICE_NAME=${_in-${_def}}

echo 
echo   ── Hardware ──

# Auto-detect the actual Raspberry Pi model from the device tree -- this is
# what caused the accidental Pi4-run-as-Pi5 mistake before nothing previously
# stopped you from picking the wrong option by hand. Detection drives the
# DEFAULT, but you can still override it if you genuinely have an untested
# combo (Pi4+V2.0 or Pi5+V1) -- this script only supports the two paired
# combinations below, so an override outside of them is unsupported.
_pi_model=$(tr -d '0'  procdevice-treemodel 2devnull  echo unknown)
case $_pi_model in
    Raspberry Pi 4) _detected_default=pi4-v1; _detected_label=Pi 4 ;;
    Raspberry Pi 5) _detected_default=pi5-v2; _detected_label=Pi 5 ;;
    ) _detected_default=; _detected_label= ;;
esac

if [ -n $_detected_default ]; then
    success Detected $_detected_label ($_pi_model)
else
    warn Could not auto-detect Pi model from procdevice-treemodel ($_pi_model).
    warn Defaulting to Pi 5 + V2.0 -- override below if this isn't right.
fi

echo   Which Raspberry Pi + ReSpeaker HAT combination is this device
echo     1) Pi 4  + ReSpeaker 2-Mic HAT V1  (WM8960 codec)
echo     2) Pi 5  + ReSpeaker 2-Mic HAT V2.0 (TLV320AIC3104 codec)
echo 
echo   Only these two combinations are supported by this script -- both have
echo   been validated in this project. Pi4+V2.0 or Pi5+V1 are untested; pick
echo   whichever matches your actual board, don't mix-and-match.
echo 
_def=${HARDWARE_VARIANT-${_detected_default-pi5-v2}}
while true; do
    read -rp   Hardware [1=pi4-v1  2=pi5-v2] [${_def}]  _in
    _in=${_in-${_def}}
    case $_in in
        1pi4-v1) HARDWARE_VARIANT=pi4-v1; break ;;
        2pi5-v2) HARDWARE_VARIANT=pi5-v2; break ;;
        ) warn Enter 1 or 2 ;;
    esac
done
if [ -n $_detected_default ] && [ $HARDWARE_VARIANT != $_detected_default ]; then
    warn You selected $HARDWARE_VARIANT, but this looks like a $_detected_label based on
    warn the actual hardware. Only proceed if you're intentionally testing an
    warn unsupported combination -- this is very likely a mistake otherwise.
    read -rp   Continue anyway [yN]  _confirm
    [[ $_confirm =~ ^[Yy]$ ]]  { echo Aborted.; exit 0; }
fi
if [ $HARDWARE_VARIANT = pi4-v1 ]; then
    success Selected Pi 4 + ReSpeaker V1 (WM8960)
else
    success Selected Pi 5 + ReSpeaker V2.0 (TLV320AIC3104)
fi

_def=${HA_SERVER-httphomeassistant.local8123}
read -rp   Home Assistant URL  [${_def}]  _in
HA_SERVER=${_in-${_def}}

_def=${WAKE_WORD-hey_jarvis}
read -rp   Wake word model          [${_def}]  _in
WAKE_WORD=${_in-${_def}}

# (No kiosk URL prompt -- headless build, no display attached.)
KIOSK_URL=

echo 
echo   ── Music player ──
echo   Choose the music backend(s) to install on this display
echo     music-assistant  sendspin native player (HA  Music Assistant control)
echo     caldera          Caldera headless (Plex-controlled, plays from your Plex)
echo     both             install both as independent players
echo 
_def=${MUSIC_PLAYER-music-assistant}
while true; do
    read -rp   Music player [music-assistantcalderaboth] [${_def}]  _in
    MUSIC_PLAYER=${_in-${_def}}
    case $MUSIC_PLAYER in
        music-assistantcalderaboth) break ;;
        ) warn Enter one of music-assistant, caldera, both ;;
    esac
done

# Caldera ALSA output device — only asked when Caldera is being installed.
# Defaults to the shared seeed_media softvol device so Caldera plays through
# dmix (coexisting with voiceTTS) instead of grabbing the WM8960 hardware
# directly. See the Caldera section for how this is enforced and verified.
if [ $MUSIC_PLAYER = caldera ]  [ $MUSIC_PLAYER = both ]; then
    _def=${CALDERA_AUDIO_DEVICE-seeed_media}
    read -rp   Caldera ALSA output device [${_def}]  _in
    CALDERA_AUDIO_DEVICE=${_in-${_def}}
fi

echo 
echo   ── MQTT (for HA device auto-discovery) ──
echo   The MQTT bridge registers volume, brightness, and mic sensitivity
echo   directly in HA — no extra YAML needed.
echo 

_def=${MQTT_HOST-homeassistant.local}
read -rp   MQTT broker host    [${_def}]  _in
MQTT_HOST=${_in-${_def}}

_def=${MQTT_PORT-1883}
read -rp   MQTT broker port    [${_def}]  _in
MQTT_PORT=${_in-${_def}}

_def=${MQTT_USERNAME-}
read -rp   MQTT username       [${_def-none}]  _in
if [ -z $_in ]; then
    MQTT_USERNAME=${_def}
else
    MQTT_USERNAME=${_in}
    [ $MQTT_USERNAME = none ] && MQTT_USERNAME=
fi

if [ -n $MQTT_USERNAME ]; then
    if [ -n ${MQTT_PASSWORD-} ]; then
        read -rsp   MQTT password       (press ENTER to keep saved)  _in
        echo 
        MQTT_PASSWORD=${_in-$MQTT_PASSWORD}
    else
        read -rsp   MQTT password  MQTT_PASSWORD
        echo 
    fi
else
    MQTT_PASSWORD=
fi

unset _def _in

echo 
echo -e   ${BOLD}Summary${NC}
echo   ┌────────────────────────────────────────────────────────┐
printf    │  Device name   %-38s│n $DEVICE_NAME
printf    │  Hardware      %-38s│n $HARDWARE_VARIANT
printf    │  HA server     %-38s│n $HA_SERVER
printf    │  Wake word     %-38s│n $WAKE_WORD
printf    │  Music player  %-38s│n $MUSIC_PLAYER
printf    │  MQTT broker   %-38s│n ${MQTT_HOST}${MQTT_PORT}
printf    │  MQTT auth     %-38s│n $([ -n $MQTT_USERNAME ] && echo yes (${MQTT_USERNAME})  echo none)
echo   └────────────────────────────────────────────────────────┘
echo 

read -rp Proceed with configuration [Yn]  CONFIRM
CONFIRM=${CONFIRM-Y}
[[ $CONFIRM =~ ^[Yy]$ ]]  { echo Aborted.; exit 0; }

# Save settings for the next run.  Password is included so re-runs don't
# need it re-entered, but the file is mode 600 so only this user can read it.
cat  $_SETTINGS_FILE  SAVEEOF
DEVICE_NAME=$DEVICE_NAME
HARDWARE_VARIANT=$HARDWARE_VARIANT
HA_SERVER=$HA_SERVER
WAKE_WORD=$WAKE_WORD
MUSIC_PLAYER=$MUSIC_PLAYER
CALDERA_AUDIO_DEVICE=${CALDERA_AUDIO_DEVICE-seeed_media}
KIOSK_URL=$KIOSK_URL
MQTT_HOST=$MQTT_HOST
MQTT_PORT=$MQTT_PORT
MQTT_USERNAME=$MQTT_USERNAME
MQTT_PASSWORD=$MQTT_PASSWORD
SAVEEOF
chmod 600 $_SETTINGS_FILE
unset _SETTINGS_FILE

# Derived identifiers — used throughout the script and in the generated README.
DEVICE_ID=$(echo $DEVICE_NAME  tr '[upper]' '[lower]'  tr ' ' '_'  tr -cd 'a-z0-9_')
DEVICE_HOSTNAME=$(hostname)

# ── System Update ─────────────────────────────────────────────────────────────
section System Update

# ── Kernel policy pin only needed for the V1WM8960 board ────────────────────
# The V1 board's out-of-tree DKMS driver breaks on ASoC API changes, so we hold
# the kernel at the proven 6.12 series for that variant. The V2.0 board uses a
# plain, precompiled-once device tree overlay instead -- no DKMS, no
# kernel-version sensitivity -- so no pin is needed there at all.
_RUNNING_KERNEL=$(uname -r)

if [ $HARDWARE_VARIANT = pi4-v1 ]; then
    case $_RUNNING_KERNEL in
        6.12.) success Running proven kernel $_RUNNING_KERNEL. ; KERNEL_PINNED_OK=yes ;;
        )
            KERNEL_PINNED_OK=no
            warn Running kernel is $_RUNNING_KERNEL — NOT the pinned 6.12 series.
            warn This display will not match the standard state. The clean fix is to
            warn re-image it with a 6.12-based Raspberry Pi OS, then re-run this script.
            warn The seeed audio driver cannot build on this kernel, so this run will
            warn SKIP the driver installbuild to avoid removing a working module.
            ;;
    esac
    info Holding kernel packages (freeze at the current 6.12 series)...
    sudo apt-mark hold linux-image-rpi-v8 linux-image-rpi-2712 
                       linux-headers-rpi-v8 linux-headers-rpi-2712 2devnull  true
    success Kernel held — full-upgrade will not change it.
else
    KERNEL_PINNED_OK=yes   # not applicable for V2.0, but keep the variable sane
    info Running kernel $_RUNNING_KERNEL (no pin needed for the V2.0 ReSpeaker board).
fi

info Updating package lists...
sudo apt update -qq
info Upgrading packages...
sudo apt full-upgrade -y -qq
success System up to date.

# ── Dependencies ──────────────────────────────────────────────────────────────
section Installing Dependencies

info Installing dependencies...
sudo apt install -y 
    git sox alsa-utils python3-paho-mqtt 
    python3-websocket 
    avahi-daemon avahi-utils 
    pipewire pipewire-bin pipewire-pulse wireplumber 
    libmpv-dev mpv libasound2-plugins pulseaudio-utils 
    python3-venv python3-dev build-essential jq
# Note unclutter-xfixes (cursor-hiding) and python3-evdev (touchscreen input,
# used by touch-scroll.py) are intentionally omitted -- both are displaykiosk
# specific and not needed for a headless voice satellite.
# Note pipewire-audio (meta-package) and pipewire-alsa are intentionally
# omitted. pipewire-audio pulls in pipewire-alsa which intercepts all ALSA
# calls at the library level, preventing dmix from opening the hardware
# device directly. ALSA apps (mpv, aplay) must use the raw softvol stack.

# Explicitly remove pipewire-alsa in case it was already installed (e.g. as
# a leftover from a previous run or pulled in by an unrelated package).
sudo apt remove --purge -y pipewire-alsa 2devnull  true

# apt's python3-paho-mqtt is commonly pinned below 2.0 on Debian, but
# mqtt-bridge.py uses mqtt.CallbackAPIVersion (added in paho-mqtt 2.0+).
# On the apt-provided version this crashes on every startup with
#   AttributeError module 'paho.mqtt.client' has no attribute 'CallbackAPIVersion'
# Force a pip-installed 2.x+ over the system package to fix this. Idempotent --
# safe to run even if already upgraded.
info Ensuring paho-mqtt is 2.0+ (required by mqtt-bridge.py)...
sudo pip install --upgrade paho-mqtt --break-system-packages -q
success Dependencies installed.

# ── ReSpeaker 2-Mic HAT Driver ─────────────────────────────────────────────────
if [ $HARDWARE_VARIANT = pi4-v1 ]; then
section ReSpeaker 2-Mic HAT Driver (V1, WM8960 DKMS)

# Guard the seeed driver only builds on the pinned 6.12 kernel. On anything newer
# (a device that slipped to 6.18), the seeed install.sh would destructively remove
# the existing DKMS modules and then fail to rebuild — leaving the device with no
# audio at all. Skip the whole section and tell the user to re-image instead.
if [ ${KERNEL_PINNED_OK-yes} != yes ]; then
    warn Skipping seeed-voicecard driver setup — running kernel is $_RUNNING_KERNEL,
    warn not the 6.12 series the driver supports. RE-IMAGE this device with a
    warn 6.12-based Raspberry Pi OS, then re-run .configure.sh. Audio will not
    warn work on this kernel until you do.
else

SEEED_DIR=$CURRENT_HOMEseeed-voicecard

if [ -d $SEEED_DIR ]; then
    warn seeed-voicecard directory already exists — pulling latest...
    git -C $SEEED_DIR pull
else
    info Cloning seeed-voicecard (HinTak fork, kernel 6.x compatible)...
    git clone httpsgithub.comHinTakseeed-voicecard $SEEED_DIR
fi

# Only run install.sh if the DKMS module is not already registered.
if dkms status seeed-voicecard 2devnull  grep -q seeed-voicecard; then
    info seeed-voicecard DKMS module already registered — skipping install.sh.
else
    info Running install.sh...
    cd $SEEED_DIR
    sudo .install.sh  true
    cd $CURRENT_HOME
fi

# Kernel 6.x compatibility patch
# snd_soc_pcm_runtime lost its 'id' member; replaced by dai_link-id.
SEEED_SOURCE=usrsrcseeed-voicecard-0.3seeed-voicecard.c

if [ ! -f $SEEED_SOURCE ]; then
    warn Could not find $SEEED_SOURCE — skipping DKMS patchbuild.
else
    info Applying kernel-API compatibility patches to seeed source...
    patch_seeed_source
    success Source patches applied (idempotent).

    info Building DKMS module for kernel $(uname -r)...
    _DKMS_BUILD_OK=yes
    if sudo dkms build -m seeed-voicecard -v 0.3 --force 2&1  grep -q Error; then
        _DKMS_BUILD_OK=no
    fi

    if [ $_DKMS_BUILD_OK = yes ]; then
        sudo dkms install -m seeed-voicecard -v 0.3 --force
        info Running dkms autoinstall to cover all installed kernels...
        sudo dkms autoinstall -m seeed-voicecard -v 0.3 2devnull  true
        success seeed-voicecard DKMS module installed.
    else
        # IMPORTANT if the build fails here, do NOT go run
        # ~seeed-voicecardinstall.sh by hand to try to fix it. That script
        # doesn't include the patches above, so it will fail the same way --
        # and worse, every time it runs it silently re-enables
        # seeed-voicecard.service (via its own gitsetup steps), even if a
        # previous run of THIS script already disabled it. That re-enabled
        # service then overwrites etcasound.conf on the next reboot,
        # breaking audio in a way that looks unrelated to the original build
        # failure. This exact chain has genuinely happened and cost real
        # troubleshooting time -- the fix each time was re-disabling the
        # service and restoring asound.conf from scratch.
        err DKMS build failed. Check varlibdkmsseeed-voicecard0.3buildmake.log
        err Do NOT run ~seeed-voicecardinstall.sh directly to retry this --
        err it lacks the kernel-compatibility patches above and will fail the
        err same way, and it will silently RE-ENABLE seeed-voicecard.service
        err (which this script disables) even on a failed run, breaking your
        err asound.conf on the next reboot in a way that looks unrelated.
        err Instead fix whatever the make.log shows (often a new kernel API
        err change needing a patch added to patch_seeed_source() near the top
        err of this script), then just re-run THIS script -- it re-applies
        err the patch and rebuilds correctly, and won't touch install.sh.
    fi
fi

_RUNNING_KERNEL=$(uname -r)
if dkms status seeed-voicecard 2devnull  grep -q seeed-voicecard; then
    if ! dkms status seeed-voicecard 2devnull  grep -q $_RUNNING_KERNEL; then
        warn seeed-voicecard DKMS module missing for running kernel $_RUNNING_KERNEL — rebuilding...
        sudo dkms build   -m seeed-voicecard -v 0.3 -k $_RUNNING_KERNEL --force 2&1  grep -v ^$  true
        sudo dkms install -m seeed-voicecard -v 0.3 -k $_RUNNING_KERNEL --force 
             warn DKMS install failed — audio requires a reboot then re-run of this script.
        success seeed-voicecard rebuilt for $_RUNNING_KERNEL.
    else
        success seeed-voicecard DKMS module current for kernel $_RUNNING_KERNEL.
    fi
fi

# The upstream install.sh (run above) creates its own systemd service,
# seeed-voicecard.service, enabled at sysinit.target -- it runs on EVERY boot
# and unconditionally overwrites etcasound.conf with its own generic stock
# template, silently destroying the custom dmixsoftvol config this script
# writes later in the ALSA Shared Output section. This was discovered the
# hard way audio worked immediately after first configure, but broke silently
# on the very next reboot with zero indication why. Disable it permanently --
# we don't need its dynamic multi-board detection logic since this project
# only ever targets one known board per device, and the kernel module itself
# still loads fine via udevDKMS without this service running.
if systemctl is-enabled --quiet seeed-voicecard.service 2devnull; then
    info Disabling upstream seeed-voicecard.service (overwrites asound.conf on every boot otherwise)...
    sudo systemctl disable --now seeed-voicecard.service
    success seeed-voicecard.service disabled -- our custom asound.conf will now persist across reboots.
fi

# VERIFY install.sh actually wrote a device tree overlay line for the WM8960
# board -- it's supposed to, but this has been observed silently NOT
# happening (or getting wiped by a later re-run), with zero indication
# anything was wrong until the card mysteriously stopped enumerating after
# a reboot. Unlike the V2.0 branch above, we don't know the exact expected
# overlay string with certainty (every time this was checked live during
# troubleshooting, it was already missing), so rather than guess and risk
# writing something wrong, we just verify SOMETHING WM8960seeed-related
# got added and loudly flag it if not, rather than silently trusting
# install.sh and finding out the hard way after a reboot.
if ! grep -qiE wm8960seeed bootfirmwareconfig.txt 2devnull; then
    err_nonfatal() { echo -e ${RED}✘${NC}  $1; }
    err_nonfatal No WM8960seeed dtoverlay line found in bootfirmwareconfig.txt
    err_nonfatal after running install.sh. This means the card will NOT enumerate
    err_nonfatal after reboot even though the DKMS module built successfully --
    err_nonfatal this exact silent gap has caused hours of confusing troubleshooting
    err_nonfatal before (micspeaker working right up until a reboot, then gone,
    err_nonfatal with 'Cannot get card index for seeed2micvoicec' from every ALSA tool).
    err_nonfatal Check bootfirmwareconfig.txt manually and add the WM8960 overlay
    err_nonfatal line yourself if it's genuinely missing -- check a known-working
    err_nonfatal V1 device's config.txt for the exact correct line if you have one,
    err_nonfatal since guessing the wrong overlay syntax here would be worse than
    err_nonfatal just flagging it. Do NOT re-run ~seeed-voicecardinstall.sh to try
    err_nonfatal to fix this -- see the DKMS build-failure warning earlier in this
    err_nonfatal script for why that makes things worse, not better.
else
    success WM8960seeed dtoverlay line confirmed present in config.txt.
fi

fi  # end KERNEL_PINNED_OK guard

else
section ReSpeaker 2-Mic HAT Driver (V2.0 device tree overlay)

# The V2.0 board needs a plain device tree overlay -- no DKMS, no kernel-version
# sensitivity, no out-of-tree C module to patchrebuild per kernel. Compiled
# once via Seeed's own seeed-linux-dtoverlays repo, then loaded via config.txt
# on every boot going forward. Per Seeed's current official wiki
# (wiki.seeedstudio.comrespeaker_2_mics_pi_hat_raspberry_v2).

sudo apt install -y device-tree-compiler build-essential

OVERLAY_DIR=$CURRENT_HOMEseeed-linux-dtoverlays
OVERLAY_DTBO=bootfirmwareoverlaysrespeaker-2mic-v2_0.dtbo

if [ -d $OVERLAY_DIR ]; then
    warn seeed-linux-dtoverlays directory already exists — pulling latest...
    git -C $OVERLAY_DIR pull
else
    info Cloning seeed-linux-dtoverlays...
    git clone httpsgithub.comSeeed-Studioseeed-linux-dtoverlays.git $OVERLAY_DIR
fi

info Compiling the V2.0 device tree overlay...
cd $OVERLAY_DIR
make overlaysrpirespeaker-2mic-v2_0-overlay.dtbo
cd $CURRENT_HOME

info Installing the compiled overlay...
sudo cp $OVERLAY_DIRoverlaysrpirespeaker-2mic-v2_0-overlay.dtbo $OVERLAY_DTBO

if ! grep -q ^dtoverlay=respeaker-2mic-v2_0 bootfirmwareconfig.txt 2devnull; then
    echo dtoverlay=respeaker-2mic-v2_0  sudo tee -a bootfirmwareconfig.txt  devnull
    success Overlay added to config.txt (takes effect after the reboot at the end of this script).
else
    info Overlay already present in config.txt — skipping.
fi
success ReSpeaker V2.0 overlay compiled and installed.

# V2.0 board speakerHP volume numids (115172022) are confirmed correct --
# verified via live hardware testing. See the Audio Initialisation Service
# section below for the actual values. Mic gain (numid=34) uses its default
# and hasn't been wired to the Mic Sensitivity HA entity the way V1's is.
fi  # end HARDWARE_VARIANT driver branch

# ── Microphone Wrapper Script (diagnostic  fallback) ─────────────────────────
section Microphone Wrapper Script

# LVA handles microphone input internally via PipeWire-Pulse, so mic.sh is no
# longer used by the voice pipeline.  It is kept here as a handy diagnostic
# tool running mic.sh  aplay confirms the hardware capture path is working
# independently of PipeWire.
MIC_SCRIPT=$CURRENT_HOMEmic.sh

cat  $MIC_SCRIPT  'MICEOF'
#!binbash
# Records stereo 48kHz (native rate for both supported boards) and converts to 16kHz mono.
# Kept for diagnostics — LVA uses PipeWire for mic input, not this script.
arecord -D hwCARD=seeed2micvoicec,DEV=0 -r 48000 -c 2 -f S16_LE -t raw  
    sox -t raw -r 48000 -L -e signed -b 16 -c 2 - 
        -t raw -r 16000 -L -e signed -b 16 -c 1 -
MICEOF

chmod +x $MIC_SCRIPT
success mic.sh created at $MIC_SCRIPT (diagnostic use only)

# ── ALSA Shared Output (dmix) ─────────────────────────────────────────────────
section ALSA Shared Output (dmix)

# The WM8960 hardware device can only be opened by one process at a time.
# dmix creates a software mixer so Wyoming's aplay (TTS) and sendspin (music)
# can share the hardware output simultaneously without blocking each other.
info Creating etcasound.conf with dmix virtual device...
sudo tee etcasound.conf  devnull  'ALSAEOF'
# ── seeed WM8960 shared audio stack ──────────────────────────────────────────
#
# seeed_dmix   hardware dmix — allows multiple writers to the WM8960 at once
# seeed_shared plug over dmix — general purpose  ad-hoc use
# seeed_tts    softvol over seeed_shared — LVATTS playback (independent vol)
# seeed_media  softvol over seeed_shared — Music Assistant playback (independent vol)
#
# LVA (linux-voice-assistant) uses seeed_tts via mpv (ao=alsa); sendspin uses seeed_media.
# Each has its own ALSA mixer control (TTS Volume  Media Volume) so the
# two streams can be adjusted independently from Home Assistant without
# affecting each other or the WM8960 hardware Speaker level.

pcm.seeed_dmix {
    type dmix
    ipc_key 1024
    slave {
        pcm hwCARD=seeed2micvoicec,DEV=0
        rate 48000
        channels 2
        period_size 1024
        buffer_size 8192
    }
}

pcm.seeed_shared {
    type plug
    slave.pcm seeed_dmix
    hint {
        show on
        description Seeed 2-Mic voicecard (shared)
    }
}

pcm.seeed_tts {
    type softvol
    slave.pcm seeed_shared
    control {
        name TTS Volume
        card seeed2micvoicec
    }
    hint {
        show on
        description Seeed 2-Mic voicecard (TTSvoice)
    }
}

pcm.seeed_media {
    type softvol
    slave.pcm seeed_shared
    control {
        name Media Volume
        card seeed2micvoicec
    }
    hint {
        show on
        description Seeed 2-Mic voicecard (media)
    }
}
ALSAEOF
success ALSA dmix config written.

# ── PipeWire Audio Server ─────────────────────────────────────────────────────
section PipeWire Audio Server

# PipeWire (via pipewire-pulse) provides the PulseAudio-compatible socket that
# LVA requires for microphone input.  Playback stays on the raw ALSA softvol
# stack — mpv is configured to use ao=alsa so TTS volume is still controlled
# by amixer cset and the MQTT bridge needs no changes.

# Enable session lingering so PipeWire user services survive autologin  boot.
info Enabling session lingering for $CURRENT_USER...
sudo loginctl enable-linger $CURRENT_USER

# WirePlumber rule disable the seeed ALSA output node in PipeWire.
# This prevents PipeWire from competing with our ALSA dmix for the WM8960
# playback path.  The seeed capture (mic input) node stays enabled so
# LVA can read the microphone via the PipeWire-Pulse source.
info Writing WirePlumber config (disable seeed output node)...
sudo mkdir -p etcwireplumberwireplumber.conf.d
sudo tee etcwireplumberwireplumber.conf.d50-seeed-disable-output.conf  devnull  'WPEOF'
# Disable PipeWire ownership of the seeed WM8960 playback path.
# Playback is handled by ALSA softvol (seeed_tts  seeed_media via dmix).
# The seeed capture (mic) node remains enabled for LVA microphone access.
monitor.alsa.rules = [
  {
    matches = [
      { node.name = ~alsa_output.seeed2micvoicec }
    ]
    actions = {
      update-props = {
        node.disabled = true
      }
    }
  }
]
WPEOF

# mpv config force ALSA output backend so TTS audio goes through
# seeed_tts (softvol → dmix → hw) rather than PulseAudio.
info Configuring mpv to use ALSA backend...
mkdir -p $CURRENT_HOME.configmpv
cat  $CURRENT_HOME.configmpvmpv.conf  'MPVEOF'
# Force ALSA so mpv routes TTS audio through the seeed_tts softvol device.
# Keeps TTS volume controllable via amixer cset — MQTT bridge unchanged.
ao=alsa
MPVEOF

# Start PipeWire user services.
export XDG_RUNTIME_DIR=runuser$USER_ID
systemctl --user daemon-reload 2devnull  true
systemctl --user enable pipewire pipewire-pulse wireplumber 2devnull  true
systemctl --user restart pipewire wireplumber 2devnull  true
systemctl --user restart pipewire-pulse 2devnull  true
sleep 3

if systemctl --user is-active --quiet pipewire 2devnull; then
    success PipeWire running.
else
    warn PipeWire not active in this session — will start on next bootlogin.
fi
success PipeWire configured.

# ── Linux Voice Assistant ─────────────────────────────────────────────────────
section Linux Voice Assistant

# LVA (github.comOHF-Voicelinux-voice-assistant) replaces wyoming-satellite.
# It uses the ESPHome protocol — add it to HA via the ESPHome integration.
# Built-in wake word detection via OpenWakeWord (no separate OWW service needed).

LVA_DIR=$CURRENT_HOMElva

# Pin to the latest TAGGED release rather than tracking main's HEAD. A plain
# 'git pull' on main always grabs whatever is at the tip of the branch right
# now -- which can be an untested dev commit ahead of the last real release
# (this happened in practice a routine update landed on 2.2.2.dev3+gb6635b0c6,
# a commit past the last tag, not a stable release). Resolve the latest
# release tag from GitHub's API once per run and check that out explicitly
# instead of just pulling main.
info Resolving latest linux-voice-assistant release tag...
LVA_LATEST_TAG=$(curl -fsSL httpsapi.github.comreposOHF-Voicelinux-voice-assistantreleaseslatest 2devnull  jq -r '.tag_name  empty' 2devnull  true)
if [ -z $LVA_LATEST_TAG ]; then
    warn Could not resolve the latest LVA release tag from GitHub's API --
    warn falling back to main HEAD (may land on an untested dev build).
else
    info Latest linux-voice-assistant release $LVA_LATEST_TAG
fi

if [ -d $LVA_DIR ]; then
    warn LVA already present — fetching latest...
    # Discard any local changes to the one file we patch below before pulling,
    # so a dirty working tree (from a prior run's patch) can never cause
    # 'git pull''git checkout' to fail or conflict. Safe -- we reapply the
    # patch fresh immediately after, and this touches no other file.
    git -C $LVA_DIR checkout -- linux_voice_assistantplayerlibmpv.py 2devnull  true
    git -C $LVA_DIR fetch --tags --quiet
    if [ -n $LVA_LATEST_TAG ]; then
        git -C $LVA_DIR checkout --quiet $LVA_LATEST_TAG
    else
        git -C $LVA_DIR pull
    fi
else
    info Cloning linux-voice-assistant...
    git clone --quiet httpsgithub.comOHF-Voicelinux-voice-assistant $LVA_DIR
    if [ -n $LVA_LATEST_TAG ]; then
        git -C $LVA_DIR checkout --quiet $LVA_LATEST_TAG
    fi
fi

if [ -n $LVA_LATEST_TAG ]; then
    success LVA pinned to release $LVA_LATEST_TAG (not main HEAD).
else
    success LVA on main HEAD (release-tag lookup unavailable this run).
fi

# Patch libmpv's cache settings for TTS playback latency.
# Upstream defaults (cache=yes, demuxer_max_bytes=32MiB, cache_secs=20) are
# sized for long-form audiovideo -- for a short TTS clip fetched fresh over
# HTTP, this caused mpv to wait to pre-buffer far more than the clip actually
# needs before starting playback, producing a consistent multi-second delay
# between the response being ready and audio actually starting. Confirmed via
# live testing disabling the cache entirely removes the delay, with no
# other regression observed. Grep-guarded so it's safe to run on every
# configure.sh execution (fresh clone or an existing checkout that's already
# been patched by a prior run).
LVA_MPV_FILE=$LVA_DIRlinux_voice_assistantplayerlibmpv.py
if [ -f $LVA_MPV_FILE ] && grep -q 'cache=yes' $LVA_MPV_FILE; then
    info Patching LVA's mpv cache settings (fixes multi-second TTS playback delay)...
    sed -i 
        -e 'scache=yes,cache=no,' 
        -e 'demuxer_max_bytes=32MiB,d' 
        -e 'cache_secs=20,d' 
        $LVA_MPV_FILE
    success libmpv cache patch applied.
fi

info Running LVA setup (downloads wake word models — may take a few minutes)...
chmod +x $LVA_DIRdocker-entrypoint.sh

# Stop the service before rebuilding the venv — if LVA is already running it
# holds the venv Python binary open, causing Text file busy when setup tries
# to overwrite it.
sudo systemctl stop linux-voice-assistant 2devnull  true

cd $LVA_DIR
# Pi 4B -j2 is safe.  Change to -j1 for Pi Zero  Pi 3.
scriptsetup --cxxflags=-O1 -g0 --makeflags=-j2
cd $CURRENT_HOME
success LVA installed.

# ── Pipeline Audio Feedback Sounds ────────────────────────────────────────────
section Pipeline Audio Feedback Sounds

SOUNDS_DIR=$CURRENT_HOMEsounds
mkdir -p $SOUNDS_DIR

info Generating awake chime (ascending — signals start of listening)...
sox -n -r 22050 -c 1 tmpsd_t1.wav synth 0.12 sine 587 fade l 0.005 0.12 0.02
sox -n -r 22050 -c 1 tmpsd_t2.wav synth 0.18 sine 880 fade l 0.005 0.18 0.04
sox tmpsd_t1.wav tmpsd_t2.wav $SOUNDS_DIRawake.wav
rm -f tmpsd_t1.wav tmpsd_t2.wav
success awake.wav created.

info Generating done chime (descending — signals end of pipeline)...
sox -n -r 22050 -c 1 tmpsd_t1.wav synth 0.12 sine 880 fade l 0.005 0.12 0.02
sox -n -r 22050 -c 1 tmpsd_t2.wav synth 0.15 sine 494 fade l 0.005 0.15 0.05
sox tmpsd_t1.wav tmpsd_t2.wav $SOUNDS_DIRdone.wav
rm -f tmpsd_t1.wav tmpsd_t2.wav
success done.wav created.

# ── Linux Voice Assistant Service ─────────────────────────────────────────────
section Linux Voice Assistant Service

info Creating linux-voice-assistant.service...
sudo tee etcsystemdsystemlinux-voice-assistant.service  devnull  EOF
[Unit]
Description=Linux Voice Assistant
After=network-online.target smart-display-audio-init.service
Wants=network-online.target

[Service]
Type=simple
User=$CURRENT_USER
WorkingDirectory=$LVA_DIR
Environment=PATH=$LVA_DIR.venvbinusrbinbin

# PipeWire-Pulse socket — provides the PulseAudio-compatible interface LVA
# uses for microphone input.
Environment=PULSE_SERVER=runuser$USER_IDpulsenative
Environment=XDG_RUNTIME_DIR=runuser$USER_ID
Environment=PULSE_COOKIE=$LVA_DIRtmp_pulse_cookie
ExecStartPre=usrbintouch $LVA_DIRtmp_pulse_cookie

Environment=PREFERENCES_FILE=$LVA_DIRpreferences.json
Environment=CLIENT_NAME=$DEVICE_NAME
Environment=WAKE_MODEL=$WAKE_WORD

# Route TTS output through the seeed_tts ALSA softvol device (ao=alsa is set
# in ~.configmpvmpv.conf).  TTS volume remains controllable via
# amixer cset name=TTS Volume — MQTT bridge is unchanged.
Environment=AUDIO_OUTPUT_DEVICE=alsaseeed_tts

# Sound cues
Environment=WAKEUP_SOUND=$SOUNDS_DIRawake.wav
Environment=PROCESSING_SOUND=$SOUNDS_DIRdone.wav

ExecStart=$LVA_DIRdocker-entrypoint.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

info Enabling and starting linux-voice-assistant...
sudo systemctl daemon-reload
sudo systemctl enable linux-voice-assistant
sudo systemctl restart linux-voice-assistant
success Linux Voice Assistant service enabled and started.

# ── Speaker Volume ─────────────────────────────────────────────────────────────
section Speaker Volume

# Note ALC  mic gain settings are NOT applied here. The seeed DKMS module is
# not loaded yet on a fresh install (requires the reboot at the end of this
# script). All ALC settings are applied by smart-display-audio-init.service on
# every boot, after the card has been enumerated. See the Audio Init section.

# The desktop volume slider controls the wrong device. Set the WM8960 speaker
# volume directly via amixer and persist the level to the state file used by
# the volume button service.
if amixer -c seeed2micvoicec controls 2devnull  grep -qi speaker; then
    info Setting seeed codec hardware speaker to 94% (fixed master level)...
    amixer -c seeed2micvoicec sset 'Speaker' 94% -q
    success Hardware speaker level set.
else
    warn Could not find Speaker control on seeed2micvoicec — skipping (card not loaded yet).
    warn Audio init service will apply this on first boot.
fi

# Seed default per-stream software volumes if state files don't exist yet.
# TTS at 90%, media at 75% — voice slightly louder than music by default.
# Mic gain at 63% — maps to ALSA value 40 (0 dB on the WM8960 Capture PGA).
[ -f $CURRENT_HOME.smart-display-tts-volume   ]  echo 90  $CURRENT_HOME.smart-display-tts-volume
[ -f $CURRENT_HOME.smart-display-media-volume ]  echo 75  $CURRENT_HOME.smart-display-media-volume
[ -f $CURRENT_HOME.smart-display-mic-gain     ]  echo 63  $CURRENT_HOME.smart-display-mic-gain
success Default stream volumes seeded (TTS 90%, Media 75%, Mic 63%).

# Persist all ALSA mixer settings so they survive reboot.
# alsactl store writes to varlibalsaasound.state.
sudo alsactl store
success ALSA mixer state saved to varlibalsaasound.state.

# ── Audio Initialisation Service ──────────────────────────────────────────────
section Audio Initialisation Service

# alsa-restore.service is not designed to be enabled manually — it has no
# [Install] section. More importantly it runs early in boot before the seeed
# DKMS module finishes loading, so the WM8960 resets its registers to hardware
# defaults after the restore. The solution is a dedicated service that
#   1. Waits (with a retry loop) for the seeed card to actually appear.
#   2. Runs alsactl restore to recover the full mixer state.
#   3. Explicitly re-applies the ALC enumerated controls (these are the most
#      likely to be dropped by alsactl on some kerneldriver combinations).
#   4. Restores speaker volume from the state file maintained by volume-button 
#      the HTTP API, so a volume change made at runtime survives reboot.

info Creating usrlocalbinsmart-display-audio-init.sh...
sudo tee usrlocalbinsmart-display-audio-init.sh  devnull  SCRIPTEOF
#!binbash
# Smart Display audio initialisation.
# Called by smart-display-audio-init.service at every boot.

# Wait up to 30 s for the seeed card to be enumerated by the kernel.
# The driver loads via udev and can arrive well after sound.target.
for i in $(seq 1 30); do
    amixer -c seeed2micvoicec info &devnull && break
    sleep 1
done

# Restore the full ALSA mixer state saved by 'alsactl store'.
usrsbinalsactl restore 2devnull  true

SCRIPTEOF

if [ $HARDWARE_VARIANT = pi4-v1 ]; then
    # V1WM8960 these numids are confirmed correct for this specific codec.
    sudo tee -a usrlocalbinsmart-display-audio-init.sh  devnull  SCRIPTEOF
# Set WM8960 hardware speaker to true max (numid=13, value=127 on the 0–127  -121dB scale).
# This must be re-applied every boot because alsactl restore can be beaten by the
# driver resetting codec registers after enumeration.
amixer -c seeed2micvoicec cset numid=13 127,127 -q 2devnull  true

# Re-apply ALC settings explicitly. Enumerated controls (type=ENUMERATED) are
# not reliably restored by alsactl on all kerneldriver versions.
amixer -c seeed2micvoicec cset numid=26 3     -q  # ALC Function → Stereo
amixer -c seeed2micvoicec cset numid=28 11    -q  # ALC Target   → -6 dBFS
amixer -c seeed2micvoicec cset numid=32 2     -q  # ALC Decay    → faster

# Restore Capture PGA gain from state file if available; otherwise use the
# default of ALSA value 40 (~63% of the 0–63 range, ≈ 0 dB on WM8960).
MIC_GAIN_FILE=$CURRENT_HOME.smart-display-mic-gain
if [ -f $MIC_GAIN_FILE ]; then
    _MIC_PCT=$(cat $MIC_GAIN_FILE)
    _MIC_ALSA=$(( _MIC_PCT  63  100 ))
    amixer -c seeed2micvoicec cset numid=1 ${_MIC_ALSA},${_MIC_ALSA} -q 2devnull  true
else
    amixer -c seeed2micvoicec cset numid=1 40,40 -q 2devnull  true
fi
SCRIPTEOF
else
    # V2.0TLV320AIC3104 confirmed working numids, verified live on real
    # hardware. This codec has a two-stage volume path per output (a digital
    # DAC volume 0-118, plus a separate small analog boost stage 0-9) -- the
    # boost stage defaults to 0 and is very quiet until raised, which is what
    # caused near-silent playback during testing until both stages were maxed.
    sudo tee -a usrlocalbinsmart-display-audio-init.sh  devnull  SCRIPTEOF
# TLV320AIC3104 (V2.0 board) -- confirmed correct numids via live testing.
amixer -c seeed2micvoicec cset numid=1  127,127 -q 2devnull  true  # PCM Playback Volume - max
amixer -c seeed2micvoicec cset numid=15 118,118 -q 2devnull  true  # Line DAC Playback Volume - max
amixer -c seeed2micvoicec cset numid=20 9,9     -q 2devnull  true  # Line Playback Volume (analog boost stage) - max
amixer -c seeed2micvoicec cset numid=17 118,118 -q 2devnull  true  # HP DAC Playback Volume - max
amixer -c seeed2micvoicec cset numid=22 9,9     -q 2devnull  true  # HP Playback Volume (analog boost stage) - max

# Mic gain (PGA Capture Volume, numid=34, range 0-119) worked fine at its
# default (32) during testing -- not touched here. If you want it tunable via
# the HA Mic Sensitivity entity like the V1 board, this is the numid to wire
# up the same way the V1 branch above does with its MIC_GAIN_FILE logic.

# Full control dump still saved for referencetroubleshooting
amixer -c seeed2micvoicec controls  $CURRENT_HOME.smart-display-mixer-controls-v2.txt 2devnull  true
SCRIPTEOF
fi

sudo tee -a usrlocalbinsmart-display-audio-init.sh  devnull  SCRIPTEOF

# Restore per-stream software volumes from state files.
# TTS Volume  → controls LVAvoice playback level (seeed_tts softvol device, used by mpv)
# Media Volume → controls Music Assistant playback level (seeed_media softvol device)
#
# ALSA softvol controls are created lazily — they only exist in the mixer after
# something has opened the PCM device at least once. On a fresh install the
# controls won't be in asound.state yet, so we open each device briefly with a
# tiny silent clip to force the kernel to register the controls before we try
# to set them. Once registered they are saved by alsactl and restored normally
# on all subsequent boots.
if ! amixer -c seeed2micvoicec cget name=TTS Volume &devnull; then
    aplay -D seeed_tts   -q -r 22050 -c 1 -f S16_LE devzero &
    sleep 0.3; kill $! 2devnull; wait
fi
if ! amixer -c seeed2micvoicec cget name=Media Volume &devnull; then
    aplay -D seeed_media -q -r 22050 -c 1 -f S16_LE devzero &
    sleep 0.3; kill $! 2devnull; wait
fi

TTS_VOLFILE=$CURRENT_HOME.smart-display-tts-volume
if [ -f $TTS_VOLFILE ]; then
    VOL=$(cat $TTS_VOLFILE)
    amixer -c seeed2micvoicec cset name=TTS Volume ${VOL}% 2devnull  true
fi

MEDIA_VOLFILE=$CURRENT_HOME.smart-display-media-volume
if [ -f $MEDIA_VOLFILE ]; then
    VOL=$(cat $MEDIA_VOLFILE)
    amixer -c seeed2micvoicec cset name=Media Volume ${VOL}% 2devnull  true
fi
SCRIPTEOF

sudo chmod +x usrlocalbinsmart-display-audio-init.sh

info Creating smart-display-audio-init.service...
sudo tee etcsystemdsystemsmart-display-audio-init.service  devnull  'SVCEOF'
[Unit]
Description=Smart Display Audio Initialisation
After=sound.target
Wants=sound.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=usrlocalbinsmart-display-audio-init.sh
TimeoutStartSec=60

[Install]
WantedBy=multi-user.target
SVCEOF

sudo systemctl daemon-reload
sudo systemctl enable smart-display-audio-init
sudo systemctl restart smart-display-audio-init
success Audio init service enabled — volume and ALC will be restored on every boot.

# (No backlight section -- headless build, no display attached.)

# ── sendspin (Music Assistant native player) ──────────────────────────────────
# Installed only when the chosen music player is music-assistant or both.
if [ $MUSIC_PLAYER = music-assistant ]  [ $MUSIC_PLAYER = both ]; then
    section sendspin (Music Assistant Native Player)

    # Sendspin is Music Assistant's own playback protocol (introduced in MA 2.7).
    # The MA server-side provider is always enabled — no configuration needed in MA.
    # The client auto-discovers the MA server via mDNS and registers itself by name.
    # Note Sendspin is currently in technical preview.
    #
    # sendspin requires Python 3.12+, but this kernel-pinned OS image's system
    # Python may be older (e.g. Bookworm-era 3.11) -- so rather than depend on
    # `python3 -m venv` using whatever the OS ships, bootstrap an isolated
    # Python 3.12 via 'uv' (a standalone Python version manager) and build the
    # venv from that specific interpreter. This doesn't touch or replace the
    # system python3 at all -- it's a separate, self-contained runtime used
    # only for this venv.

    info Installing sendspin dependency (libportaudio2)...
    sudo apt install -y libportaudio2

    info Ensuring an isolated Python 3.12 runtime is available via uv...
    if ! command -v uv &devnull; then
        curl -LsSf httpsastral.shuvinstall.sh  sh
        export PATH=$CURRENT_HOME.localbin$PATH
    fi
    uv python install 3.12
    PY312=$(uv python find 3.12)
    info Using Python 3.12 at $PY312

    # Install into an isolated venv to avoid conflicts with Debian system packages
    # (sendspin depends on typing_extensions which Debian also owns via apt)
    info Installing sendspin into optsendspin venv (Python 3.12)...
    sudo rm -rf optsendspin
    sudo $PY312 -m venv optsendspin
    sudo optsendspinbinpip install --upgrade sendspin -q

    # NOTE we used to force aiosendspin to its own absolute latest here,
    # separately from whatever sendspin's own install pulled in. That was a
    # real mistake -- found the hard way when it caused a hard crash-loop
    # (ImportError, then ModuleNotFoundError, across two different forced
    # latest versions) because sendspin itself declares a specific
    # compatible aiosendspin range (currently ~=6.0.1) and this ecosystem is
    # under very active, breaking development. Forcing aiosendspin past what
    # sendspin actually asks for breaks it outright rather than fixing
    # anything. Letting pip's normal dependency resolution pick the version
    # sendspin itself wants is the correct, stable behaviour -- don't
    # helpfully override it again without confirming sendspin's own pinned
    # range has actually moved forward to match.
    info aiosendspin version left to sendspin's own dependency resolution (not force-upgraded).

    info Creating sendspin.service...
    sudo tee etcsystemdsystemsendspin.service  devnull  EOF
[Unit]
Description=Sendspin Audio Player (Music Assistant)
Wants=network-online.target smart-display-audio-init.service
After=network-online.target smart-display-audio-init.service

[Service]
Type=simple
User=$CURRENT_USER
ExecStart=optsendspinbinsendspin daemon --name $DEVICE_NAME --audio-device seeed_media
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
EOF

    sudo systemctl daemon-reload
    sudo systemctl enable sendspin
    sudo systemctl restart sendspin
    success sendspin running — '$DEVICE_NAME' will appear in Music Assistant automatically.
    warn Requires Music Assistant 2.7 or later.
else
    # Caldera-only make sure a previously-installed sendspin isn't left running
    # (matters when re-running configure.sh to switch a device away from MA).
    if systemctl list-unit-files 2devnull  grep -q '^sendspin.service'; then
        info Music player is '$MUSIC_PLAYER' — disabling existing sendspin service...
        sudo systemctl disable --now sendspin 2devnull  true
        success sendspin disabled.
    fi
fi

# ── Caldera (headless Plex-powered player) ────────────────────────────────────
# Installed only when the chosen music player is caldera or both.
if [ $MUSIC_PLAYER = caldera ]  [ $MUSIC_PLAYER = both ]; then
    section Caldera (Headless Plex Music Player)

    # Caldera Music headless is a Plex-controlled audio daemon for Linux that
    # installs via an official script and runs as a 'systemctl --user' service
    # that self-updates in the background. It is controlled from Plexamp  the
    # Plex apps, NOT from Home Assistant — there is no MA provider involved.
    #
    # Two facts shape how we wire it in here
    #   1. It requires a one-time interactive Plex login that cannot be scripted.
    #   2. We could not confirm whether the daemon accepts an ALSA-device flag,
    #      so rather than guess a CLI argument we force its audio through this
    #      display's shared softvol device (CALDERA_AUDIO_DEVICE, default
    #      seeed_media) using ALSA_CONFIG_PATH. That keeps it on the dmix path so
    #      it coexists with voiceTTS instead of seizing the WM8960 directly.
    #      ⚠ VERIFY after install (see the printed checklist below) — if Caldera
    #      exposes a native output-device setting, prefer that.

    export XDG_RUNTIME_DIR=runuser$USER_ID

    info Running the Caldera headless installer...
    if curl -fsSL httpsreleases.caldera.homesmusicheadlessinstall.sh  bash; then
        success Caldera installer completed.
    else
        warn Caldera installer failed (network or upstream issue). Skipping Caldera
        warn setup — re-run configure.sh once resolved. The rest of the build continues.
    fi

    CALDERA_BIN=$CURRENT_HOMEcaldera-musiccaldera-music
    if [ -x $CALDERA_BIN ]; then
        # ALSA routing override scoped to the Caldera service only.
        # ALSA_CONFIG_PATH replaces the global config search, so we re-include
        # the stock ALSA config and this device's seeed dmixsoftvol stack, then
        # repoint the default PCM at the shared media softvol device.
        info Writing Caldera ALSA routing (default → ${CALDERA_AUDIO_DEVICE})...
        sudo mkdir -p etcsmart-display
        sudo tee etcsmart-displaycaldera-asound.conf  devnull  ALSACALDERAEOF
# Caldera ALSA routing for the Smart Display (loaded via ALSA_CONFIG_PATH).
# Re-include the stock ALSA config and the seeed dmixsoftvol stack, then
# override the default PCM so Caldera (which opens ALSA default) plays through
# ${CALDERA_AUDIO_DEVICE} - dmix - WM8960, coexisting with voiceTTS.
usrsharealsaalsa.conf
etcasound.conf

pcm.!default {
    type plug
    slave.pcm ${CALDERA_AUDIO_DEVICE}
}
ALSACALDERAEOF

        # systemd --user drop-in inject the ALSA config path into the service
        # the installer created. A drop-in survives Caldera's self-updates.
        info Creating Caldera systemd --user drop-in...
        mkdir -p $CURRENT_HOME.configsystemdusercaldera-music.service.d
        cat  $CURRENT_HOME.configsystemdusercaldera-music.service.d10-smart-display.conf  'CALDERADROPEOF'
[Service]
# Force Caldera's ALSA default device onto the shared seeed softvol stack so
# it coexists with the voiceTTS pipeline through dmix. Adjust the target in
# etcsmart-displaycaldera-asound.conf if you change CALDERA_AUDIO_DEVICE.
Environment=ALSA_CONFIG_PATH=etcsmart-displaycaldera-asound.conf
CALDERADROPEOF

        systemctl --user daemon-reload 2devnull  true
        # Enable so it starts on boot; it will only succeed once you complete the
        # one-time Plex login below. Enabling now is harmless before then.
        systemctl --user enable caldera-music 2devnull  true

        success Caldera installed and ALSA-routed to '${CALDERA_AUDIO_DEVICE}'.
        echo 
        warn Caldera needs a ONE-TIME manual Plex login before it will play
        echo       1) $CALDERA_BIN --login
        echo       2) systemctl --user enable --now caldera-music
        echo 
        warn Then VERIFY audio routing — play something from Plexamp and confirm
        echo       voiceTTS still works at the same time. If Caldera grabbed the
        echo       card alone, it is not honouring ALSA 'default'; check for a
        echo       native output-device setting in its config and point it at
        echo       '${CALDERA_AUDIO_DEVICE}'. Logs journalctl --user -u caldera-music -f
    else
        warn Caldera binary not found at $CALDERA_BIN — skipping service setup.
    fi
else
    # MA-only stop a previously-installed Caldera user service if present.
    export XDG_RUNTIME_DIR=runuser$USER_ID
    if systemctl --user list-unit-files 2devnull  grep -q '^caldera-music.service'; then
        info Music player is '$MUSIC_PLAYER' — disabling existing Caldera service...
        systemctl --user disable --now caldera-music 2devnull  true
        success Caldera disabled.
    fi
fi

# ── MQTT Bridge (HA device auto-discovery) ────────────────────────────────────
section MQTT Bridge

# mqtt-bridge.py connects to your Mosquitto broker and registers the Smart
# Display as a native HA device via MQTT discovery. HA automatically creates
#   • Voice Volume slider   (controls seeed_tts softvol)
#   • Media Volume slider   (controls seeed_media softvol)
#   • Brightness slider     (controls DSI backlight)
#   • Stop TTS button       (kills in-progress aplay)
# No rest_command or input_number YAML is required — HA picks up the device
# the moment the bridge publishes its discovery payload on first connect.

MQTT_SCRIPT=$CURRENT_HOMEmqtt-bridge.py
info Installing mqtt-bridge.py...
_src=
for _loc in $SCRIPT_DIRmqtt-bridge.py $(pwd)mqtt-bridge.py; do
    [ -f $_loc ] && _src=$_loc && break
done
if [ -n $_src ]; then
    cp $_src $MQTT_SCRIPT
else
    warn Could not find mqtt-bridge.py — skipping. Copy it manually to $MQTT_SCRIPT
fi

if [ -f $MQTT_SCRIPT ]; then
    chmod +x $MQTT_SCRIPT

    # Write an EnvironmentFile so credentials never appear in psjournalctl output
    MQTT_ENV_FILE=etcsmart-displaymqtt.env
    sudo mkdir -p etcsmart-display
    sudo tee $MQTT_ENV_FILE  devnull  ENVEOF
MQTT_HOST=$MQTT_HOST
MQTT_PORT=$MQTT_PORT
MQTT_USERNAME=$MQTT_USERNAME
MQTT_PASSWORD=$MQTT_PASSWORD
DEVICE_NAME=$DEVICE_NAME
DEVICE_ID=$(echo $DEVICE_NAME  tr '[upper]' '[lower]'  tr ' ' '_'  tr -cd 'a-z0-9_')
DASHBOARD_URL=$KIOSK_URL
CDP_PORT=9222
HAS_DISPLAY=false
ENVEOF
    sudo chmod 600 $MQTT_ENV_FILE

    info Creating smart-display-mqtt.service...
    sudo tee etcsystemdsystemsmart-display-mqtt.service  devnull  EOF
[Unit]
Description=Smart Display MQTT Bridge
Wants=network-online.target smart-display-audio-init.service
After=network-online.target smart-display-audio-init.service

[Service]
Type=simple
Environment=PYTHONUNBUFFERED=1
User=$CURRENT_USER
EnvironmentFile=etcsmart-displaymqtt.env
ExecStart=usrbinpython3 $MQTT_SCRIPT
WorkingDirectory=$CURRENT_HOME
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
EOF

    sudo systemctl daemon-reload
    sudo systemctl enable smart-display-mqtt
    sudo systemctl restart smart-display-mqtt
    success MQTT bridge enabled. '$DEVICE_NAME' will appear in HA after first connect.
    info In HA Settings → Devices & Services → MQTT → check for '$DEVICE_NAME'.
    info Ensure MQTT discovery is enabled in HA's MQTT integration settings.
fi

# (No touch-scroll daemon or kiosk mode -- headless build, no displaytouchscreen attached.)

# ── Home Assistant Setup README ───────────────────────────────────────────────
section Generating Home Assistant Setup README

cat  $CURRENT_HOMEsmart-display-setup.md  'READMEEOF'
# Smart Display — Home Assistant Setup

Device __DEVICENAME__
Hostname `__HOSTNAME__.local`
HA Server `__HASERVER__`

---

## 1. Add Voice Assistant (ESPHome Integration)

In Home Assistant
1. Settings → Devices & Services → Add Integration → ESPHome
2. Host `__HOSTNAME__.local`  Port `6053`
3. Open the newly added device → click Set Up Voice Assistant
4. Select your preferred voice pipeline (Whisper STT + Piper TTS recommended)

---

## 2. MQTT Entities (Auto-Created — No YAML Needed)

The MQTT bridge registers these entities in HA automatically on first connect.
Verify under Settings → Devices & Services → MQTT → __DEVICENAME__

 Entity ID  Purpose 
--------------------
 `number.__DEVICEID___tts_volume`  Voice  TTS volume (0–100) 
 `number.__DEVICEID___media_volume`  Music Assistant volume (0–100) 
 `number.__DEVICEID___brightness`  (No display on this device -- harmless no-op) 
 `number.__DEVICEID___mic_gain`  Mic sensitivity (0–100) 
 `button.__DEVICEID___dashboard_reload`  (No displaybrowser on this device -- harmless no-op) 
 `text.__DEVICEID___dashboard_url`  (No displaybrowser on this device -- harmless no-op) 

 Note This is a headless (no display) build. The bridge script still
 registers brightnessdashboard entities since it's shared with the display
 variant, but they have nothing to act on here -- safe to ignore.
 If entity IDs differ, check the actual names in HA under the device page.
 HA may append `_2`, `_3` etc. on re-registrations.

---

## 3. Lovelace Control Card

Install `smart-display-card.js` as a Lovelace resource, then add a card

```yaml
type customsmart-display-card
name __DEVICENAME__
satellite_entity assist_satellite.__DEVICEID__
tts_volume_entity number.__DEVICEID___tts_volume
media_volume_entity number.__DEVICEID___media_volume
brightness_entity number.__DEVICEID___brightness
mute_entity switch.__DEVICEID___mute
mic_gain_entity number.__DEVICEID___mic_gain
```

 The status chip in the card header shows the current pipeline state and
 acts as a mute toggle — tap to mute, tap again to unmute.

---

## 4. Automations

### Dim display at night

```yaml
automation
  - alias __DEVICENAME__ — Dim at night
    trigger
      - platform time
        at 220000
    action
      - action number.set_value
        target
          entity_id number.__DEVICEID___brightness
        data
          value 15
```

### Restore brightness in the morning

```yaml
automation
  - alias __DEVICENAME__ — Brighten in morning
    trigger
      - platform time
        at 070000
    action
      - action number.set_value
        target
          entity_id number.__DEVICEID___brightness
        data
          value 100
```

### Mute display when away

```yaml
automation
  - alias __DEVICENAME__ — Mute when away
    trigger
      - platform state
        entity_id zone.home
        to 0
    action
      - action switch.turn_on
        target
          entity_id switch.__DEVICEID___mute
```

---

## 6. Music Assistant

The device registers itself in Music Assistant 2.7+ as __DEVICENAME__ automatically.
No additional configuration needed — it appears as a player in MA the moment sendspin connects.
(Only applies if you chose `music-assistant` or `both` as the music player.)

 Check the player's volume in MA after first setup. Music Assistant
 pushes its own stored volume level to the player on connect — for a
 freshly-added player this has been observed defaulting to a fairly quiet
 level (~25%), independent of anything on the device side. This isn't
 something `configure.sh` can set (it's Music Assistant's own per-player
 state, not a device setting) — just raise it once in MA's own player
 volume sliderUI and it'll persist from then on.

If you chose `caldera` or `both`, finish the one-time Plex login on the Pi

```bash
~caldera-musiccaldera-music --login
systemctl --user enable --now caldera-music
```

Then control playback from Plexamp  the Plex apps. Verify voiceTTS still works
while Caldera is playing — if not, point Caldera's output at `seeed_media`.

---

## Diagnostic Commands

```bash
# Check all service status
sudo systemctl status linux-voice-assistant sendspin smart-display-mqtt

# Live voice assistant logs
journalctl -u linux-voice-assistant -f

# Live MQTT bridge logs
journalctl -u smart-display-mqtt -f

# Test speaker output
aplay -D seeed_tts usrsharesoundsalsaFront_Left.wav

# Check the audio driver
#   V1 (WM8960)        dkms status seeed-voicecard
#   V2.0 (TLV320AIC3104) ls bootfirmwareoverlaysrespeaker-2mic-v2_0.dtbo
aplay -l   # either way, confirm 'seeed2micvoicec' shows up here

# Re-run configure script (idempotent — safe to run again to change settings)
cd ~TuneoutDisplay && .configure.sh
```
READMEEOF

# Substitute runtime values into the README
sed -i 
    -e s__DEVICENAME__$DEVICE_NAMEg 
    -e s__DEVICEID__$DEVICE_IDg 
    -e s__HOSTNAME__$DEVICE_HOSTNAMEg 
    -e s__HASERVER__$HA_SERVERg 
    $CURRENT_HOMEsmart-display-setup.md

success README written to ~smart-display-setup.md

# ── Done ──────────────────────────────────────────────────────────────────────
section Done

echo -e ${GREEN}${BOLD}Configuration complete!${NC}
echo 
echo   ┌─────────────────────────────────────────────────────────────┐
echo   │  Next steps                                                 │
echo   │                                                             │
echo   │  1. Reboot the device (required for driver changes)         │
echo   │                                                             │
echo   │  2. Add voice assistant to Home Assistant                  │
printf   │     Settings → Devices & Services → Add Integration        │n
echo   │     → ESPHome → 'Set up another instance of ESPHome'        │
printf   │     Host %-20s  Port 6053              │n $(hostname).local
echo   │                                                             │
echo   │  3. Click 'Set Up Voice Assistant' to configure pipeline.   │
echo   │                                                             │
if [ $MUSIC_PLAYER = music-assistant ]  [ $MUSIC_PLAYER = both ]; then
echo   │  4. Music Assistant (2.7+) Sendspin is always-on in MA.    │
echo   │     No provider setup needed — your device appears as     │
printf   │     %-57s│n '$DEVICE_NAME'
echo   │                                                             │
fi
if [ $MUSIC_PLAYER = caldera ]  [ $MUSIC_PLAYER = both ]; then
echo   │  4b. Caldera one-time Plex login needed — see below.       │
echo   │                                                             │
fi
echo   │  5. Say your wake word and test the voice pipeline!          │
echo   └─────────────────────────────────────────────────────────────┘
echo 
echo   To check all service status after reboot
echo     sudo systemctl status linux-voice-assistant sendspin smart-display-mqtt
echo 
echo   To follow live logs
echo     sudo journalctl -u linux-voice-assistant -f
echo 

# Caldera needs an interactive Plex login that cannot be scripted. Surface the
# exact steps prominently at the very end so they're the last thing the user sees
# (and easy to copy-paste) whether or not they reboot now.
if [ $MUSIC_PLAYER = caldera ]  [ $MUSIC_PLAYER = both ]; then
    echo -e   ${BOLD}${MAGENTA}━━━  Caldera one-time Plex login required  ━━━${NC}
    echo 
    echo   Caldera won't play until it's linked to your Plex account. Run these
    echo   as '$CURRENT_USER' on this device (after a reboot is fine)
    echo 
    echo -e     ${BOLD}~caldera-musiccaldera-music --login${NC}
    echo         Follow the on-screen prompt to authorise with Plex (one time).
    echo 
    echo -e     ${BOLD}systemctl --user enable --now caldera-music${NC}
    echo         Starts Caldera now and on every boot.
    echo 
    echo   Then play something from Plexamp and confirm voiceTTS still works at
    echo   the same time (shared audio check). Logs
    echo     journalctl --user -u caldera-music -f
    echo 
fi

read -rp Reboot now [Yn]  DO_REBOOT
DO_REBOOT=${DO_REBOOT-Y}
if [[ $DO_REBOOT =~ ^[Yy]$ ]]; then
    info Rebooting...
    sudo reboot
fi