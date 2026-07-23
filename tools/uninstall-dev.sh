#!/bin/sh
set -eu

if [ "$#" -ne 2 ] || [ "$1" != "--config-dir" ]; then
    echo "Usage: $0 --config-dir /path/to/mpv-config" >&2
    exit 2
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
script_target="$mpv_config_dir/scripts/uosc_videotogether"
option_target="$mpv_config_dir/script-opts/uosc_videotogether.conf"

if [ ! -f "$script_target/.uosc_videotogether-dev" ]; then
    echo "Refusing to remove an installation without the development marker: $script_target" >&2
    exit 1
fi

rm -rf "$script_target"
rm -f "$option_target"
echo "Removed the uosc_videotogether development installation."
