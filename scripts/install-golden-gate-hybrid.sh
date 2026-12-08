#!/bin/bash
# SPDX-License-Identifier: BSD-3-Clause-Clear
# Add the 890M to the AuxKC after Beta 9 finish installs the NVIDIA package.
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

fail() { printf '%s\n' "$*" >&2; exit 1; }
if [ "$#" -lt 4 ]; then
    fail "Usage: $0 KIT SYSTEM DATA HYBRID_PLIST [--framebuffer-only] [--apply]"
fi
kit=$(cd "$1" && pwd -P) || fail 'The Beta 9 kit directory was not found.'
system=${2%/} data=${3%/} config=$4
[ "$2" != / ] || system=/
[ "$3" != / ] || data=/
shift 4
mode=--dry-run
accel=(--accel)
for option in "$@"; do
    case "$option" in
        --apply) mode=--apply ;;
        --framebuffer-only) accel=() ;;
        *) fail "Unknown option: $option" ;;
    esac
done

installer=$kit/driver_test/install-igpu.sh
helper=$kit/driver/auxkcload-job.sh
matches_hash() { [ -f "$1" ] && [ "$(shasum -a 256 < "$1" | cut -d ' ' -f 1)" = "$2" ]; }
matches_hash "$installer" 9fd87e56f40af92dd1398dd3c4902883bf1d42d6fbb2021221ce946aeb3db583 &&
    matches_hash "$helper" b1010e1ed4ec181bc12c72746c4c462631091dbd9cec8d3c83f22b89ac97ad62 &&
    matches_hash "$kit/driver_test/gpu-firmware.txt" 69dad0c29eae90af06c183ad4f92a2a8f3adfe28a5740631c43399d2babd17d2 ||
    fail 'Use the extracted Liberator Beta 9 release kit.'

plist_value() { plutil -extract "$1" raw -o - "$2"; }
args=$(plist_value NVRAM.Add.7C436110-AB2A-4BBB-A880-FE41995C9F82.boot-args "$config") ||
    fail 'The Hybrid plist is missing boot-args.'
case " $args " in
    *' nmxamd=3 nvfb=1 nvaccel=1 '*) ;;
    *) fail 'Prepare the staged Hybrid EFI with prepare-golden-gate-efi.py first.' ;;
esac
case " $args " in
    *' nmxfb_pipe=1 '*)
        [ "${#accel[@]}" = 1 ] || fail 'Prepare a framebuffer-only EFI to use --framebuffer-only.' ;;
    *)
        [ "${#accel[@]}" = 0 ] || fail 'The EFI lacks nmxfb_pipe=1 for the selected 890M Metal profile.' ;;
esac

read_volume() {
    local info mount
    info=$(diskutil info -plist "$1") || return 1
    mount=$(printf '%s' "$info" | plist_value MountPoint -) || return 1
    [ "$mount" = "$1" ] || return 1
    printf '%s' "$info" | plist_value APFSVolumeGroupID -
}

[ -n "$system" ] && [ -n "$data" ] && [ "$system" != "$data" ] || fail 'Specify two distinct macOS 27 mounts.'
system_group=$(read_volume "$system") || fail 'The System path must be an APFS mount.'
data_group=$(read_volume "$data") || fail 'The Data path must be an APFS mount.'
[ -n "$system_group" ] && [ "$system_group" = "$data_group" ] ||
    fail 'The System and Data mounts must belong to the same APFS volume group.'
[ "$(plist_value ProductBuildVersion "${system%/}/System/Library/CoreServices/SystemVersion.plist")" = 26B123 ] ||
    fail 'The target System mount must contain macOS 27.2 build 26B123.'
[ "$system" != / ] || fail 'Run this from Tahoe against the mounted Golden Gate volume group.'

nvidia_record=$data/Library/NullMoth/golden-gate/driver/added.list
[ -f "$nvidia_record" ] && grep -q '^/Library/Extensions/NVAccel\.kext/' "$nvidia_record" &&
    [ -f "$data/Library/Extensions/NVAccel.kext/Contents/MacOS/NVAccel" ] ||
    fail 'Run Liberator finish with the NVIDIA package on this volume group first.'
if [ "${#accel[@]}" = 0 ] && [ -d "$data/Library/Extensions/NMXAccel.kext" ]; then
    fail 'The target already has NMXAccel. Revert the iGPU package before using framebuffer-only.'
fi
if [ "$mode" = --apply ] && [ "$(id -u)" != 0 ]; then
    fail 'Applying to the macOS 27 volume group requires root.'
fi

repo=$(cd "$(dirname "$0")/.." && pwd -P)
export GA403WM_FIRMWARE_CACHE=${GA403WM_FIRMWARE_CACHE:-$repo/build/golden-gate-beta9/firmware-cache}
work=$(mktemp -d -t ga403wm-hybrid)
trap 'rm -rf "$work"' EXIT
mkdir "$work/driver" "$work/driver_test"
cp "$helper" "$work/driver/"
patched=$work/driver_test/install-igpu.sh
patch -s -F 0 -o "$patched" "$installer" "$repo/patches/golden-gate/keep-nvidia-aux-loader.diff"

/bin/bash "$patched" --payload "$kit/driver_test" --system "$system" --data "$data" \
    ${accel[@]+"${accel[@]}"} --dry-run
if [ "$mode" = --apply ]; then
    /bin/bash "$patched" --payload "$kit/driver_test" --system "$system" --data "$data" \
        ${accel[@]+"${accel[@]}"} --apply
    [ "$(cat "$data/Library/NullMoth/bringup/graphics-path")" = test ] ||
        fail 'The AMD WindowServer route was not written.'
fi
