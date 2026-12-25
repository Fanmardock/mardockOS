#!/bin/bash
set -euo pipefail

## ==========================================
## 1. RIMOZIONE PREVENTIVA CONFLITTI
## ==========================================
rum remove -y tuned-ppd || true

## ==========================================
## 2. STACK RAKUOS / NIRI / COMPONENTI DI SISTEMA
## ==========================================
# Stack DMS/runtime Dux:
# - dms arriva da duxlabs/dms-git e carica libdux-qt-base invece di /usr/bin/qs;
#   e' la build che supporta il pragma DiskCache (nessun rebuild QML a ogni login).
# - dux-qt-base-git e' il runtime condiviso richiesto da dms e dux-calendar-git;
#   il pacchetto stabile dux-qt-base e' in conflitto, quindi non va installato.
# - dux-greeter/dux-calendar-git/dux-search sostituiscono i vecchi
#   dms-greeter/dankcalendar-git/danksearch (forniscono/obsoletano gli stessi
#   capability, ma sono allineati al runtime Dux).
# - quickshell resta per dux-greeter, che non usa ancora libdux-qt-base.
rum install -y \
    niri \
    xwayland-satellite \
    dms \
    dux-greeter \
    dux-calendar-git \
    dux-search \
    quickshell \
    dux-qt-base-git \
    greetd \
    cups-pk-helper \
    xdg-desktop-portal \
    xdg-desktop-portal-gnome \
    xdg-desktop-portal-gtk \
    xdg-user-dirs-gtk \
    wl-clipboard \
    wtype \
    wl-mirror \
    gnome-keyring \
    gnome-keyring-pam \
    fprintd-pam \
    pipewire \
    wireplumber \
    pavucontrol \
    blueman \
    zenity \
    ddcutil \
    adw-gtk3-theme \
    libnotify \
    power-profiles-daemon \
    libva-utils \
    clinfo \
    vulkan-tools

## ==========================================
## 2a. QT6CT: INSTALLAZIONE TOLLERANTE AI CONFLITTI UPSTREAM
## ==========================================
# qt6ct arriva dal repo RakuOS, che a volte lo ricompila contro una Qt piu'
# recente di quella fornita dall'immagine base (es. Qt 6.12 contro Qt 6.11):
# in quel caso la risoluzione delle dipendenze fallisce e blocca tutto il build
# anche se il resto dell'immagine e' installabile.
# Lo installiamo quindi fuori dal gruppo principale, in ordine di preferenza,
# senza mai fermare il build:
#   1) repo RakuOS, versione allineata al resto dell'immagine;
#   2) repo Fedora (stessa Qt dell'immagine base), escludendo rakuos*;
#   3) nessuno dei due: avviso e si continua. La configurazione in
#      dot_config/qt6ct resta valida e torna attiva appena qt6ct e'
#      installabile di nuovo.
if ! rum install -y qt6ct; then
    echo "AVVISO: qt6ct non risolvibile dai repo RakuOS, provo il pacchetto Fedora."
    if ! rum install -y --disablerepo='rakuos*' qt6ct; then
        echo "AVVISO: qt6ct non installato (Qt non allineata upstream): pacchetto saltato, il build continua."
    fi
fi

## ==========================================
## 2b. XPADNEO: modulo firmato RakuOS
## ==========================================
# RakuOS non compila i driver out-of-tree dentro l'immagine: i moduli sono
# costruiti e firmati da RakuOS e pubblicati come pacchetti rakuos-kmod-*.
# rum installa automaticamente il build corretto per il kernel dell'immagine
# (label org.rakuos.kernel.release), quindi:
#   - non usare uname -r: è il kernel del runner, non quello dell'immagine
#   - non installare kernel-devel, akmods, dkms, gcc o make
#   - non ricavare la versione del kernel dal nome di un pacchetto devel
#   - non lanciare akmods --force --rebuild --kernels ...
#
# xpadneo richiede il repo Terra (il suo pacchetto fornisce
# xpadneo-kmod-common). terra-release è nell'immagine base, ma il repo è
# disabilitato di default.

if ! rum repolist --all 2>/dev/null | awk '$1 == "terra" { found = 1 } END { exit !found }'; then
    echo "FATAL: repo Terra assente dall'immagine base: impossibile installare rakuos-kmod-xpadneo."
    rum repolist --all 2>/dev/null || true
    exit 1
fi

rum config-manager --set-enabled terra

# Modulo firmato RakuOS per xpadneo. Nessun controllo "find /lib/modules/..."
# e nessun modprobe: in fase di build agirebbero sul kernel del runner, non su
# quello dell'immagine.
# Best-effort: rakuos-kmod-xpadneo dipende da una versione esatta di xpadneo
# (Terra). Quando Terra aggiorna xpadneo prima che RakuOS riallinei il kmod,
# la risoluzione delle dipendenze fallisce (es. "nothing provides xpadneo = 1:0.10.5").
# In quel caso non blocchiamo l'intera build: il driver arrivera' con la build
# successiva appena i repo tornano allineati.
if rum install -y rakuos-kmod-xpadneo; then
    mkdir -p /etc/modules-load.d/
    printf '%s\n' 'hid-xpadneo' > /etc/modules-load.d/xpadneo.conf
    echo "===> xpadneo: kmod firmato RakuOS installato."
else
    echo "AVVISO: rakuos-kmod-xpadneo non installabile (mismatch versione xpadneo Terra/RakuOS); skip, il build continua."
fi

## ==========================================
## 3. APPLICAZIONI, UTILITY & XBOX DRIVERS
## ==========================================
rum install -y --skip-broken --skip-unavailable \
    code \
    libvirt virt-manager qemu-kvm flatpak-builder wlr-randr \
    iotop sysstat lxqt-openssh-askpass lxpolkit parallel \
    rakuos-software-gtk \
    bluez \
    bluez-tools \
    nautilus \
    kitty \
    ghostty \
    mpv \
    mpv-mpris \
    rfkill \
    gvfs \
    gvfs-mtp \
    gvfs-nfs \
    file-roller \
    gnome-calculator \
    gnome-disk-utility \
    nautilus-open-any-terminal

## ==========================================
## 3b. PACCHETTI EXTRA PRESENTI SUL SISTEMA
## ==========================================
# Replica dei pacchetti installati via overlay RakuOS sul sistema di
# riferimento. Il JDK e gli SDK di linguaggio sono volutamente esclusi.
rum install -y --skip-broken --skip-unavailable \
    lact \
    protonplus \
    python3-pygame \
    python3-numpy \
    python3-sounddevice \
    python3-dbus \
    python3-gobject \
    pass \
    memtester \
    gimp \
    qt5-qtbase \
    qt5-qtbase-gui \
    steam \
    kexec-tools \
    qbittorrent \
    direnv \
    dux-files \
    cpuid-fault-emulation-kmod \
    cpuid \
    zenity \
    tesseract

# Opera GX (opera-gx-stable): installazione diretta da URL RPM, senza repo yum.
# (Il repodata Opera ha avuto firma BAD e poi blob 404, rompendo rum upgrade.)
OPERA_RPM_URL=$(curl -fsSL https://rpm.opera.com/rpm/ \
    | grep -oE 'href="opera_gx_stable-[^"]+-linux-release-x64-signed\.rpm"' \
    | sed -E 's/.*href="([^"]+)".*/\1/' \
    | sort -V | tail -n1)
if [ -z "${OPERA_RPM_URL}" ]; then
    echo "ERRORE: impossibile determinare l'URL RPM di opera-gx-stable" >&2
    exit 1
fi
case "${OPERA_RPM_URL}" in
    http*) : ;;
    /*) OPERA_RPM_URL="https://rpm.opera.com${OPERA_RPM_URL}" ;;
    *) OPERA_RPM_URL="https://rpm.opera.com/rpm/${OPERA_RPM_URL}" ;;
esac
echo "===> Installazione Opera GX da ${OPERA_RPM_URL}"
rum install -y "${OPERA_RPM_URL}"

# Docker: CLI + engine runtime + plugin. Il motore grafico Docker Desktop
# arriva dal pacchetto ufficiale piu' sotto; docker-ce (engine duplicato) non
# viene installato per evitare conflitti.
rum install -y --skip-broken --skip-unavailable \
    docker-ce-cli \
    containerd.io \
    docker-buildx-plugin \
    docker-compose-plugin

# Driver stampante Epson (non presente nei repo Fedora/RPMFusion).
if [ -f /ctx/rpms/epson-inkjet-printer-escpr2.rpm ]; then
    rum install -y --nogpgcheck /ctx/rpms/epson-inkjet-printer-escpr2.rpm
fi

# MEGAcmd (client/shell MEGA). Il repo MEGA e' una cartella di file, non un
# repo dnf: non ha repodata, quindi il pacchetto si scarica per URL. Un NVR
# pinnato sparisce a ogni release (404 e build fermo), percio' la versione si
# ricava dall'elenco della cartella Fedora corrispondente.
MEGACMD_BASE="https://mega.nz/linux/repo/Fedora_$(rpm -E %fedora)/x86_64"
MEGACMD_RPM=$(curl -fsSL "${MEGACMD_BASE}/" \
    | grep -oE 'megacmd-[0-9][^"<> ]*\.x86_64\.rpm' | sort -uV | tail -1 || true)
if [ -n "$MEGACMD_RPM" ]; then
    rum install -y --nogpgcheck "${MEGACMD_BASE}/${MEGACMD_RPM}"
else
    echo "AVVISO: megacmd non presente nel repo MEGA per Fedora $(rpm -E %fedora): pacchetto saltato."
fi

# Docker Desktop: RPM ufficiale scaricato in build (416 MB, non versionabile
# in git). URL ufficiale con build number pinnato.
DOCKER_DESKTOP_BUILD="238679"
curl -fL --retry 3 --retry-delay 2 -o /tmp/docker-desktop.rpm \
    "https://desktop.docker.com/linux/main/amd64/${DOCKER_DESKTOP_BUILD}/docker-desktop-x86_64.rpm"
rum install -y --nogpgcheck /tmp/docker-desktop.rpm
rm -f /tmp/docker-desktop.rpm

## ==========================================
## 4. FIX CONTROLLER XBOX (BLUETOOTH ERTM)
## ==========================================
mkdir -p /etc/modprobe.d/
echo "options bluetooth disable_ertm=1" > /etc/modprobe.d/bluetooth-xbox.conf
echo "options usbcore autosuspend=-1" | tee /etc/modprobe.d/disable-autosuspend.conf

## ==========================================
## 5. PULIZIA PACCHETTI IN ECCESSO
## ==========================================
rum remove -y waybar swaylock alacritty cosmic-comp cosmic-initial-setup cosmic-settings || true
