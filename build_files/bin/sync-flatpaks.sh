#!/usr/bin/env bash
# Provisioning idempotente dei Flatpak di sistema.
#
# Lo stato desiderato (lista app + override) viene hashato e confrontato con
# /var/lib/mardock/flatpak-state.sha256: il lavoro viene fatto solo quando
# l'immagine cambia la lista. /var persiste tra gli aggiornamenti bootc,
# quindi questo rende il provisioning compatibile con gli upgrade.

set -uo pipefail

STATE_FILE=/var/lib/mardock/flatpak-state.sha256
OVERRIDES_DIR=/var/lib/flatpak/overrides

APPS=(
    com.bambulab.BambuStudio
    com.github.tchx84.Flatseal
    com.google.Chrome
    com.usebottles.bottles
    info.febvre.Komikku
    io.podman_desktop.PodmanDesktop
    net.epson.epsonscan2
    org.gnome.Loupe
)

GLOBAL_OVERRIDE='[Context]
filesystems=xdg-config/gtk-3.0:ro;xdg-config/gtk-4.0:ro;~/.themes;~/.icons;xdg-data/icons'
BOTTLES_OVERRIDE='[Context]
filesystems=home'

desired="$(
    printf '%s\n' "${APPS[@]}"
    printf '%s\n' '--- global ---' "$GLOBAL_OVERRIDE"
    printf '%s\n' '--- bottles ---' "$BOTTLES_OVERRIDE"
)"
desired_hash="$(printf '%s\n' "$desired" | sha256sum | awk '{print $1}')"

if [ -f "$STATE_FILE" ] && [ "$(cat "$STATE_FILE")" = "$desired_hash" ]; then
    exit 0
fi

mkdir -p "$(dirname "$STATE_FILE")" "$OVERRIDES_DIR"
failed=0

flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo || failed=1

for app in "${APPS[@]}"; do
    echo "[mardock] flatpak: $app"
    flatpak install --noninteractive --or-update flathub "$app" || failed=1
done

printf '%s\n' "$GLOBAL_OVERRIDE" > "$OVERRIDES_DIR/global"
printf '%s\n' "$BOTTLES_OVERRIDE" > "$OVERRIDES_DIR/com.usebottles.bottles"

# Solo se tutto e' andato bene: altrimenti riprova al boot successivo.
if [ "$failed" -eq 0 ]; then
    printf '%s\n' "$desired_hash" > "$STATE_FILE"
fi
