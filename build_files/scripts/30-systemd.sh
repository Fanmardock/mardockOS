#!/bin/bash
set -ouex pipefail

echo "=== Configurazione Greetd e Servizi di Sistema ==="

# 1. Creazione directory e configurazione principale di greetd
mkdir -p /etc/greetd/

cat > /etc/greetd/config.toml << 'EOF'
[terminal]
# kmscon occupies tty2-tty6 on this image; reserve tty1 for the greeter.
vt = 1

[default_session]
user = "greeter"
command = "dms-greeter --command niri"
EOF

chmod 0755 /etc/greetd
chmod 0644 /etc/greetd/config.toml
chown -R root:root /etc/greetd

# 2. Configurazione permessi per l'utente greeter, creato dal pacchetto dms-greeter.
# Evita di ridefinire l'utente: sysusers segnala conflitto con dms-greeter.conf.
mkdir -p /usr/lib/sysusers.d/
cat > /usr/lib/sysusers.d/greetd.conf << 'EOF'
g video 44 -
g render 989 -
m greeter video
m greeter render
EOF

# 3. Cache directory per DMS
mkdir -p /usr/lib/tmpfiles.d/
cat > /usr/lib/tmpfiles.d/dms.conf << 'EOF'
d /var/cache/dms 0770 greeter greeter - -
Z /var/cache/dms 0770 greeter greeter - -
EOF

# 4. Sblocco automatico Keyring GNOME su PAM (se il file esiste)
if [ -f /etc/pam.d/greetd ]; then
    sed -i -E 's/^-([a-z]+[[:space:]]+.*pam_gnome_keyring\.so)/\1/' /etc/pam.d/greetd
fi

# 5. Abilitazione servizi systemd (con override forzato di display-manager.service)
rm -f /etc/systemd/system/display-manager.service
systemctl enable --force greetd.service

## ==========================================
# 6. Rimozione integrazione Nix non utilizzata
#    (nix.mount e rakuos-nix.conf vengono forniti dai pacchetti base
#     rakuos-core / rakuos-settings; il package manager nix non viene
#     installato, quindi si eliminano i residui: mount di /nix e le
#     cartelle vuote create da tmpfiles)
## ==========================================
systemctl mask nix.mount 2>/dev/null || ln -sf /dev/null /etc/systemd/system/nix.mount
rm -f /usr/lib/tmpfiles.d/rakuos-nix.conf || true
rmdir /nix /var/nix /var/lib/nix 2>/dev/null || true

echo "=== Configurazione systemd completata ==="

# Timer di aggiornamento quotidiano dei Flatpak installati sul sistema.
cat > /usr/lib/systemd/system/mardock-flatpak-update.service << 'UNIT'
[Unit]
Description=Update installed Flatpaks
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/libexec/mardock/update-flatpaks.sh
UNIT

cat > /usr/lib/systemd/system/mardock-flatpak-update.timer << 'UNIT'
[Unit]
Description=Run Flatpak update daily

[Timer]
OnCalendar=daily
Persistent=true
RandomizedDelaySec=1h

[Install]
WantedBy=timers.target
UNIT

systemctl enable mardock-flatpak-update.timer
