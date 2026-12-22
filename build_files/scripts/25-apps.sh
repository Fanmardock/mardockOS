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
    curl -fL --connect-timeout 15 --retry 5 --retry-delay 5 --retry-all-errors -o "$out.part" "$url"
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
    local -a curl_args=(
        -fsSL
        --connect-timeout 15
        --max-time 60
        --retry 5
        --retry-delay 5
        --retry-all-errors
        -H "Accept: application/vnd.github+json"
    )
    if [ -n "$token" ]; then
        curl_args+=(-H "Authorization: Bearer ${token}")
    fi
    if ! json="$(curl "${curl_args[@]}" "$endpoint")"; then
        echo "Errore nella richiesta GitHub API per ${repo}@${version}: ${endpoint}" >&2
        return 1
    fi
    if [ -z "$json" ]; then
        echo "Risposta vuota da GitHub API per ${repo}@${version}: ${endpoint}" >&2
        return 1
    fi
    python3 -c '
import json, sys, re
pattern = sys.argv[1]
d = json.load(sys.stdin)
tag = d.get("tag_name", "")
for a in d.get("assets", []):
    name = a.get("name", "")
    url = a.get("browser_download_url", "")
    if re.search(pattern, name) and url:
        digest = a.get("digest") or ""
        if digest.startswith("sha256:"):
            digest = digest.split(":", 1)[1]
        print(url)
        print(tag)
        print(digest)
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
## STRUMENTI CLI (binari upstream, ultima release stabile)
## ==========================================
# Sono installati in /usr/bin perche' servono a tutti gli utenti. Gli
# aggiornamenti automatici in-place non possono scrivere /usr: si aggiornano
# ad ogni build dell'immagine risolvendo la release stabile piu' recente.

install_github_tarball_bin() {
    local repo="$1" pattern="$2" member_regex="$3" dest="$4"
    local resolved_file url tag sha tmp member
    local -a resolved members
    resolved_file="$(mktemp)"
    resolve_github_asset "$repo" "latest" "$pattern" > "$resolved_file" || {
        cat "$resolved_file" >&2; rm -f "$resolved_file"; return 1;
    }
    mapfile -t resolved < "$resolved_file"
    rm -f "$resolved_file"
    url="${resolved[0]:-}"
    tag="${resolved[1]:-}"
    sha="${resolved[2]:-}"
    [ -n "$url" ] || { echo "Impossibile risolvere asset per $repo" >&2; return 1; }
    echo "    release ${tag}: ${url}"

    tmp="$(mktemp -d)"
    curl -fL --connect-timeout 15 --retry 5 --retry-delay 5 --retry-all-errors -o "$tmp/pkg.tar.gz" "$url"
    if [ -n "$sha" ]; then
        printf '%s  %s\n' "$sha" "$tmp/pkg.tar.gz" | sha256sum -c -
    else
        echo "===> CLI: no sha digest from GitHub API for $(basename "$dest"), using downloaded file"
    fi
    mapfile -t members < <(tar -tzf "$tmp/pkg.tar.gz" | grep -E "$member_regex" || true)
    member="${members[0]:-}"
    [ -n "$member" ] || { echo "Membro matching '$member_regex' non trovato in $url" >&2; rm -rf "$tmp"; return 1; }
    tar -xzf "$tmp/pkg.tar.gz" -C "$tmp" "$member"
    install -m 0755 "$tmp/$member" "$dest"
    rm -rf "$tmp"
}

echo "===> CLI: gh"
install_github_tarball_bin \
    "cli/cli" \
    "^gh_.*_linux_amd64\.tar\.gz$" \
    "(^|/)bin/gh$" \
    "/usr/bin/gh"

echo "===> CLI: zoxide"
install_github_tarball_bin \
    "ajeetdsouza/zoxide" \
    "^zoxide-.*-x86_64-unknown-linux-musl\.tar\.gz$" \
    "^(\./)?zoxide$" \
    "/usr/bin/zoxide"

echo "===> CLI: uv"
install_github_tarball_bin \
    "astral-sh/uv" \
    "^uv-x86_64-unknown-linux-gnu\.tar\.gz$" \
    "(^|/)uv$" \
    "/usr/bin/uv"
ln -sf uv /usr/bin/uvx

echo "===> CLI: superfile (spf)"
install_github_tarball_bin \
    "yorukot/superfile" \
    "^superfile-linux-.*-amd64\.tar\.gz$" \
    "(^|/)spf$" \
    "/usr/bin/spf"

echo "===> CLI: kubectl"
kubectl_ver="$(curl -fsSL --connect-timeout 15 --max-time 60 --retry 5 --retry-delay 5 --retry-all-errors \
    "https://dl.k8s.io/release/stable.txt" | tr -d '[:space:]')"
[[ "$kubectl_ver" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
    echo "Versione kubectl non valida: '$kubectl_ver'" >&2; exit 1;
}
echo "    release ${kubectl_ver}: https://dl.k8s.io/release/${kubectl_ver}/bin/linux/amd64/kubectl"
tmpk="$(mktemp)"
curl -fL --connect-timeout 15 --retry 5 --retry-delay 5 --retry-all-errors -o "$tmpk" \
    "https://dl.k8s.io/release/${kubectl_ver}/bin/linux/amd64/kubectl"
kubectl_sha="$(curl -fsSL --connect-timeout 15 --max-time 60 --retry 5 --retry-delay 5 --retry-all-errors \
    "https://dl.k8s.io/release/${kubectl_ver}/bin/linux/amd64/kubectl.sha256" | tr -d '[:space:]')"
[ -n "$kubectl_sha" ] || { echo "Checksum sha256 vuoto per kubectl ${kubectl_ver}" >&2; rm -f "$tmpk"; exit 1; }
printf '%s  %s\n' "$kubectl_sha" "$tmpk" | sha256sum -c -
install -m 0755 "$tmpk" /usr/bin/kubectl
rm -f "$tmpk"

# Aggiorna cache icone/desktop database (best-effort)
gtk-update-icon-cache -f /usr/share/icons/hicolor 2>/dev/null || true
update-desktop-database /usr/share/applications 2>/dev/null || true