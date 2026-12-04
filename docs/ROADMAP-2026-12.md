# Roadmap 2026-12: a stable daily machine

Baseline (live since the 2026-12-04 15:32 boot):

| Component | Build | UUID |
|---|---|---|
| NullMoth NVIDIA | 3.1, our NVRM f3ab5c29 with the 890M wait | C91ADF1F |
| NMXGPU | out-58 | 03C5CA1F |
| NMXAccel | e836fbeb, fence table on | 724E18BD |
| Plugin | a5995a03 | 501D526A |
| Translator | 82626a1f | 75591F95 |

Goal: the owner's daily load (video + Claude + Docker) runs smooth, cool and crash-free. Every item below names the
symptom the owner feels, the fix, its size (S/M/L) and the number that proves it.

Sources: the side-session notes stability-top5-2026-12-04.md (frame path), nullmoth-roadmap-2026-12-04.md (upstream)
and G's power/heat list (raw data in ~/ga403-logs/idle-rtx31-20261204/).

## Rules for every package

- **One reboot per package.** Changes are batched. An independent review comes before every install. Each package has a
  verify script and an undo path.
- **Measure under the daily load,** not at idle. Shutdown stalls caused by apps are out of scope.
- **A package counts as done** after a week with no regression on these numbers:
  - crash reports per day (WindowServer, apps on the 890M);
  - dock.extra / RenderBox spins;
  - Chrome 1080p60 drops per 60 s (`tools/890m/yt-probe/run-max.sh`);
  - WindowServer CPU %;
  - package W and Tctl;
  - wired GB.

## Phase 0: next reboot (package 1205), the small and proven items

| # | Symptom | Fix | Size | Measure |
|---|---|---|---|---|
| 0.1 | dock.extra 100 % spin (~14 W), random app heap crashes | plugin bfa3a574: freed-buffer grace + useHeap lifetime. The test shows the GPU wrote into a freed, reused heap range | M (built) | heapgrace_test 3/3, spins per day = 0, grace "waiting KB" near 0 |
| 0.2 | first-use hitches, stuck translate workers | translator f8751977 + plugin QoS inherit, fail-fast on timed-out keys, stuck-worker counter (61006a40) | S (built) | `translate:` ms, timeouts and stuck counts in the log |
| 0.3 | apps sluggish under light load | EPP pinned per profile (Balanced on AC = 128); find who writes 255/191 (RogControl or AmdCppc) | S | `debug.amdcppc.report` epp, MHz while busy |
| 0.4 | page-in stalls, 10+ GB wired | RyzenHV guest reclaim on (S), later triggered by memory pressure (M) | S | `rhv-info stats`, `vm_stat` wired |
| 0.5 | WARP at 30-90 % CPU during downloads | owner's WARP setting: exclude 17.0.0.0/8 (Apple CDN), WireGuard if the policy allows | S (owner) | WARP CPU % during an update |

Check: repeat G's idle Tctl after 15+ min of uptime (61.5 °C vs 43 °C on 11-27 at the same power) before
blaming RTX 3.1.

## Phase 1: 1-2 weeks, close the memory-lifetime class and the upstream fixes

| # | Symptom | Fix | Size |
|---|---|---|---|
| 1.1 | rare corrupted tiles or flicker, NMX GPU faults after a window closes | route texture dealloc and the image/buffer/heap parks through the grace path (rest of 0.1) | M |
| 1.2 | a lost RTX takes WindowServer down | GPU-loss handling from upstream (MTLCommandBufferErrorDeviceRemoved path) | M |
| 1.3 | lock-screen/login VFX crash loop (upstream #624 #569) | translator part of b685b506 + 6a501a05 + e6e002f5 | S-M |
| 1.4 | first-use stalls after an update | upstream pretranslate / CA variants / cache integrity (e35f1324, d52e9cfc, c7fe7496, ...) | M |
| 1.5 | login window 21 s after boot (14 s possible), +8 s on warm restart | MtkBtFw: firmware at USB-device level + bluetoothd on USB transport, no registry hold | M |

## Phase 2: 2-4 weeks, heat and CPU under load

| # | Symptom | Fix | Size |
|---|---|---|---|
| 2.1 | fans and 62 W peaks while Docker runs | route A: Docker on Virtualization.framework with an in-kernel APIC. Run the vzprobe (RyzenHV 0.7.28) first; stop if VZ refuses AMD | L |
| 2.2 | WindowServer CPU and heat while scrolling or playing video | NMXGPU: keep imports per surface generation, sized from debug.nmx_import_cost (today ~9 ms/s) | M |
| 2.3 | Wi-Fi latency under load (gateway p90 95 ms) | itlmt7925 MSI + NAPI-style polling (design A) | M |
| 2.4 | upstream CPU trims | 566190bf, d4aee4d8, c3c6e787, 1a61521b, repeat-bind | S each |

## Phase 3: the big structural items

| # | Symptom | Fix | Size |
|---|---|---|---|
| 3.1 | video drops and stutter under the full daily load | completion and fence waits move into the kernel (NMXFence) instead of a default-QoS user-space wait | L, high risk (WindowServer path) |
| 3.2 | the RTX never gets upstream's RTX-only plugin work | separate plugin bundle for NVAccel (ours stays on the 890M), so upstream's RTX plugin can ship as is | L |

## Ongoing

- **Upstream tracking.** Check on each NullMoth release, otherwise every 2 weeks. Adopt releases only, a few days after
  their hotfixes.
  - Keep a separate mirror clone and tag each release locally.
  - Compare content, not history: their history was rewritten once, and the AMD source is closed. Match picks by
    subject or patch-id.
  - Record taken / later / skipped per release.
- **Release per phase.** Update strix-890m-macos (front door) and the hub README. Binaries stay BSD-only until the 3 GPL
  headers in NMXGPU are replaced, which is an owner decision.
- **Owner tests parked as tech debt:** USB checks 6-11, grey ramp, colour after HDMI, cursor after logout, sleep with
  touchpad interrupt mode.
