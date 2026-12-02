#!/usr/bin/env bash
# Sincronizza le configurazioni di /etc/skel con l'home dell'utente.
#
# Il file /usr/share/mardock/skel-manifest.sha256 e' generato in fase di build
# e fa parte dell'immagine: contiene sha256 + percorso relativo di ogni file
# di /etc/skel. Una copia locale in ~/.local/share/dotfiles-setup.manifest
# tiene traccia dell'ultima versione applicata.
#
# Regole:
#   - file mancanti -> copiati;
#   - file presente e identico alla versione precedente dell'immagine ->
#     aggiornato alla nuova versione;
#   - file modificato dall'utente -> lasciato intatto;
#   - file rimossi dall'immagine -> non vengono cancellati.

set -uo pipefail

SKEL=/etc/skel
IMAGE_MANIFEST=/usr/share/mardock/skel-manifest.sha256
LOCAL_MANIFEST="$HOME/.local/share/dotfiles-setup.manifest"
OLD_FLAG="$HOME/.local/share/dotfiles-setup"

mkdir -p "$HOME/.local/share"

if [ ! -f "$IMAGE_MANIFEST" ]; then
    exit 0
fi

copy_from_skel() {
    local rel="$1"
    local target="$HOME/$rel"
    mkdir -p "$(dirname "$target")"
    cp -a "$SKEL/$rel" "$target"
}

# Primo avvio, oppure migrazione dal vecchio marker (solo flag): copia cio'
# che manca senza toccare le configurazioni gia' presenti.
if [ ! -f "$LOCAL_MANIFEST" ]; then
    while read -r sha rel; do
        [ -z "${rel:-}" ] && continue
        rel="${rel#./}"
        [ ! -e "$HOME/$rel" ] && copy_from_skel "$rel"
    done < "$IMAGE_MANIFEST"
    cp -f "$IMAGE_MANIFEST" "$LOCAL_MANIFEST"
    rm -f "$OLD_FLAG"
    exit 0
fi

if [ "$(cat "$IMAGE_MANIFEST")" = "$(cat "$LOCAL_MANIFEST")" ]; then
    exit 0
fi

# Aggiornamento: indicizza gli sha dell'immagine precedentemente applicata.
declare -A old_hashes=()
while read -r sha rel; do
    [ -z "${rel:-}" ] && continue
    old_hashes["${rel#./}"]="$sha"
done < "$LOCAL_MANIFEST"

while read -r sha rel; do
    [ -z "${rel:-}" ] && continue
    rel="${rel#./}"
    target="$HOME/$rel"

    if [ ! -e "$target" ]; then
        copy_from_skel "$rel"
        continue
    fi

    old_sha="${old_hashes[$rel]:-}"
    if [ -z "$old_sha" ] || [ ! -f "$target" ]; then
        continue
    fi

    current_sha="$(sha256sum "$target" 2>/dev/null | awk '{print $1}')"
    if [ "$current_sha" = "$old_sha" ]; then
        # File non modificato dall'utente: puo' essere aggiornato.
        copy_from_skel "$rel"
    fi
done < "$IMAGE_MANIFEST"

cp -f "$IMAGE_MANIFEST" "$LOCAL_MANIFEST"
