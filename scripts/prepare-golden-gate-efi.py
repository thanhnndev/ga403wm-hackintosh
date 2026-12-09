#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause-Clear
"""Prepare a GA403WM Hybrid config after Liberator Beta 9 stages the EFI."""

import argparse
import base64
import hashlib
import os
from pathlib import Path
import plistlib


MATCH_FIELDS = ('Identifier', 'Base', 'Find', 'Mask', 'Count', 'Limit', 'Skip')
PENRYN_MARK = '893c553adeef53590b4a035f86ae01b195efae3ca9e4752506b3ca15bdbcabd8'
APPLE_BOOT_GUID = '7C436110-AB2A-4BBB-A880-FE41995C9F82'
RADEON_890M = 'PciRoot(0x0)/Pci(0x8,0x1)/Pci(0x0,0x0)'
GRAPHICS_ARGS = {
    '-nvaccelnoheadless', '-nvoff', '-nvrmnogo', '-wegnoigpu', 'nmhybrid', 'nmxamd', 'nmxintel',
    'nmxfb_pipe', 'nvaccel', 'nvaccelfb', 'nvfb',
}
TAHOE_KEXTS = {
    'AmdCppc.kext', 'AsusWmi.kext', 'BtLeDlFix.kext', 'HoRNDIS.kext',
    'ItlDiag.kext', 'MtkBtFw.kext', 'RyzenHV.kext', 'SimpleHDA.kext',
    'StrixAccel.kext', 'StrixAmp.kext', 'StrixDgpuGate.kext', 'StrixGOP.kext', 'StrixHeadroom.kext',
    'StrixMetalGate.kext', 'StrixProbe.kext', 'StrixS0ix.kext', 'StrixSbxMap.kext',
    'StrixVFCT.kext', 'itlmt7925.kext', 'itlmt7925Native.kext',
}


def patch_mark(patch):
    values = [patch[key] for key in MATCH_FIELDS]
    fields = [base64.b64encode(value).decode('ascii') if isinstance(value, bytes)
              else str(value) for value in values]
    return hashlib.sha256(('|'.join(fields) + '|').encode()).hexdigest()


def version(value, default):
    if not value:
        return default
    parts = tuple(int(part) for part in value.split('.'))
    return (parts + (0, 0, 0))[:3]


def prepare(config, framebuffer_only=False):
    kernel = config['Kernel']
    if not any(entry['BundlePath'] == 'NVRM.kext' and entry['Enabled']
               and entry['MinKernel'] == '27.0.0' for entry in kernel['Add']):
        raise ValueError('stage the EFI with the Beta 9 NVIDIA package before preparing Hybrid')
    patches = kernel['Patch']
    candidates = [patch for patch in patches
                  if patch['Enabled'] and patch['Base'].rstrip() == '_cpuid_set_info'
                  and patch_mark(dict(patch, Base='_cpuid_set_info')) == PENRYN_MARK]
    baseline = [patch for patch in candidates if patch['MaxKernel'] == '25.99.99']
    if len(baseline) != 1:
        raise ValueError('expected one Tahoe PENRYN patch matching the Beta 9 audit')

    # Give Darwin 27 its own corrected row so Tahoe keeps its original patch bytes and range.
    penryn = dict(baseline[0], Base='_cpuid_set_info', MinKernel='27.0.0', MaxKernel='27.99.99')
    staged = [patch for patch in candidates if patch['MaxKernel'] != '25.99.99']
    if staged and staged != [penryn]:
        raise ValueError('a PENRYN patch already covers a different range or uses different replacement bytes')
    if not staged:
        patches.insert(patches.index(baseline[0]) + 1, penryn)

    capped = []
    for entry in kernel['Add']:
        name = entry['BundlePath'].split('/', 1)[0]
        if name not in TAHOE_KEXTS:
            continue
        minimum = version(entry['MinKernel'], (0, 0, 0))
        maximum = version(entry['MaxKernel'], (99, 99, 99))
        if minimum < (27, 0, 0) <= maximum:
            entry['MaxKernel'] = '26.99.99'
            capped.append(entry['BundlePath'])

    # NMXGPU owns the OLED. NVRMFB still enumerates the unplugged RTX connectors so its boot guard can clear.
    devices = config['DeviceProperties']['Add']
    if RADEON_890M in devices:
        devices[RADEON_890M].pop('disable-gpu', None)
        if not devices[RADEON_890M]:
            del devices[RADEON_890M]
    nvram = config['NVRAM']
    boot = nvram['Add'][APPLE_BOOT_GUID]
    args = [arg for arg in boot['boot-args'].split() if arg.partition('=')[0] not in GRAPHICS_ARGS]
    args.extend(('nmxamd=3', 'nvfb=1', 'nvaccel=1'))
    if not framebuffer_only:
        args.append('nmxfb_pipe=1')
    boot['boot-args'] = ' '.join(args)
    clear = nvram['Delete'].setdefault(APPLE_BOOT_GUID, [])
    if 'boot-args' not in clear:
        clear.append('boot-args')
    return capped


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('config', type=Path, help='GA403WM OC-27-staged/config.plist')
    parser.add_argument('output', type=Path, help='path for the new config.plist')
    parser.add_argument('--framebuffer-only', action='store_true', help='match the NMXGPU-only OLED bring-up')
    parser.add_argument('--trace-boot', action='store_true', help='keep the boot picker visible and log to the EFI')
    parser.add_argument('--standard-smbios', action='store_true',
                        help='publish SMBIOS using the standard EFI GUIDs')
    args = parser.parse_args()
    try:
        config = plistlib.loads(args.config.read_bytes())
        capped = prepare(config, framebuffer_only=args.framebuffer_only)
        if args.standard_smbios:
            config['PlatformInfo']['UpdateSMBIOSMode'] = 'Create'
            config['Kernel']['Quirks']['CustomSMBIOSGuid'] = False
        if args.trace_boot:
            misc = config['Misc']
            misc['Boot']['ShowPicker'] = True
            misc['Boot']['Timeout'] = max(5, misc['Boot']['Timeout'])
            misc['Debug']['AppleDebug'] = True
            misc['Debug']['ApplePanic'] = True
            misc['Debug']['Target'] |= 0x41
        data = plistlib.dumps(config, sort_keys=False)
        fd = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            with os.fdopen(fd, 'wb') as output:
                output.write(data)
        except OSError:
            args.output.unlink()
            raise
    except (KeyError, ValueError, OSError, plistlib.InvalidFileException) as error:
        parser.exit(1, f'{parser.prog}: {error}\n')
    print('Added or retained the audited Darwin 27 PENRYN patch.')
    print('Hybrid: Radeon 890M drives the OLED; RTX 5060 is headless.')
    for path in capped:
        print(f'{path}: limited to Darwin 26.99.99 and earlier')


if __name__ == '__main__':
    main()
