#!/bin/sh
# Install the latest published Moss without developer tools or dependencies.
set -eu

fail() { printf '%s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || fail 'Moss requires macOS.'
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail 'Moss requires macOS 14 or newer.'
[ -n "${HOME:-}" ] || fail 'HOME must be set to install Moss.'

if [ -n "${MOSS_INSTALL_DIR:-}" ]; then
    install_dir=$MOSS_INSTALL_DIR
else
    install_dir=$HOME/Applications
fi
case "$install_dir" in /*) ;; *) fail 'MOSS_INSTALL_DIR must be an absolute path.' ;; esac
mkdir -p "$install_dir"
[ -w "$install_dir" ] || fail "Cannot write to $install_dir. Set MOSS_INSTALL_DIR to a writable absolute path and run again."

work=$(mktemp -d)
stage=''
cleanup() {
    if [ -n "$stage" ]; then
        if [ -d "$stage/previous.app" ] && [ ! -e "$install_dir/Moss.app" ]; then
            mv "$stage/previous.app" "$install_dir/Moss.app"
        fi
        rm -rf "$stage"
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# Resolve the release once so a concurrent publication cannot mix assets.
repo=https://github.com/ejohane/moss
release_url=$(curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 -o /dev/null -w '%{url_effective}' "$repo/releases/latest")
case "$release_url" in "$repo"/releases/tag/v*) ;; *) fail 'Could not resolve the latest Moss release.' ;; esac
version=${release_url##*/}
case "$version" in *[!v0-9.]*|v) fail 'Unexpected release version.' ;; esac
printf 'Downloading Moss %s…\n' "$version"
for asset in Moss.zip Moss.zip.sha256; do
    curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 "$repo/releases/download/$version/$asset" -o "$work/$asset"
done
(cd "$work" && shasum -a 256 -c Moss.zip.sha256)
ditto -x -k "$work/Moss.zip" "$work"
codesign --verify --deep --strict -R '=anchor apple generic and identifier "com.erikjohansson.Moss" and certificate leaf[subject.OU] = "TRA7965NM5"' "$work/Moss.app"
spctl --assess --type execute "$work/Moss.app"

# Let Moss finish writing normally instead of terminating a running session.
if pgrep -x Moss >/dev/null; then
    fail 'Quit Moss with Command-Q, then run this installer again. You can also use Moss → Check for Updates….'
fi
[ ! -L "$install_dir/Moss.app" ] || fail 'The existing Moss.app is a symbolic link; move it before installing.'
stage=$(mktemp -d "$install_dir/.moss-install.XXXXXX")
ditto "$work/Moss.app" "$stage/Moss.app"
if [ -e "$install_dir/Moss.app" ]; then
    mv "$install_dir/Moss.app" "$stage/previous.app"
fi
mv "$stage/Moss.app" "$install_dir/Moss.app"
printf 'Installed Moss %s in %s.\n' "$version" "$install_dir"

# The moss CLI ships inside the app. Link it only where the user already keeps
# personal tools (or when asked), so the installer never edits shell profiles.
cli=$install_dir/Moss.app/Contents/Helpers/moss
bin_dir=$HOME/.local/bin
if [ -d "$bin_dir" ] || [ "${MOSS_LINK_CLI:-0}" = 1 ]; then
    mkdir -p "$bin_dir"
    if [ -e "$bin_dir/moss" ] && [ ! -L "$bin_dir/moss" ]; then
        printf 'Left %s alone: it is not a link. Remove it and run again to link the moss CLI.\n' "$bin_dir/moss"
    else
        ln -sf "$cli" "$bin_dir/moss"
        printf 'Linked the moss CLI: %s -> %s\n' "$bin_dir/moss" "$cli"
        case ":${PATH:-}:" in
            *":$bin_dir:"*) ;;
            *) printf 'Add %s to your PATH to run moss from any shell.\n' "$bin_dir" ;;
        esac
    fi
else
    printf 'To use the moss CLI, run:\n  mkdir -p ~/.local/bin && ln -sf "%s" ~/.local/bin/moss\n' "$cli"
    printf 'or rerun this installer with MOSS_LINK_CLI=1. Moss → Settings can also link it.\n'
fi
open "$install_dir/Moss.app"
