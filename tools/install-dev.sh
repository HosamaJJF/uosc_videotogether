#!/bin/sh
set -eu

usage() {
    echo "Usage: $0 --config-dir /path/to/mpv-config" >&2
    exit 2
}

if [ "$#" -ne 2 ] || [ "$1" != "--config-dir" ]; then
    usage
fi

mpv_config_dir=$2
case "$mpv_config_dir" in
    /*) ;;
    *) echo "--config-dir must be an absolute path" >&2; exit 2 ;;
esac
if [ "$mpv_config_dir" = "/" ]; then
    echo "Refusing to use / as the config directory" >&2
    exit 2
fi
project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
script_target="$mpv_config_dir/scripts/uosc_videotogether"
option_target="$mpv_config_dir/script-opts/uosc_videotogether.conf"

if [ -e "$script_target" ] && [ ! -f "$script_target/.uosc_videotogether-dev" ]; then
    echo "Refusing to replace unmanaged path: $script_target" >&2
    exit 1
fi

goos=$(go env GOOS)
case "$goos" in
    darwin) agent_name=uosc-videotogether-agent-darwin ;;
    windows) agent_name=uosc-videotogether-agent-windows.exe ;;
    linux) agent_name=uosc-videotogether-agent-linux ;;
    *) echo "Unsupported GOOS: $goos" >&2; exit 1 ;;
esac

build_dir="$project_dir/build/dev"
mkdir -p "$build_dir" "$mpv_config_dir/scripts" "$mpv_config_dir/script-opts"
GOCACHE="$project_dir/.cache/go-build" \
GOMODCACHE="$project_dir/.cache/go-mod" \
    go build -trimpath -o "$build_dir/$agent_name" ./cmd/uosc-videotogether-agent

rm -rf "$script_target"
mkdir -p "$script_target/bin"
cp "$project_dir/scripts/uosc_videotogether/main.lua" "$script_target/main.lua"
cp "$build_dir/$agent_name" "$script_target/bin/$agent_name"
chmod +x "$script_target/bin/$agent_name"
touch "$script_target/.uosc_videotogether-dev"
cp "$project_dir/script-opts/uosc_videotogether.conf" "$option_target"

echo "Installed development build into: $mpv_config_dir"
echo "Open the menu from button:videotogether in uosc, or with Ctrl+Shift+v."
