# GA403WM port to macOS 27.2 Golden Gate

Use [Liberator v3.0.0-beta.9](https://github.com/nullmoth/liberator/releases/tag/v3.0.0-beta.9) (`52e9432`) for `26B123`. It builds the Intel kernel collections and stages the arm64 userspace interpreter. Keep the patched GA403WM OpenCore for Zen 5 timer calibration, and start from a copy of your working Tahoe EFI so you retain its ACPI tables, USB map and 12-core topology. The public EFI is a Recovery-era snapshot that hides the 890M.

## EFI preparation

Use Liberator's separate `stage` step on a scratch EFI first. Run this on its `OC-27-staged/config.plist` before `activate`. Applying the GA403WM changes after staging lets Liberator evaluate its normal driver dependencies first. Replace only the staged `config.plist` with the output after inspection. The output contains the same private machine identifiers as its input.

```sh
python3 scripts/prepare-golden-gate-efi.py scratch/EFI/OC-27-staged/config.plist scratch/config-27-ga403wm.plist
```

- Adds a Darwin 27-only copy of the PENRYN patch with `Base = _cpuid_set_info`. The local Tahoe row has a trailing space, so its match fingerprint misses the audited list. The script requires the corrected fingerprint to agree with Beta 9 and keeps the existing Tahoe row.
- Liberator supplies the other AMD rows that match the kit and adds its two scoped scheduler time patches. The live and published GA403WM EFIs lack the separate AM5 `IOPCIIsHotplugPort` row in the kit's audit. Leave it out until there is a PCI enumeration failure that calls for it. The local `probeBusGated`, Tahoe 26.4+ scheduler and `fq_codel` patches keep their existing version limits.
- The script caps the listed Tahoe-only extension entries, including `StrixDgpuGate`, `StrixSbxMap`, `RyzenHV`, MT7925 Wi-Fi/BT and custom audio, below Darwin 27. Each remains available on its original Tahoe range. Keep the existing USB port map and keyboard path. Kexts installed in `/Library/Extensions` and the 890M userland need their own macOS 27 builds or ABI checks before installation into the new system.

## Hybrid bring-up

Use firmware Hybrid/Standard with the RTX available and leave RTX-connected monitors unplugged for the first start. The 890M owns the internal OLED and WindowServer. The RTX 5060 stays available for headless acceleration. Keep `nvfb=1` so the NVIDIA driver can enumerate its unused connectors and clear its boot guard. The port removes the 890M's `disable-gpu` property, replaces stale GPU boot arguments and sets `nmxamd=3`, `nvaccel=1` and `nmxfb_pipe=1`. The AMD and NVIDIA display pipes can be debugged independently before adding RTX-side HDMI to this profile. [GA403WM MUX notes](HANDOFF.md) · [NVIDIA headless boot notes](https://github.com/nullmoth/nvidia-macos-driver/issues/288)

Beta 9's `--hybrid-igpu` only changes the EFI part filter. The released `finish` still installs a single graphics package. Stage a copy of the GA403WM EFI on the NVIDIA route with Beta 9 so `NVRM.kext` is present. Use the EFI preparation above, then run Beta 9 `collections`, `installer` and `finish` against the new 27.2 volume group. Before `activate`, add the 890M package from the same release kit. Pass the actual mounted System and Data roots and the prepared plist. The command below first runs the installer dry run. Adding `--apply` runs the real install after that dry run passes.

```sh
bash scripts/install-golden-gate-hybrid.sh /path/to/v3-kit \
  '/Volumes/Golden Gate' '/Volumes/Golden Gate - Data' scratch/EFI/OC-27-staged/config.plist
```

The wrapper patches a temporary copy of the Beta 9 AMD installer. The released script still checks for the old Apple-named loader and job, while the NVIDIA package installs `com.nullmoth.auxkcload`. The patch uses the installed loader with its existing entitlements and keeps the shared NVIDIA-installed Metal plugin. The AMD installer links `NMXGPU` and `NMXAccel` into the existing NVIDIA AuxKC and checks that every selected bundle made it into the new collection. It sets Liberator's `test` route, so `ws-gate.sh` waits for the AMD framebuffer and arms its Metal pipe, while `nvload.sh` skips the NVIDIA display wait and restart path. For OLED framebuffer isolation, pass `--framebuffer-only` to both scripts on a fresh target or after reverting the iGPU package. Collect `nullmoth-ws-gate.log`, `ioreg` for `NMXGPUAMDFB` and `NMXAccel`, and `kmutil showloaded` for both stacks on the first start. [Local installer patch](../patches/golden-gate/keep-nvidia-aux-loader.diff) · [WindowServer gate](https://github.com/nullmoth/liberator/blob/v3.0.0-beta.9/kit/system/bringup/ws-gate.sh)

The installer can reuse a local linux-firmware tree at `build/golden-gate-beta9/firmware-cache` or the directory in `GA403WM_FIRMWARE_CACHE`. It verifies every copied file against the pinned Beta 9 firmware manifest and downloads missing or mismatched files by checksum.

## First boot and recovery from Windows or Linux

Add `--trace-boot` when preparing the trial EFI. It enables OpenCore file logging and Apple boot/panic logging and leaves the picker visible. Before activation, keep a verified private copy of the working `EFI/OC` and `EFI/BOOT`. Keep the same firmware Hybrid mode throughout the first boot. Record which boot entry and display were selected, the last line on screen, and whether it went black, rebooted or stayed at the same line.

If macOS 27 cannot boot, use the firmware picker to enter Windows or Linux. On Windows, mount the ESP with `mountvol S: /S` from an administrator terminal and confirm it contains the GA403WM `EFI\OC` before using it. On Linux, identify the ESP with `lsblk -o NAME,FSTYPE,PARTLABEL,SIZE,MOUNTPOINTS`, then mount it read-only for collection. Copy the newest `opencore-*.txt`, any `panic-*.txt` and `EFI/golden-gate.json` into a private trace folder. The OpenCore log ends around the kernel handoff, so a photo of the last verbose frame can be the only evidence of a later failure. Strip machine identifiers and Wi-Fi data before sharing logs or a plist.

If the picker starts Tahoe, use Liberator's `rollback` to restore its EFI. If the active EFI itself prevents Tahoe from booting, use the known-good copy from Windows or Linux. Preserve the failed `EFI/OC` and `EFI/golden-gate.json` as evidence before restoring `EFI/OC` from `EFI/OC-26` or the private backup. Keep the original `EFI/BOOT` and Windows boot files. Use [the dual-boot notes](DUAL-BOOT.md) if the firmware no longer lists Linux.

## Driver port order

| Component | Work for 27.2 |
|---|---|
| Radeon 890M | Start with the Beta 9 `NMXGPU`/`NMXAccel` pair built for 27.2. Use the framebuffer-only profile if the AMD Metal pipe prevents WindowServer from starting. Bring GA403WM-specific eDP, backlight, power and NVMTL/RADV fixes across one at a time using the 27.2 `IOGraphicsFamily` and `IOAcceleratorFamily2` imports and layout. |
| ROG control | `decide()` in `StrixDgpuGate.cpp` in the Eco worktree gates on Darwin 25. Verify device termination, rescan and wake callback behavior before enabling it on 27. Keep the RTX available for the first Hybrid start. |
| USB and MT7925 | Start with the existing ACPI and port map. Exercise input on the existing xHCI fixes and bring up MT7925's PCI, firmware and DMA before testing native Wi-Fi. Regenerate and validate the IO80211 ABI for 27.2 before loading `itlmt7925Native`. Bring Bluetooth up separately. |
| RyzenHV and Xcode | RyzenHV is separate from the Liberator userspace translator. Once the system can run arm64 processes, use `xcodebuild -version` and a small device-target build to isolate toolchain issues. Add Simulator and signed archive as separate cases. |

## What Northwood can contribute

[Northwood `64dbaf0`](https://github.com/thanhnndev/Northwood/tree/64dbaf0360e0e39e146589247895be5ef4824952) translates the arm64 guest boot and kernel and models Mac mini M2 hardware. Its bootloader and host drivers live outside XNU. Liberator instead uses an x86_64 kernel and translates arm64 userspace. The two routes have different driver and device interfaces.

- **MT7925 is the best source to compare.** Northwood registers `14c3:7925` and implements firmware download, WFDMA and station operation. Its USB Bluetooth code also has MT7925 firmware and HCI handling. Compare reset, ring setup, firmware identity and resume ordering with `mt7925-macos`. Keep the GA403WM IOKit and IO80211 bindings in their current repo. [Wi-Fi source](https://github.com/thanhnndev/Northwood/tree/64dbaf0360e0e39e146589247895be5ef4824952/crates/stela-driver-net/src/wifi/mediatek) · [Bluetooth source](https://github.com/thanhnndev/Northwood/tree/64dbaf0360e0e39e146589247895be5ef4824952/crates/stela-drivers/src/usb/bluetooth/mediatek)
- **RTX 5060 is a candidate for a separate Northwood boot.** The hardware catalog implements the Blackwell GB206 path. AMD display inventory only checks the adapter and supplies no 890M acceleration for the OLED. The hardware notes also track a related Stela-Mods RTX 5060 black-screen report. [Driver catalog](https://github.com/thanhnndev/Northwood/blob/64dbaf0360e0e39e146589247895be5ef4824952/DRIVERS.md) · [Hardware triage](https://github.com/thanhnndev/Northwood/blob/64dbaf0360e0e39e146589247895be5ef4824952/hardware/stela-fork-triage.md)
- **`import-oc` inventories the EFI and exports a few hints.** Its I2C touchpad workaround matches `SYNA2BA6` from a Lenovo test system. The GA403WM touchpad still needs its own match and initialization; the import does not load OpenCore kexts. [Northwood importer](https://github.com/thanhnndev/Northwood/blob/64dbaf0360e0e39e146589247895be5ef4824952/crates/northwood/src/import.rs)
- **Xcode 27 is an experiment on either path.** Northwood's arm64 guest is a relevant comparison for Xcode if the Liberator userspace interpreter fails. The inspected tree has no GA403WM build, archive or Simulator result. [Northwood README](https://github.com/thanhnndev/Northwood/blob/64dbaf0360e0e39e146589247895be5ef4824952/README.md)
