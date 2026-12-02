#!/bin/bash
set -euo pipefail

## ==========================================
## APPLICAZIONI APPIMAGE (suite Craft + asyar)
## ==========================================
# Le AppImage vivono in /usr/lib/mardock/appimages (immutabile, come il resto
# di /usr). Il download avviene durante la build. Il manifest puo' puntare a
# version="latest" per risolvere la release stabile piu' recente a ogni build
# (il workflow giornaliero quindi aggiorna le AppImage insieme all'immagine),
# oppure fissare una versione con sha256.

APPIMAGE_DIR=/usr/lib/mardock/appimages
APPIMAGE_MANIFEST=/ctx/appimages/manifest.tsv
ICON_DIR=/usr/share/icons/hicolor/128x128/apps
DESKTOP_DIR=/usr/share/applications

mkdir -p "$APPIMAGE_DIR" "$ICON_DIR" "$DESKTOP_DIR"

fetch_verified() {
    local url="$1" out="$2" sha="$3"
    curl -fL --retry 3 --retry-delay 2 -o "$out.part" "$url"
    sha="${sha//$'\r'/}"
    sha="${sha#"${sha%%[![:space:]]*}"}"
    sha="${sha%"${sha##*[![:space:]]}"}"
    if [ -n "$sha" ]; then
        printf '%s  %s\n' "$sha" "$out.part" | sha256sum -c -
    else
        echo "===> AppImage: no sha pinned for $(basename "$out"), using downloaded file"
    fi
    mv "$out.part" "$out"
}

resolve_github_asset() {
    local repo="$1" version="$2" pattern="$3"
    local endpoint json
    if [ "$version" = "latest" ]; then
        endpoint="https://api.github.com/repos/${repo}/releases/latest"
    else
        endpoint="https://api.github.com/repos/${repo}/releases/tags/${version}"
    fi
    local token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
    if [ -z "$token" ] && [ -s /run/secrets/github_token ]; then
        token="$(tr -d '\n' < /run/secrets/github_token)"
    fi
    json="$(curl -fsSL --retry 3 --retry-delay 2 \
        -H "Accept: application/vnd.github+json" \
        ${token:+-H "Authorization: Bearer ${token}"} \
        "$endpoint")"
    python3 -c '
import json, sys, re
pattern = sys.argv[1]
d = json.load(sys.stdin)
tag = d.get("tag_name", "")
for a in d.get("assets", []):
    name = a.get("name", "")
    url = a.get("browser_download_url", "")
    if re.search(pattern, name) and url:
        print(url)
        print(tag)
        sys.exit(0)
print(f"no asset matching {pattern!r} in {tag!r}", file=sys.stderr)
sys.exit(1)
' "$pattern" <<<"$json"
}

write_desktop_entry() {
    local id="$1" name="$2" categories="$3" comment="$4" args="$5" wmclass="$6" mime="$7"
    local exec_path="$APPIMAGE_DIR/$id.AppImage"
    {
        echo "[Desktop Entry]"
        echo "Type=Application"
        echo "Name=$name"
        echo "Comment=$comment"
        echo "Exec=\"$exec_path\" $args"
        echo "Icon=$id"
        echo "Terminal=false"
        echo "Categories=$categories"
        [ -n "$wmclass" ] && echo "StartupWMClass=$wmclass"
        [ -n "$mime" ] && echo "MimeType=$mime"
        echo "X-Mardock-AppImage=true"
    } > "$DESKTOP_DIR/$id.desktop"
    chmod 0644 "$DESKTOP_DIR/$id.desktop"
}

while IFS= read -r manifest_line; do
    case "$manifest_line" in
        ''|'#'*) continue ;;
    esac
    # Split esplicito su TAB: IFS=$'\t' comprime i campi vuoti consecutivi
    # (lo sha vuoto con version=latest faceva slittare tutti i campi successivi).
    mapfile -d '' -t fields < <(
        python3 -c 'import sys; line=sys.stdin.readline().rstrip("\r\n"); sys.stdout.buffer.write(b"\0".join(x.encode() for x in line.split("\t"))+b"\0")' <<<"$manifest_line"
    )
    id="${fields[0]:-}"; name="${fields[1]:-}"; repo="${fields[2]:-}"; version="${fields[3]:-}"
    pattern="${fields[4]:-}"; sha="${fields[5]:-}"; categories="${fields[6]:-}"
    comment="${fields[7]:-}"; args="${fields[8]:-}"; wmclass="${fields[9]:-}"; mime="${fields[10]:-}"

    url=""
    resolved_tag="$version"
    sha="${sha//$'\r'/}"; sha="${sha#"${sha%%[![:space:]]*}"}"; sha="${sha%"${sha##*[![:space:]]}"}"
    if [ -n "${repo:-}" ] && [ -n "${pattern:-}" ]; then
        echo "===> AppImage: $name ($id) [$repo@$version]"
        resolved_file="$(mktemp)"
        resolve_github_asset "$repo" "$version" "$pattern" > "$resolved_file" || {
            cat "$resolved_file" >&2; rm -f "$resolved_file"; exit 1;
        }
        mapfile -t resolved < "$resolved_file"
        rm -f "$resolved_file"
        url="${resolved[0]:-}"
        resolved_tag="${resolved[1]:-$version}"
        [ -n "$url" ] || { echo "Impossibile risolvere asset per $id"; exit 1; }
        echo "    release $resolved_tag: $url"
    else
        # Compatibilita' col vecchio formato: repo contiene gia' l'URL completo.
        url="$repo"
        echo "===> AppImage: $name ($id)"
    fi
    fetch_verified "$url" "$APPIMAGE_DIR/$id.AppImage" "${sha:-}"
    chmod 0755 "$APPIMAGE_DIR/$id.AppImage"
    write_desktop_entry "$id" "$name" "$categories" "$comment" "$args" "$wmclass" "$mime"
    if [ -f "/ctx/appimages/icons/$id.png" ]; then
        install -m 0644 "/ctx/appimages/icons/$id.png" "$ICON_DIR/$id.png"
    fi
done < "$APPIMAGE_MANIFEST"

## ==========================================
## STRUMENTI CLI (binari upstream, versioni pinnate)
## ==========================================
# Sono installati in /usr/bin perche' servono a tutti gli utenti. Gli
# aggiornamenti automatici in-place non possono scrivere /usr: si aggiornano
# ricostruendo l'immagine.

install_tarball_bin() {
    local url="$1" sha="$2" member="$3" dest="$4"
    local tmp
    tmp="$(mktemp -d)"
    curl -fL --retry 3 --retry-delay 2 -o "$tmp/pkg.tar.gz" "$url"
    printf '%s  %s\n' "$sha" "$tmp/pkg.tar.gz" | sha256sum -c -
    tar -xzf "$tmp/pkg.tar.gz" -C "$tmp" "$member"
    install -m 0755 "$tmp/$member" "$dest"
    rm -rf "$tmp"
}

echo "===> CLI: gh"
install_tarball_bin \
    "https://github.com/cli/cli/releases/download/v2.106.0/gh_2.106.0_linux_amd64.tar.gz" \
    "a476449fa9625413c54a3734eded62e9e480e49f421ff08e7f3b3879c059a033" \
    "gh_2.106.0_linux_amd64/bin/gh" \
    "/usr/bin/gh"

echo "===> CLI: zoxide"
install_tarball_bin \
    "https://github.com/ajeetdsouza/zoxide/releases/download/v0.10.0/zoxide-0.10.0-x86_64-unknown-linux-musl.tar.gz" \
    "2d93385b99f3e82cf2701609a1bffcad863fbeb75aa3fe7eb6be4d29be68b1ae" \
    "zoxide" \
    "/usr/bin/zoxide"

echo "===> CLI: uv"
install_tarball_bin \
    "https://github.com/astral-sh/uv/releases/download/0.13.5/uv-x86_64-unknown-linux-gnu.tar.gz" \
    "f68d291c75783122dad58ab77def0e13f3233f358731db5d6d7e8715603b928f" \
    "uv-x86_64-unknown-linux-gnu/uv" \
    "/usr/bin/uv"
ln -sf uv /usr/bin/uvx

echo "===> CLI: superfile (spf)"
install_tarball_bin \
    "https://github.com/yorukot/superfile/releases/download/v1.6.0/superfile-linux-v1.6.0-amd64.tar.gz" \
    "d45b0e95072629a6aa7983a84eedca9cd7a98861e67ef91be1415496e3dda309" \
    "./dist/superfile-linux-v1.6.0-amd64/spf" \
    "/usr/bin/spf"

echo "===> CLI: kubectl"
tmpk="$(mktemp)"
curl -fL --retry 3 --retry-delay 2 -o "$tmpk" \
    "https://dl.k8s.io/release/v1.37.2/bin/linux/amd64/kubectl"
printf '%s  %s\n' \
    "c04487523e7aa7d1493f7808174c899db93d7a9cf57531420cd76b9bd415f8f4" "$tmpk" | sha256sum -c -
install -m 0755 "$tmpk" /usr/bin/kubectl
rm -f "$tmpk"

# Aggiorna cache icone/desktop database (best-effort)
gtk-update-icon-cache -f /usr/share/icons/hicolor 2>/dev/null || true
update-desktop-database /usr/share/applications 2>/dev/null || true
