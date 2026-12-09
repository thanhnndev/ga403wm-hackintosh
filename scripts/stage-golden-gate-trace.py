#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause-Clear
"""Copy a working Golden Gate EFI and add the Darwin 27 reset trace."""

import argparse
from pathlib import Path
import plistlib
import shutil
import tempfile
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='EFI directory containing Boot and OC')
    parser.add_argument('output', type=Path, help='new directory for the trace EFI')
    args = parser.parse_args()
    source = args.source.resolve()
    output = args.output.resolve()
    if output.exists() or output.is_relative_to(source):
        parser.error('output must be a new directory outside the source EFI')

    bundle = Path(__file__).resolve().parents[1] / 'build/GoldenGateTrace.kext'
    executable = 'Contents/MacOS/GoldenGateTrace'
    config = plistlib.loads((source / 'OC/config.plist').read_bytes())
    additions = config['Kernel']['Add']
    if not any(k['BundlePath'] == 'NVRM.kext' and k['Enabled'] and k['MinKernel'] == '27.0.0'
               for k in additions):
        parser.error('source must be the staged Golden Gate Hybrid EFI')
    if any(k['BundlePath'] == bundle.name for k in additions) or (source / 'OC/Kexts' / bundle.name).exists():
        parser.error('source EFI already contains the trace kext')
    if not (bundle / executable).is_file():
        parser.error('build the trace kext with bash scripts/build.sh GoldenGateTrace')

    guid = '7C436110-AB2A-4BBB-A880-FE41995C9F82'
    nvram = config['NVRAM']
    apple = nvram['Add'][guid]
    if any(arg.startswith('ggtrace=') for arg in apple['boot-args'].split()):
        parser.error('source already has a ggtrace tag')
    tag = int(time.time())
    apple['boot-args'] += f' ggtrace={tag}'
    if 'boot-args' not in nvram['Delete'].setdefault(guid, []):
        nvram['Delete'][guid].append('boot-args')
    additions.append(dict(Arch='x86_64', BundlePath=bundle.name, Comment='Golden Gate reboot checkpoints',
                          Enabled=True, ExecutablePath=executable, MinKernel='27.0.0',
                          MaxKernel='27.99.99', PlistPath='Contents/Info.plist'))

    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as stage:
        efi = Path(stage) / 'EFI'
        efi.mkdir(mode=0o700)
        for name in ('Boot', 'OC'):
            shutil.copytree(source / name, efi / name)
        shutil.copytree(bundle, efi / 'OC/Kexts' / bundle.name)
        (efi / 'OC/config.plist').write_bytes(plistlib.dumps(config, sort_keys=False))
        efi.rename(output)
    print(f'Prepared {output}, ggtrace={tag}')


if __name__ == '__main__':
    main()
