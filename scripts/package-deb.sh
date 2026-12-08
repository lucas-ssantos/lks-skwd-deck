#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
output=${1:-"$root/target/debian"}
case "$output" in
    /*) ;;
    *) output="$root/$output" ;;
esac

architecture=$(dpkg --print-architecture)
case "$architecture" in
    amd64|arm64) ;;
    *)
        echo "unsupported Debian architecture: $architecture" >&2
        exit 1
        ;;
esac

version=$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$root/Cargo.toml" | head -n 1)
case "$version" in
    *[!0-9.a-zA-Z+-]*|"")
        echo "invalid Deck version: $version" >&2
        exit 1
        ;;
esac
base_version=$(printf '%s\n' "$version" | sed 's/-/~/g')
# Keep the suite version exact: the installed GUI depends on this exact Deck version.
package_version="${base_version}-1"

temporary=$(mktemp -d)
cleanup() {
    [ -n "${temporary:-}" ] || return 0
    case "$temporary" in
        "${TMPDIR:-/tmp}"/tmp.*) ;;
        *) echo "refusing to remove unexpected temporary path: $temporary" >&2; return 0 ;;
    esac
    [ ! -L "$temporary" ] || return 0
    [ ! -e "$temporary" ] || rm -rf -- "$temporary"
}
trap cleanup EXIT HUP INT TERM

CMAKE_POLICY_VERSION_MINIMUM="${CMAKE_POLICY_VERSION_MINIMUM:-3.5}" \
    cargo build --manifest-path "$root/Cargo.toml" --release --workspace

stage="$temporary/stage"
mkdir "$stage"
SKWD_DECK_BIN_DIR="$root/target/release" "$root/scripts/package-stage.sh" "$stage"
mkdir -p "$stage/DEBIAN" "$stage/usr/share/doc/skwd-deck" "$temporary/debian"
# Steamworks is shipped as a separate optional package, not in skwd-deck.
rm -f -- "$stage/usr/bin/skwd-steam" "$stage/usr/bin/libsteam_api.so"
install -m644 "$root/LICENSE" "$stage/usr/share/doc/skwd-deck/copyright"
cp "$root/packaging/debian/control" "$temporary/debian/control"
printf 'skwd-suite (%s) unstable; urgency=medium\n\n  * Local build.\n\n -- liixini <liixini@users.noreply.github.com>  %s\n' \
    "$package_version" "$(date -R)" > "$temporary/debian/changelog"
gzip -n -9 < "$temporary/debian/changelog" \
    > "$stage/usr/share/doc/skwd-deck/changelog.Debian.gz"

shlibs=$(
    cd "$temporary"
    dpkg-shlibdeps -O --package=skwd-deck -l"$stage/usr/bin" \
        -e"$stage/usr/bin/skwd-walld" \
        -e"$stage/usr/bin/skwd-wall-scan" \
        -e"$stage/usr/bin/skwd-wall-effects" \
        -e"$stage/usr/bin/skwd-wall-draw" \
        -e"$stage/usr/bin/skwd-helm" |
        sed -n 's/^shlibs:Depends=//p'
)
if [ -z "$shlibs" ]; then
    echo "could not determine shared-library dependencies for skwd-deck" >&2
    exit 1
fi

installed_size=$(du -sk "$stage" | awk '{print $1}')
cat > "$stage/DEBIAN/control" <<EOF
Source: skwd-suite
Package: skwd-deck
Version: $package_version
Section: x11
Priority: optional
Architecture: $architecture
Maintainer: liixini <liixini@users.noreply.github.com>
Installed-Size: $installed_size
Depends: init-system-helpers (>= 1.52), $shlibs, skwd-paper (= $base_version-1)
Recommends: skwd-lens (= $base_version-1), skwd-drawing-model
Suggests: skwd-deck-steamworks (= $base_version-1), steamcmd
Description: control daemon and tools for Skwd
 Wallpaper control daemon, scanner, effects processor, and command-line client.
Homepage: https://github.com/liixini/skwd-wall/tree/v2
EOF

mkdir -p "$output"
package="$output/skwd-deck_${package_version}_${architecture}.deb"
dpkg-deb --build --root-owner-group "$stage" "$package"
printf 'built %s\n' "$package"
