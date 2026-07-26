#!/bin/sh
set -eu

version=${1:-1.0.1}
project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
dist_dir="$project_dir/dist"
release_dir="$project_dir/release"
stage_dir="$project_dir/build/release"

case "$version" in
    *[!0-9.]*|'') echo "Version must contain only digits and dots" >&2; exit 2 ;;
esac

for tool in zip tar; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Required tool not found: $tool" >&2
        exit 1
    fi
done

"$project_dir/tools/build-all.sh"

rm -rf "$release_dir" "$stage_dir"
mkdir -p "$release_dir" "$stage_dir"

package() {
    platform=$1
    source_agent=$2
    installed_agent=$3
    format=$4
    package_name="uosc_videotogether-v${version}-${platform}"
    root="$stage_dir/$package_name"
    plugin_dir="$root/scripts/uosc_videotogether"

    mkdir -p "$plugin_dir/bin" "$plugin_dir/LICENSES" "$root/script-opts"
    cp "$project_dir/scripts/uosc_videotogether/main.lua" "$plugin_dir/main.lua"
    cp "$project_dir/LICENSE" "$plugin_dir/LICENSE"
    cp "$project_dir/LICENSES/gorilla-websocket-BSD-2-Clause.txt" \
        "$plugin_dir/LICENSES/gorilla-websocket-BSD-2-Clause.txt"
    cp "$project_dir/script-opts/uosc_videotogether.conf" \
        "$root/script-opts/uosc_videotogether.conf"
    cp "$dist_dir/$source_agent" "$plugin_dir/bin/$installed_agent"
    chmod +x "$plugin_dir/bin/$installed_agent"

    if [ "$format" = "zip" ]; then
        (
            cd "$root"
            zip -q -r "$release_dir/$package_name.zip" scripts script-opts
        )
    else
        (
            cd "$root"
            tar -czf "$release_dir/$package_name.tar.gz" scripts script-opts
        )
    fi
}

package windows-x64 uosc-videotogether-agent-windows-amd64.exe \
    uosc-videotogether-agent-windows.exe zip
package macos-arm64 uosc-videotogether-agent-darwin-arm64 \
    uosc-videotogether-agent-darwin zip
package macos-x64 uosc-videotogether-agent-darwin-amd64 \
    uosc-videotogether-agent-darwin zip
package linux-x64 uosc-videotogether-agent-linux-amd64 \
    uosc-videotogether-agent-linux tar

(
    cd "$release_dir"
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 uosc_videotogether-v"$version"-* > SHA256SUMS
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum uosc_videotogether-v"$version"-* > SHA256SUMS
    else
        echo "Neither shasum nor sha256sum is available" >&2
        exit 1
    fi
)

echo "Release assets are in: $release_dir"
