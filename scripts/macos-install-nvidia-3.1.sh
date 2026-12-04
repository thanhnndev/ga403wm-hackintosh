#!/bin/bash
# SPDX-License-Identifier: BSD-3-Clause-Clear
# NullMoth NVIDIA 3.1 (NVIDIA RM 620.70.06) under the 890M stack, live 2.7.1 -> 3.1. Run as root; one reboot afterwards.
#
# What moves to 3.1: NVRM/NVRMFB/NVAccel/NVRMAGDC, NVK (libvulkan_nouveau), the bundle's NVIDIA video libraries, the GPU
# firmware, upstream's boot guard / fallback / backlight jobs.
# What stays ours (restored byte for byte after the upstream installer):
#   - NMXGPU.kext, NMXAccel.kext (upstream does not install them; their UUIDs are checked)
#   - the NVMTL plugin, its translator, air-runtime, Resources (sass), and in nvmtl: RADV, libdrm, the ANV file, the ICD
#     json files, the Vulkan loader, air-opt, share/. Upstream's installer copies /Library/NullMoth/gpu-userland over
#     nvmtl, and that folder holds an OLD RADV, so nothing is restored from it.
#   - our nvrm610.conf lines (appended to 3.1's file in its "my settings" block, so later upstream updates keep them)
#   - our allow list
#   - no new kext: NMXAudio (and anything else new in /Library/Extensions) is moved out before our own relink.
#
# NVRM and the 890M (Step124): the live NVRM is our patched build that waits for NMXAMDFB before this card's MSI enable.
# Upstream 3.1 has no such wait. Pass ONE of:
#   --nvrm <NVRM.kext>   our 3.1 NVRM with the wait ported (built outside this repo)
#   --settle             keep upstream's NVRM; requires boot-arg nvrmsettle=5000 or more in config.plist, or in the
#                        current NVRAM when the ESP is not mounted (timer only, no handshake)
# GPU firmware (not in the package): already installed 620.70.06 files are reused, else pass ONE of:
#   --nvidia-run <NVIDIA-Linux-x86_64-620.70.06.run>   a file you already have (checked against upstream's pin)
#   --allow-fw-download                                upstream's installer downloads it (about 550 MB, download.nvidia.com)
#
#   scripts/macos-install-nvidia-3.1.sh --dry-run [--nvrm K | --settle] [--nvidia-run F | --allow-fw-download]
#   sudo scripts/macos-install-nvidia-3.1.sh <same options>
#   sudo scripts/macos-install-nvidia-3.1.sh --undo [/Library/NullMoth/nv31-...]     back to the saved 2.7.1 layering
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
HERE=$(cd "$(dirname "$0")" && pwd)
U=${SUDO_USER:-$(id -un)}; UH=$(eval echo "~$U")

TAR=${TAR:-$UH/efi-audit/upgrade-3.1/dl/nullmoth-nvidia-3.1.tar.gz}
TAR_SHA=e59b3183c53c9946fd123613bb06536a4a5c587120cb5383e62db6f1f672e4a1   # GitHub release v3.1 asset digest
RUN_SHA=29118e3abd08c07559bcca3d9c76238d039490af0362a2e5bcfcbe7204afd4b1   # package/fw_fetch.sh SHA_RUN
RM_VER=620.70.06
OLD_VER=2.7.1
# live layering this script was written against (2026-12-04). The two plugin pins gate only the start of an install
# (override with PLUGIN_UUID=/XLATE_UUID=); every later check compares with the backup, so a plugin installed after this
# script is expected and does not affect it. --undo does put the saved plugin and translator back.
NMXGPU_UUID=03C5CA1F-7DD3-3066-93DF-55FA72BFBB85       # out-58
NMXACCEL_UUID=724E18BD-CD93-3E4C-B16A-71CF819EB883
PLUGIN_UUID=${PLUGIN_UUID:-19C08B45-C293-3F2B-8DBB-119B28F61478}
XLATE_UUID=${XLATE_UUID:-92E6DBDA-F7F3-37C4-803F-62C943858447}
WAIT_STR='890M wait: NMXAMDFB registered'

E=/Library/Extensions; GB=/Library/GPUBundles; NM=/Library/NullMoth; LD=/Library/LaunchDaemons
B=$GB/NVMTLDriver.bundle; VK=$GB/nvmtl; ALLOW=$GB/nvmtl-allow.txt
KC=/Library/KernelCollections/AuxiliaryKernelExtensions.kc
GUID=7C436110-AB2A-4BBB-A880-FE41995C9F82
CFG=${CFG:-/Volumes/ESP/EFI/OC/config.plist}
NVK="NVRM NVAccel NVRMFB NVRMAGDC"
OURS_VK="libvulkan_radeon.dylib radeon_icd.json libvulkan_intel.dylib intel_icd.json libdrm.2.dylib libdrm_amdgpu.1.dylib libvulkan.1.4.362.dylib libvulkan.1.dylib libvulkan.dylib air-opt share"
OURS_BUNDLE="Contents/MacOS/NVMTLDriver Contents/MacOS/libnvmtl_translate.dylib Contents/MacOS/air-runtime Contents/Resources"
JOBS="bootguard lastgood backlight"

DRY=0 UNDO=0 UNDO_DIR="" NVRM_SRC="" SETTLE=0 FWRUN="" FWDL=0
while [[ $# -gt 0 ]]; do
    case $1 in
        --dry-run) DRY=1 ;;
        --undo) UNDO=1; if [[ ${2:-} == /* ]]; then UNDO_DIR=$2; shift; fi ;;
        --nvrm) NVRM_SRC=${2:?--nvrm needs a path}; shift ;;
        --settle) SETTLE=1 ;;
        --nvidia-run) FWRUN=${2:?--nvidia-run needs a path}; shift ;;
        --allow-fw-download) FWDL=1 ;;
        -h|--help) sed -n '2,29p' "$0"; exit 0 ;;
        *) echo "unknown argument $1"; exit 2 ;;
    esac
    shift
done

FAILS=0
die() { echo "STOP: $*" >&2; exit 1; }
chk() {  # <description> <command...>: a real run stops at the first failure, a dry run lists them all
    local what=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok    $what"; else
        echo "  FAIL  $what"; FAILS=$((FAILS + 1)); [[ $DRY == 1 ]] || die "$what"
    fi
}
run() { if [[ $DRY == 1 ]]; then echo "  would: $*"; else "$@"; fi; }
note() { echo "  $*"; }

uuid_of() { otool -l "$1" 2>/dev/null | awk '/LC_UUID/{f=1} f&&/uuid/{print $2; exit}'; }
kext_bin() { echo "$1/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist" 2>/dev/null)"; }
kext_uuid() { uuid_of "$(kext_bin "$1")"; }
is_uuid() { [[ $(uuid_of "$1") == "$2" ]]; }
sha_is() { [[ -f $1 && $(shasum -a 256 "$1" | cut -d' ' -f1) == "$2" ]]; }
has_str() { grep -qaF "$2" "$1"; }
in_kc() {  # <kc> <uuid>
    /usr/bin/python3 -I -c 'import sys; sys.exit(0 if bytes.fromhex(sys.argv[2].replace("-","")) in open(sys.argv[1],"rb").read() else 1)' "$1" "$2"
}
boot_args_next() {  # what the next boot gets: OpenCore's config.plist when the ESP is mounted, else the current NVRAM
    if [[ -r $CFG ]]; then /usr/libexec/PlistBuddy -c "Print :NVRAM:Add:$GUID:boot-args" "$CFG" 2>/dev/null
    else nvram boot-args 2>/dev/null | cut -f2-; fi
}
settle_arg_ok() {
    local v; v=$(boot_args_next | tr ' \t' '\n\n' | sed -n 's/^nvrmsettle=//p' | tail -1)
    [[ $v =~ ^[0-9]+$ ]] && ((v >= 5000))
}
fw_installed() { local f; for f in gsp_tu10x gsp_ga10x ucodes_tu10x ucodes_ga10x; do [[ -f $NM/nvfw/nvidia/$RM_VER/$f.bin ]] || return 1; done; }

verify_kc() {  # <kc> <names file> [with-wait]: every listed kext, at its on-disk UUID, must be in the collection
    local n u bad=0
    while read -r n; do
        u=$(kext_uuid "$E/$n.kext")
        if [[ -n $u ]] && in_kc "$1" "$u"; then echo "  $n $u in collection"; else echo "  $n ${u:-?} MISSING"; bad=1; fi
    done < "$2"
    [[ $(kext_uuid "$E/NMXGPU.kext") == "$NMXGPU_UUID" ]] || { echo "  NMXGPU on disk is not out-58"; bad=1; }
    if [[ ${3:-} == with-wait ]]; then has_str "$1" "$WAIT_STR" || { echo "  the NVRM 890M wait is not in $1"; bad=1; }; fi
    return $bad
}
relink() {  # <names file> [with-wait]
    local new=$KC.nv31
    rm -f "$new"
    kmutil create -n aux --volume-root / --allow-missing-kdk --kernel /System/Library/Kernels/kernel \
        -B /System/Library/KernelCollections/BootKernelExtensions.kc \
        -S /System/Library/KernelCollections/SystemKernelExtensions.kc \
        --repository "$E" -A "$new" -z || die "kmutil could not build the auxiliary collection (the old one stays)"
    verify_kc "$new" "$1" "${2:-}" || die "the new collection is wrong; not installed (the old one stays)"
    mv -f "$new" "$KC"; sync
    echo "  relinked; checking again in 45 s (kernelmanagerd once replaced a fresh collection, Step100b)"
    sleep 45
    verify_kc "$KC" "$1" "${2:-}" || die "the collection on disk changed after the relink; do not reboot; run --undo"
}
new_kexts_out() {  # <step dir> <folder name>: move kexts that were not there before
    local x n
    for x in "$E"/*.kext; do
        [[ -d $x ]] || continue; n=$(basename "$x")
        grep -qxF "$n" "$1/extensions.before" && continue
        mkdir -p "$1/$2"; rm -rf "$1/$2/$n"; mv "$x" "$1/$2/$n"; echo "  new kext $n moved to $1/$2"
    done
}
swap_in() {  # <saved copy> <live path>: replace by rename, so a running process keeps what it mapped
    local t=$2.nv31-new
    rm -rf "$t" "$2.nv31-old"
    if [[ -e $1 ]]; then ditto "$1" "$t"; fi
    if [[ -e $2 || -L $2 ]]; then mv "$2" "$2.nv31-old"; fi
    if [[ -e $t ]]; then mv "$t" "$2"; fi
    rm -rf "$2.nv31-old"
}

restore() {  # <step dir>
    local S=$1 BK=$1/bk k j n
    [[ -f $S/bk-complete ]] || die "$S holds no complete backup"
    echo "== restoring the saved $OLD_VER layering from $S"
    for n in NVMTLDriver libnvmtl_translate.dylib; do
        [[ $(uuid_of "$B/Contents/MacOS/$n") == $(uuid_of "$BK/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/$n") ]] ||
            echo "  note: $n $(uuid_of "$B/Contents/MacOS/$n") is replaced by the saved one; reinstall it afterwards if wanted"
    done
    for k in $NVK; do swap_in "$BK/Extensions/$k.kext" "$E/$k.kext"; chown -R 0:0 "$E/$k.kext"; chmod -R go-w "$E/$k.kext"; done
    new_kexts_out "$S" removed-by-undo
    for n in NVMTLDriver.bundle NVIDIAShared.bundle nvmtl nvmtl-allow.txt; do swap_in "$BK/GPUBundles/$n" "$GB/$n"; done
    for n in kexts driver-version os-major; do swap_in "$BK/NullMoth/$n" "$NM/$n"; done
    [[ ! -d $BK/NullMoth/nvfw ]] || ditto "$BK/NullMoth/nvfw" "$NM/nvfw"
    for j in $JOBS; do
        launchctl bootout "system/com.nullmoth.$j" 2>/dev/null || true
        rm -f "$LD/com.nullmoth.$j.plist" "$NM/$j.sh"
        [[ ! -f $BK/jobs/com.nullmoth.$j.plist ]] || cp -p "$BK/jobs/com.nullmoth.$j.plist" "$LD/"
        [[ ! -f $BK/jobs/$j.sh ]] || cp -p "$BK/jobs/$j.sh" "$NM/"
    done
    if [[ $(nvram boot-args 2>/dev/null | cut -f2-) != $(cat "$BK/boot-args") ]]; then
        nvram boot-args="$(cat "$BK/boot-args")" && echo "  NVRAM boot-args restored"
    fi
    nvram -d "$GUID:nullmoth-nv-starts" 2>/dev/null || true
    nvram -d "$GUID:nullmoth-ws-loop" 2>/dev/null || true
    sudo -u _windowserver /bin/test -r "$ALLOW" || die "WindowServer cannot read the restored allow list"
    for k in $NVK; do [[ $(kext_uuid "$E/$k.kext") == $(awk -v k="$k" '$1==k{print $2}' "$S/uuids.before") ]] || die "$k did not come back"; done
    is_uuid "$B/Contents/MacOS/NVMTLDriver" "$(uuid_of "$BK/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver")" || die "the plugin did not come back"
    echo "== relink"
    if has_str "$BK/AuxiliaryKernelExtensions.kc" "$WAIT_STR"; then relink "$S/linked.before" with-wait; else relink "$S/linked.before"; fi
    echo "restored; reboot to load it. The StrixSbxMap pins need: scripts/macos-install-strixsbxmap.sh --refresh (as your user)"
}

if [[ $UNDO == 1 ]]; then
    if [[ -z $UNDO_DIR ]]; then
        UNDO_DIR=$({ ls -d "$NM"/nv31-*/bk-complete 2>/dev/null || true; } | sort | tail -1); UNDO_DIR=${UNDO_DIR%/bk-complete}
    fi
    [[ -n $UNDO_DIR && -f $UNDO_DIR/bk-complete ]] || die "no nv31 backup found"
    if [[ $DRY == 1 ]]; then
        echo "dry run: would restore from $UNDO_DIR: $NVK, NVMTLDriver.bundle, nvmtl, allow list, NullMoth state, jobs,"
        echo "         boot-args, move out new kexts, relink and verify: $(tr '\n' ' ' < "$UNDO_DIR/linked.before")"
        exit 0
    fi
    [[ $EUID == 0 ]] || die "run as root"
    exec > >(tee -a "$UNDO_DIR/undo.log") 2>&1
    restore "$UNDO_DIR"
    exit 0
fi

[[ $DRY == 1 || $EUID == 0 ]] || die "run as root (or use --dry-run)"
TS=$(date -u +%Y%m%dT%H%M%SZ)
STEP=$NM/nv31-$TS
if [[ $DRY == 1 ]]; then
    W=$(mktemp -d "${TMPDIR:-/tmp}/nv31-dry.XXXXXX"); trap 'rm -rf "$W"' EXIT
    echo "DRY RUN: read-only checks, nothing outside $W is written"
else
    mkdir -p "$STEP"; chmod 755 "$STEP"; W=$STEP
    exec > >(tee -a "$STEP/install.log") 2>&1
fi

echo "== 0. checks"
chk "macOS 26" bash -c '[[ $(sw_vers -productVersion) == 26.* ]]'
chk "installed driver is $OLD_VER" bash -c "[[ \$(cat $NM/driver-version) == $OLD_VER ]]"
chk "NMXGPU is out-58 ($NMXGPU_UUID)" is_uuid "$E/NMXGPU.kext/Contents/MacOS/NMXGPU" "$NMXGPU_UUID"
chk "NMXAccel is $NMXACCEL_UUID" is_uuid "$E/NMXAccel.kext/Contents/MacOS/NMXAccel" "$NMXACCEL_UUID"
chk "plugin is $PLUGIN_UUID" is_uuid "$B/Contents/MacOS/NVMTLDriver" "$PLUGIN_UUID"
chk "translator is $XLATE_UUID" is_uuid "$B/Contents/MacOS/libnvmtl_translate.dylib" "$XLATE_UUID"
chk "live NVRM has the 890M wait" has_str "$E/NVRM.kext/Contents/MacOS/NVRM" "$WAIT_STR"
chk "no upstream install in progress" bash -c "[[ ! -e $NM/install.lock ]]"
chk "8 GB free" bash -c '(($(df -k /Library | awk "NR==2{print \$4}") > 8388608))'
if [[ -n $NVRM_SRC && $SETTLE == 0 ]]; then
    chk "--nvrm is a kext with the 890M wait" has_str "$NVRM_SRC/Contents/MacOS/NVRM" "$WAIT_STR"
    chk "--nvrm is built on RM $RM_VER" has_str "$NVRM_SRC/Contents/MacOS/NVRM" "$RM_VER"
elif [[ -z $NVRM_SRC && $SETTLE == 1 ]]; then
    chk "boot-arg nvrmsettle>=5000 is set (config.plist)" settle_arg_ok
else
    chk "exactly one of --nvrm or --settle" false
fi
if fw_installed; then note "ok    GPU firmware $RM_VER already installed"
elif [[ -n $FWRUN ]]; then chk "--nvidia-run matches upstream's pin" sha_is "$FWRUN" "$RUN_SHA"
else chk "GPU firmware source (--nvidia-run, or --allow-fw-download for ~550 MB)" test "$FWDL" = 1
fi
chk "package tarball is the verified 3.1 ($TAR)" sha_is "$TAR" "$TAR_SHA"

PKG=""
if sha_is "$TAR" "$TAR_SHA"; then
    mkdir -m 755 "$W/pkg"; tar --no-same-owner -xzf "$TAR" -C "$W/pkg"            # our own copy of the verified bytes
    x=$(find "$W/pkg" -maxdepth 3 -name install.sh -type f ! -path '*/legacy/*' | head -2)
    [[ $(echo "$x" | grep -c .) == 1 ]] && PKG=$(dirname "$x")
    chk "one install.sh in the package" test -n "$PKG"
fi
if [[ -n $PKG ]]; then
    chk "package VERSION is 3.1" bash -c "[[ \$(tr -cd '0-9.' < '$PKG/VERSION') == 3.1 ]]"
    chk "package SHA256SUMS" bash -c "cd '$PKG' && shasum -a 256 --strict -c SHA256SUMS --quiet"
    extra=$(ls "$PKG/Library/Extensions" 2>/dev/null | { grep -vE '^(NVRM|NVRMFB|NVRMAGDC|NVAccel|NVPrimarySelector|NMXAudio)\.kext$' || true; } | tr '\n' ' ')
    note "package kexts we do not know: ${extra:-none}"
    chk "package carries no NMXGPU/NMXAccel" bash -c "! ls -d '$PKG'/Library/Extensions/NMXGPU.kext '$PKG'/Library/Extensions/NMXAccel.kext 2>/dev/null"
    LC=$UH/ga403-logs/kext-undeclared-syms.sh
    set -- "$PKG/Library/Extensions/NVRMFB.kext" "$PKG/Library/Extensions/NVRMAGDC.kext" "$PKG/Library/NullMoth/kexts/26/NVAccel.kext" \
           "${NVRM_SRC:-$PKG/Library/Extensions/NVRM.kext}"
    chk "link check of the four 3.1 kexts ($LC)" bash "$LC" "$@"
fi

echo "== 1. upstream preflight (CHECK=1: test collection only)"
upstream() { env -u NM_PRIMARY_GPU -u NULLMOTH_DLSS -u NULLMOTH_GPU_BOOST -u NULLMOTH_SAFARI_GPU_COPY \
                 NULLMOTH_FW_RUN="$FWRUN" "$@" /bin/bash "$PKG/install.sh"; }
if [[ $DRY == 1 ]]; then note "would: CHECK=1 install.sh (needs root)"; else upstream CHECK=1 || die "upstream preflight failed; nothing changed"; fi

echo "== 2. backup -> $STEP"
if [[ $DRY == 1 ]]; then
    note "would save: $NVK, NVMTLDriver.bundle, NVIDIAShared.bundle, nvmtl, allow list, AuxKC, NullMoth kexts/nvfw/versions,"
    note "            jobs ($JOBS), boot-args, list of /Library/Extensions and of kexts linked in the AuxKC"
fi
: > "$W/linked.before"; : > "$W/uuids.before"; ls "$E" > "$W/extensions.before"
for x in "$E"/*.kext; do
    n=$(basename "$x" .kext); u=$(kext_uuid "$x"); [[ -n $u ]] || continue
    echo "$n $u" >> "$W/uuids.before"
    if [[ -r $KC ]] && in_kc "$KC" "$u"; then echo "$n" >> "$W/linked.before"; fi
done
note "linked in the live AuxKC: $(tr '\n' ' ' < "$W/linked.before")"
for k in $NVK NMXGPU NMXAccel; do chk "$k is in the live AuxKC" grep -qxF "$k" "$W/linked.before"; done
if [[ $DRY == 0 ]]; then
    mkdir -p "$STEP/bk/Extensions" "$STEP/bk/GPUBundles" "$STEP/bk/NullMoth" "$STEP/bk/jobs"
    for k in $NVK; do ditto "$E/$k.kext" "$STEP/bk/Extensions/$k.kext"; done
    for n in NVMTLDriver.bundle NVIDIAShared.bundle nvmtl nvmtl-allow.txt; do [[ ! -e $GB/$n ]] || ditto "$GB/$n" "$STEP/bk/GPUBundles/$n"; done
    for n in kexts nvfw driver-version os-major; do [[ ! -e $NM/$n ]] || ditto "$NM/$n" "$STEP/bk/NullMoth/$n"; done
    for j in $JOBS; do
        [[ ! -f $LD/com.nullmoth.$j.plist ]] || cp -p "$LD/com.nullmoth.$j.plist" "$STEP/bk/jobs/"
        [[ ! -f $NM/$j.sh ]] || cp -p "$NM/$j.sh" "$STEP/bk/jobs/"
    done
    cp -p "$KC" "$STEP/bk/AuxiliaryKernelExtensions.kc"
    nvram boot-args 2>/dev/null | cut -f2- > "$STEP/bk/boot-args"
    touch "$STEP/bk-complete"
    note "backup complete"
fi

echo "== 3. upstream installer"
ARMED=0
on_exit() {
    local rc=$?
    if [[ $ARMED == 1 && $rc != 0 ]]; then
        ARMED=0; trap - EXIT; echo "!! failed (rc $rc): putting the saved layering back"
        echo "!! if this does not end with 'restored', DO NOT REBOOT; run: sudo $HERE/macos-install-nvidia-3.1.sh --undo $STEP"
        restore "$STEP"
    fi
}
if [[ $DRY == 1 ]]; then
    note "would: install.sh (replaces $NVK, the bundle, nvmtl, firmware, allow list, jobs; builds and publishes an AuxKC)"
    note "       with NMXAudio in it, because this Mac has an HD Audio controller on macOS 26"
else
    trap on_exit EXIT; ARMED=1; trap "exit 1" INT TERM HUP; trap "" PIPE
    upstream || die "upstream install.sh failed"
fi

echo "== 4. our layer back"
run new_kexts_out "$STEP" removed
if [[ -n $NVRM_SRC ]]; then
    run swap_in "$NVRM_SRC" "$E/NVRM.kext"; run chown -R 0:0 "$E/NVRM.kext"; run chmod -R go-w "$E/NVRM.kext"
else
    note "NVRM: upstream 3.1, ordered after the 890M only by nvrmsettle"
fi
if [[ $DRY == 1 ]]; then
    note "would rebuild the bundle: 3.1's, with ours on top: $OURS_BUNDLE (re-signed ad hoc)"
    note "would restore into 3.1's nvmtl: $OURS_VK"
    note "would keep from 3.1: libvulkan_nouveau.dylib(+syms), nvk_icd.json, libnv{enc,dec,encvt}*.dylib, bundle Info.plist"
    note "would append our nvrm610.conf lines:"; grep -E '^(NVMTL|NVK|NVRM)_' "$VK/nvrm610.conf" | sed 's/^/          /'
    note "would restore our allow list: $(grep -v '^#' "$ALLOW" | tr '\n' ' ')"
else
    O=$STEP/bk/GPUBundles
    T=$STEP/NVMTLDriver.bundle.merged
    ditto "$B" "$T"
    # Resources is merged (3.1 may ship files we do not have); the rest is replaced
    for p in $OURS_BUNDLE; do [[ $p == Contents/Resources ]] || rm -rf "${T:?}/$p"; ditto "$O/NVMTLDriver.bundle/$p" "$T/$p"; done
    codesign -f -s - "$T" || die "sign $T"; codesign -v "$T" || die "verify $T"
    swap_in "$T" "$B"; chown -R root:wheel "$B"
    for p in $OURS_VK; do
        if [[ -L $O/nvmtl/$p ]]; then rm -f "${VK:?}/$p"; ln -s "$(readlink "$O/nvmtl/$p")" "$VK/$p"
        elif [[ -d $O/nvmtl/$p ]]; then rm -rf "${VK:?}/$p"; ditto "$O/nvmtl/$p" "$VK/$p"
        elif [[ -f $O/nvmtl/$p ]]; then rm -f "${VK:?}/$p"; ditto "$O/nvmtl/$p" "$VK/$p"
        fi
    done
    # conf: 3.1's file without the keys we set (and without an old "my settings" block), then our block
    MS='# --- my settings, kept on update ---'; ME='# --- end my settings ---'
    grep -E '^(NVMTL|NVK|NVRM)_[A-Z0-9_]+=' "$O/nvmtl/nvrm610.conf" | awk -F= '{v[$1]=$0; if(!($1 in s)){s[$1]=1;o[++n]=$1}} END{for(i=1;i<=n;i++)print v[o[i]]}' > "$STEP/our.conf"
    { awk -F= -v ms="$MS" -v me="$ME" 'NR==FNR{drop[$1]=1; next} $0==ms{skip=1; next} $0==me{skip=0; next} !skip && !($1 in drop)' \
          "$STEP/our.conf" "$VK/nvrm610.conf"
      echo "$MS"; cat "$STEP/our.conf"; echo "$ME"; } > "$STEP/nvrm610.conf"
    install -o 0 -g 0 -m 644 "$STEP/nvrm610.conf" "$VK/nvrm610.conf"
    note "nvrm610.conf now:"; sed 's/^/          /' "$VK/nvrm610.conf"
    install -o 0 -g 0 -m 644 "$O/nvmtl-allow.txt" "$ALLOW"
    sudo -u _windowserver /bin/test -r "$ALLOW" || die "WindowServer cannot read the allow list"
    # upstream keeps a cache only if nobody else could write it; if ours was dropped, bring it back
    for c in aircache spvcache; do
        if [[ -d $O/nvmtl/$c && -z $(ls -A "$VK/$c" 2>/dev/null) ]]; then rm -rf "${VK:?}/$c"; ditto "$O/nvmtl/$c" "$VK/$c"; fi
    done
    if [[ $(nvram boot-args 2>/dev/null | cut -f2-) != $(cat "$STEP/bk/boot-args") ]]; then
        nvram boot-args="$(cat "$STEP/bk/boot-args")"; note "upstream changed the NVRAM boot-args; restored"
    fi
    for n in NVMTLDriver libnvmtl_translate.dylib; do
        is_uuid "$B/Contents/MacOS/$n" "$(uuid_of "$O/NVMTLDriver.bundle/Contents/MacOS/$n")" || die "$n is not the saved one after the merge"
    done
    for p in libvulkan_radeon.dylib libdrm_amdgpu.1.dylib libdrm.2.dylib air-opt; do cmp -s "$O/nvmtl/$p" "$VK/$p" || die "$p is not ours"; done
    is_uuid "$E/NMXGPU.kext/Contents/MacOS/NMXGPU" "$NMXGPU_UUID" || die "NMXGPU changed"
    is_uuid "$E/NMXAccel.kext/Contents/MacOS/NMXAccel" "$NMXACCEL_UUID" || die "NMXAccel changed"
    [[ ! -e $E/NMXAudio.kext ]] || die "NMXAudio is still installed"
fi

echo "== 5. own relink and UUID check"
if [[ $DRY == 1 ]]; then
    note "would: kmutil create -n aux ... --repository $E ; require every kext of linked.before at its on-disk UUID"
    note "       (NMXGPU still $NMXGPU_UUID)${NVRM_SRC:+, and the 890M wait string}; recheck after 45 s"
    echo
    if ((FAILS)); then echo "DRY RUN: $FAILS check(s) would stop a real run"; exit 1; fi
    echo "DRY RUN: all checks pass"; exit 0
fi
if [[ -n $NVRM_SRC ]]; then relink "$STEP/linked.before" with-wait; else relink "$STEP/linked.before"; fi
ARMED=0
for k in $NVK; do note "$k $(kext_uuid "$E/$k.kext")"; done | tee "$STEP/uuids.after"
cp -p "$KC" "$STEP/AuxiliaryKernelExtensions.kc.after"
echo
echo "NVIDIA $(cat "$NM/driver-version" 2>/dev/null) installed under the 890M stack. Before the reboot, as your user:"
echo "  scripts/macos-install-strixsbxmap.sh --refresh"
echo "Then reboot with the GPU mode on Standard (in Eco the 3.1 driver never starts, yet the boot guard calls the start good)."
echo "Undo: sudo $HERE/macos-install-nvidia-3.1.sh --undo $STEP"
