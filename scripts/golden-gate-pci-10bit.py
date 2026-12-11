#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause-Clear
"""Give Darwin 27 its own copy of the IOPCIFamily "Disable 10 bit tags" patch (CaseySJ, probeBusGated).

The Tahoe row (MinKernel 25.0.0, MaxKernel 25.99.99) stays byte for byte. On 27.2 (26B123) the masked Find occurs once
in IOPCIBridge::probeBusGated, in the same `bt ebx,0x11; jae` sequence as on 25.6. The patch turns `jae` into `jb`, so
the kernel does not enable 10-bit tags.
"""

import argparse
from pathlib import Path
import plistlib
import sys

COMMENT = 'CaseySJ | probeBusGated | Disable 10 bit tags | 26.0+'
NEW_COMMENT = 'CaseySJ | probeBusGated | Disable 10 bit tags | GA403WM Darwin 27 copy'


def ver(value, default):
    if not value:
        return default
    return tuple((list(map(int, value.split('.'))) + [0, 0, 0])[:3])


def applied(config, darwin):
    return [(p['Identifier'], p['Comment']) for p in config['Kernel']['Patch']
            if p.get('Enabled') and ver(p.get('MinKernel'), (0, 0, 0)) <= darwin
            <= ver(p.get('MaxKernel'), (99, 99, 99))]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('config', type=Path)
    ap.add_argument('output', type=Path)
    args = ap.parse_args()
    with args.config.open('rb') as f:
        config = plistlib.load(f)
    before = {d: applied(config, d) for d in ((25, 6, 0), (27, 2, 0))}
    patches = config['Kernel']['Patch']
    rows = [i for i, p in enumerate(patches) if p['Comment'] == COMMENT]
    if len(rows) != 1 or patches[rows[0]]['MaxKernel'] != '25.99.99':
        sys.exit(f'expected one "{COMMENT}" row capped at 25.99.99')
    if any(p['Comment'] == NEW_COMMENT for p in patches):
        sys.exit('the Darwin 27 copy is already there')
    patches.insert(rows[0] + 1, dict(patches[rows[0]], Comment=NEW_COMMENT, MinKernel='27.0.0', MaxKernel='27.99.99'))
    after = {d: applied(config, d) for d in before}
    if before[(25, 6, 0)] != after[(25, 6, 0)]:
        sys.exit('refusing: the Darwin 25 patch set would change')
    print('Darwin 27.2 patches:', len(before[(27, 2, 0)]), '->', len(after[(27, 2, 0)]))
    with args.output.open('xb') as f:
        plistlib.dump(config, f)
    print('wrote', args.output)


if __name__ == '__main__':
    main()
