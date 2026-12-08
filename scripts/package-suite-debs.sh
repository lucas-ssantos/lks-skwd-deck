#!/bin/sh
set -eu

deck_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
workspace_root=$(CDPATH= cd -- "$deck_root/.." && pwd -P)
wall_root="$workspace_root/lks-skwd-wall"
paper_root="$workspace_root/lks-skwd-paper"
lens_root="$workspace_root/lks-skwd-lens"

for component in "$wall_root" "$paper_root" "$lens_root"; do
    if [ ! -f "$component/Cargo.toml" ]; then
        echo "missing component repository: $component" >&2
        exit 1
    fi
done

read_version() {
    sed -n 's/^version = "\([^"]*\)"/\1/p' "$1/Cargo.toml" | head -n 1
}

version=$(read_version "$deck_root")
case "$version" in
    *[!0-9.a-zA-Z+-]*|"")
        echo "invalid suite version: $version" >&2
        exit 1
        ;;
esac
for component in "$wall_root" "$paper_root" "$lens_root"; do
    component_version=$(read_version "$component")
    if [ "$component_version" != "$version" ]; then
        echo "component version mismatch: $component has $component_version, expected $version" >&2
        exit 1
    fi
done

base_version=$(printf '%s\n' "$version" | sed 's/-/~/g')
package_version="${base_version}-1"
architecture=$(dpkg --print-architecture)
case "$architecture" in
    amd64|arm64) ;;
    *)
        echo "unsupported Debian architecture: $architecture" >&2
        exit 1
        ;;
esac

output=${1:-"$deck_root/target/debian/skwd-suite_${package_version}"}
case "$output" in
    /*) ;;
    *) output="$deck_root/$output" ;;
esac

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

export CMAKE_POLICY_VERSION_MINIMUM="${CMAKE_POLICY_VERSION_MINIMUM:-3.5}"
cargo build --manifest-path "$deck_root/Cargo.toml" --locked --release --workspace
cargo build --manifest-path "$wall_root/Cargo.toml" --locked --release
cargo build --manifest-path "$paper_root/Cargo.toml" --locked --release --workspace
cargo build --manifest-path "$lens_root/Cargo.toml" --locked --release --workspace

package_output="$temporary/packages"
mkdir -p "$package_output"
"$deck_root/scripts/package-deb.sh" "$package_output"

SKWD_WALL_BIN_DIR="$wall_root/target/release" \
    "$wall_root/scripts/package-stage.sh" "$temporary/stage-wall"
SKWD_PAPER_BIN_DIR="$paper_root/target/release" \
    "$paper_root/scripts/package-stage.sh" "$temporary/stage-paper"
SKWD_LENS_RELEASE_BIN_DIR="$lens_root/target/release" \
    "$lens_root/scripts/package-stage.sh" "$temporary/stage-lens"

build_component_deb() {
    package=$1
    description=$2
    extra_depends=$3
    stage=$4

    set --
    binary_count=0
    for binary in "$stage"/usr/bin/*; do
        if [ -f "$binary" ] && [ -x "$binary" ]; then
            set -- "$@" -e "$binary"
            binary_count=$((binary_count + 1))
        fi
    done
    if [ "$binary_count" -eq 0 ]; then
        echo "no executable binaries staged for $package" >&2
        return 1
    fi

    mkdir -p "$temporary/debian"
    printf 'Source: skwd-suite\n\nPackage: %s\nArchitecture: %s\n' \
        "$package" "$architecture" > "$temporary/debian/control"
    shlibs_output="$temporary/shlibs-$package"
    if ! (cd "$temporary" && \
        dpkg-shlibdeps -O --package="$package" -l"$stage/usr/bin" "$@") \
        > "$shlibs_output"; then
        echo "could not determine shared-library dependencies for $package" >&2
        return 1
    fi
    shlibs=$(sed -n 's/^shlibs:Depends=//p' "$shlibs_output")
    if [ -z "$shlibs" ]; then
        echo "could not determine shared-library dependencies for $package" >&2
        return 1
    fi
    depends=$shlibs
    if [ -n "$extra_depends" ]; then
        depends="$depends, $extra_depends"
    fi

    mkdir -p "$stage/DEBIAN"
    installed_size=$(du -sk "$stage" | awk '{print $1}')
    cat > "$stage/DEBIAN/control" <<EOF
Source: skwd-suite
Package: $package
Version: $package_version
Section: graphics
Priority: optional
Architecture: $architecture
Maintainer: liixini <liixini@users.noreply.github.com>
Installed-Size: $installed_size
Depends: $depends
Description: $description
Homepage: https://github.com/liixini/skwd-wall/tree/v2
EOF
    dpkg-deb --build --root-owner-group \
        "$stage" "$package_output/${package}_${package_version}_${architecture}.deb" >/dev/null
    printf 'built %s\n' "$package_output/${package}_${package_version}_${architecture}.deb"
}

build_component_deb \
    skwd-wall-v2 \
    "GPU-rendered wallpaper picker for Skwd" \
    "skwd-deck (= $package_version)" \
    "$temporary/stage-wall"
build_component_deb \
    skwd-paper \
    "Wallpaper composition controller and rendering tools" \
    "" \
    "$temporary/stage-paper"
build_component_deb \
    skwd-lens \
    "Semantic indexing and natural-language wallpaper search" \
    "" \
    "$temporary/stage-lens"

suite_stage="$temporary/stage-suite"
mkdir -p "$suite_stage/DEBIAN"
cat > "$suite_stage/DEBIAN/control" <<EOF
Source: skwd-suite
Package: skwd-suite
Version: $package_version
Section: metapackages
Priority: optional
Architecture: all
Maintainer: liixini <liixini@users.noreply.github.com>
Depends: skwd-wall-v2 (= $package_version), skwd-deck (= $package_version), skwd-paper (= $package_version), skwd-lens (= $package_version)
Description: Skwd wallpaper suite
 Metapackage installing all Skwd applications.
Homepage: https://github.com/liixini/skwd-wall/tree/v2
EOF
dpkg-deb --build --root-owner-group \
    "$suite_stage" "$package_output/skwd-suite_${package_version}_all.deb" >/dev/null

mkdir -p "$output"
for package in "$package_output"/*.deb; do
    mv -f -- "$package" "$output/"
done
printf 'all Debian packages are in %s\n' "$output"
printf 'install the local set together with: sudo apt install "%s"/*.deb\n' "$output"
