#!/bin/sh
set -eu

project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
dist_dir="$project_dir/dist"
mkdir -p "$dist_dir"

build() {
    target_os=$1
    target_arch=$2
    filename=$3
    echo "Building $target_os/$target_arch -> $filename"
    GOOS=$target_os GOARCH=$target_arch CGO_ENABLED=0 \
    GOCACHE="$project_dir/.cache/go-build" \
    GOMODCACHE="$project_dir/.cache/go-mod" \
        go build -trimpath -ldflags='-s -w' \
        -o "$dist_dir/$filename" ./cmd/uosc-videotogether-agent
}

cd "$project_dir"
build windows amd64 uosc-videotogether-agent-windows-amd64.exe
build darwin arm64 uosc-videotogether-agent-darwin-arm64
build darwin amd64 uosc-videotogether-agent-darwin-amd64
build linux amd64 uosc-videotogether-agent-linux-amd64

echo "Cross-platform agent binaries are in: $dist_dir"
