# Graph Report - efi-latitude-5320  (2026-12-05)

## Corpus Check
- 119 files · ~49,012 words
- Verdict: corpus is large enough that graph structure adds value.
- Unclassified: 175 file(s) not represented in the graph (top: (none) 44, .plist 37, .icns 30)
- WARNING: 175 of 297 files seen (59%) have no supported extractor and are missing from this graph entirely. It may look complete while representing only part of the codebase.

## Summary
- 593 nodes · 819 edges · 73 communities (31 shown, 42 thin omitted)
- Extraction: 94% EXTRACTED · 6% INFERRED · 0% AMBIGUOUS · INFERRED: 47 edges (avg confidence: 0.86)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `91feb1f2`
- Run `git rev-parse HEAD` and compare to check if the graph is stale.
- Run `graphify update .` after code changes (no API cost).

## Community Hubs (Navigation)
- subprocess
- WhateverXe GPU and Boot-args
- vtbgra.c
- query.metal
- Swift Tools and WhateverXe Probes
- CPU Power Limit (PL1/ECDPTF)
- install_wa3.sh
- Recommended BIOS settings
- hang_repro.swift
- mtlleak_check.swift
- smcsensors.c
- metal_raytracing
- btpin.c
- Audio (AppleALC)
- PL1 Throttle History
- Input Devices (I2C/PS2)
- AirDrop Troubleshooting
- WWAN Windows Flash
- btpin Installer
- AirDrop Doc
- docs/analysis INDEX
- BIOS Configuration Doc
- Intel SGX Disabled
- Thunderbolt settings
- VT-x Enabled
- Hardware and Patches Doc
- Sleep and Power Management Doc
- pmset diagnostic commands
- AppleALC Walkthrough Doc
- CPUFriend EPP 0x20
- Handoff Context
- efi_selftest
- Genshin on macOS Intel (no path)
- README
- Q: đọc hiệu efi
- airplayfix.sh.md
- clkwin.c.md
- gpubench.swift.md
- install_btpin.sh.md
- nvmesmart.c.md
- psi_extract.py.md
- set_deviceprop.py.md
- uninstall_airplayfix.sh.md
- vtdecode_check.swift.md
- vtencode_check.swift.md
- vtencode_verify.swift.md
- wexcapture.sh.md
- hwdecode.sh
- revert_experiments.sh
- rescue_make.sh
- ForbiddenItlwm 0.5.4-beta.2
- heavy_run.sh
- llvm.py
- many.metal
- run.sh
- vtransfer_check.swift
- trace.sh script
- cases.sh
- all.metal
- box.metal
- Hit
- Hit
- Hit
- k
- Ray
- Ray
- app.sh
- pmc_decode.py
- EFI folder structure
- S0ixStandby.kext (labrouss 0.5.4)
- Sleep deadlock on Tiger Lake
- BTLEAdvFixup.kext
- bench.sh

## God Nodes (most connected - your core abstractions)
1. `lower()` - 15 edges
2. `main()` - 10 edges
3. `Metal` - 10 edges
4. `WhateverXe.kext` - 9 edges
5. `main()` - 8 edges
6. `my_create()` - 8 edges
7. `EFI folder structure` - 8 edges
8. `read()` - 7 edges
9. `Boot-args table` - 7 edges
10. `S0ixStandby.kext (labrouss 0.5.4)` - 7 edges

## Surprising Connections (you probably didn't know these)
- `ForbiddenItlwm 0.5.4-beta.2` --semantically_similar_to--> `AirDrop via ForbiddenItlwm AWDL`  [INFERRED] [semantically similar]
  docs/AIRDROP.md → HANDOFF_CONTEXT.md
- `freezewatch.sh` --references--> `sample()`  [INFERRED]
  docs/analysis/freezewatch.sh.md → PostInstall/Tools/gpufreq_watch.py
- `xmm_regs.py` --references--> `read()`  [INFERRED]
  docs/analysis/xmm_regs.py.md → PostInstall/Tools/xmm/xmm_regs.py
- `Sleep deadlock on Tiger Lake` --semantically_similar_to--> `S3/S4 sleep failure (no S3 firmware)`  [INFERRED] [semantically similar]
  docs/SLEEP_AND_POWER_MANAGEMENT.md → HANDOFF_CONTEXT.md
- `sleep_power_test.py` --references--> `battery()`  [INFERRED]
  docs/analysis/sleep_power_test.py.md → PostInstall/Tools/s0ix/sleep_power_test.py

## Import Cycles
- None detected.

## Hyperedges (group relationships)
- **airplayfix install flow** — postinstall_tools_airplayfix_install_airplayfix, postinstall_tools_airplayfix_vtbgra, postinstall_tools_airplayfix_airplayfix [EXTRACTED 0.75]
- **freezewatch install flow** — postinstall_tools_install_freezewatch, postinstall_tools_smcsensors, postinstall_tools_freezewatch [EXTRACTED 0.75]
- **AirDrop AWDL stack** — docs_airdrop_forbiddenitlwm, docs_airdrop_btleadvfixup, docs_airdrop_wifip2pd, docs_airdrop_awdl0, docs_airdrop_itlawdl_flags [EXTRACTED 0.85]
- **Deep Idle sleep stack** — handoff_context_s0ixstandby, handoff_context_ssdt_pepd_sta, handoff_context_ssdt_deepidle, handoff_context_pepd, handoff_context_ssdt_s3 [EXTRACTED 0.85]
- **GPU reset storm fix set** — handoff_context_wexnoposh, handoff_context_wexleakfix, handoff_context_wexteardownfix, handoff_context_wexnoccs [EXTRACTED 0.85]
- **XMM 7360 modem probe/decode tools** — postinstall_tools_xmm_xmm_decode, postinstall_tools_xmm_xmm_psi, postinstall_tools_xmm_xmm_regs, postinstall_tools_xmm_xmm_reset [EXTRACTED 0.85]

## Communities (73 total, 42 thin omitted)

### Community 0 - "subprocess"
Cohesion: 0.06
Nodes (32): freezewatch.sh, OpenCore config.plist, sleep_power_test.py, WEXXmmProbe property, WEXXmmPsi property, xmm_regs.py, WEXXmmReset property, line() (+24 more)

### Community 1 - "WhateverXe GPU and Boot-args"
Cohesion: 0.07
Nodes (32): amfi_get_out_of_my_way=0x1, AppleIntelTGLCompat, Boot-args table, Iris Xe Tiger Lake graphics patch, Graphics boot-args, WhateverXe v0.6.1 tailored, wrapTGLRecovery, amfi_get_out_of_my_way=0x1 (+24 more)

### Community 2 - "vtbgra.c"
Cohesion: 0.12
Nodes (7): ControlCenter, airplayfix.sh script, install_airplayfix.sh script, uninstall_airplayfix.sh script, my_create(), my_cwo(), patched()

### Community 3 - "query.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 4 - "Swift Tools and WhateverXe Probes"
Cohesion: 0.05
Nodes (21): CoreGraphics, CoreMedia, CoreVideo, WEXRaplProbe property, WhateverXe kext, Foundation, PostInstall/Tools, Metal (+13 more)

### Community 5 - "CPU Power Limit (PL1/ECDPTF)"
Cohesion: 0.08
Nodes (20): config.plist (ACPI/Add), cpuclock.c, efi_selftest.py, config.plist, S0ixStandby, Dell EC DPTF client (ECDV.DPST), SSDT-ECDPTF.dsl, SSDT-PL1.dsl (+12 more)

### Community 7 - "Recommended BIOS settings"
Cohesion: 0.18
Nodes (11): BIOS defaults restore procedure, Fastboot = Thorough, SATA/NVMe Operation = AHCI/NVMe, Secure Boot Disabled, VT-d Enabled, SK hynix BC711 NVMe, PC711Probe.kext, macOS Tahoe 26.7.1 (+3 more)

### Community 8 - "hang_repro.swift"
Cohesion: 0.09
Nodes (18): AppKit, AVFoundation, decodeOnce(), log(), reportNames(), spawn(), stop(), temperature() (+10 more)

### Community 9 - "mtlleak_check.swift"
Cohesion: 0.14
Nodes (15): Darwin, boot-args -wexxferfix -wexvafix -wexleakfix, WhateverXe Graphics 0.4.4, WhateverXe issue 47 (Metal command buffer leak), alert(), append(), sample(), freezewatch.sh script (+7 more)

### Community 10 - "smcsensors.c"
Cohesion: 0.07
Nodes (11): powermetrics, AppleSMC, now(), run(), cpulimit_probe.sh script, main(), now(), call() (+3 more)

### Community 12 - "btpin.c"
Cohesion: 0.15
Nodes (8): BlueToolFixup/BTLEAdvFixup, bluetoothd, addChunk(), main(), matches(), parsePatterns(), scan(), x86Slice()

### Community 13 - "Audio (AppleALC)"
Cohesion: 0.33
Nodes (6): AppleALC alcid=33, Realtek ALC295 layouts test plan, alcid=33, AppleALC 1.9.8, Audio evaluation criteria, ocvalidate OpenCore 1.0.8 check

### Community 14 - "PL1 Throttle History"
Cohesion: 0.40
Nodes (6): PerfLimitProbe (rolled back), CPU PL1 power throttle, SSDT-ECDPTF.aml (EC DPTF mode), SSDT-PL1.aml, SSDT-ECDPTF.aml, SSDT-PL1.aml

### Community 15 - "Input Devices (I2C/PS2)"
Cohesion: 0.67
Nodes (3): -vi2c-force-polling, VoodooI2C + VoodooI2CHID, VoodooPS2Controller

### Community 34 - "Q: đọc hiệu efi"
Cohesion: 0.40
Nodes (4): Answer, Outcome, Q: đọc hiệu efi, Source Nodes

### Community 50 - "ForbiddenItlwm 0.5.4-beta.2"
Cohesion: 0.29
Nodes (7): AirportItlwm.kext (fallback), awdl0 interface / AWDL, Intel AX201 Wi-Fi, ForbiddenItlwm 0.5.4-beta.2, -itlawdl* boot flags, com.apple.wifip2pd launchd service, wifip2pd 30 s sleep timeout

### Community 52 - "llvm.py"
Cohesion: 0.16
Nodes (15): adapter(), constant(), convert(), fields(), libir(), link(), lower(), parse_ir() (+7 more)

### Community 53 - "many.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 55 - "vtransfer_check.swift"
Cohesion: 0.15
Nodes (8): AppleIntelTGLGraphicsVADriver crash with 420v scaling, -wexgvanoassert, VA driver crash +0x1336f3 (GVA pixel transfer), MachO, buffer(), fill(), mean(), vaLoaded()

### Community 58 - "all.metal"
Cohesion: 0.39
Nodes (5): box(), inst(), many(), plain(), query()

### Community 59 - "box.metal"
Cohesion: 0.25
Nodes (4): k(), Ray, d, o

### Community 60 - "Hit"
Cohesion: 0.40
Nodes (5): Hit, inst, pad, prim, t

### Community 61 - "Hit"
Cohesion: 0.40
Nodes (5): Hit, inst, pad, prim, t

### Community 62 - "Hit"
Cohesion: 0.40
Nodes (5): Hit, inst, pad, prim, t

### Community 64 - "Ray"
Cohesion: 0.50
Nodes (3): Ray, d, o

### Community 65 - "Ray"
Cohesion: 0.50
Nodes (3): Ray, d, o

### Community 67 - "pmc_decode.py"
Cohesion: 0.22
Nodes (11): S0ixStandby PMC page, S0ixStandby kext, IOPMDeepIdleSupported (Deep Idle), SSDT-DEEPIDLE.dsl, ACPI Patch PEPD._STA to XSTA, SSDT-PEPD-STA.dsl, dw(), ltr_text() (+3 more)

### Community 68 - "EFI folder structure"
Cohesion: 0.18
Nodes (11): SpeedStep / Speed Shift Enabled, Bluetooth stack, CPUFriend + HWP, Wi-Fi AirportItlwm, AirportItlwm.kext, AppleALC.kext alcid=33, BlueToolFixup/IntelBTPatcher/IntelBluetoothFirmware, CPUFriend + CPUFriendDataProvider (+3 more)

### Community 69 - "S0ixStandby.kext (labrouss 0.5.4)"
Cohesion: 0.22
Nodes (9): Block Sleep Disabled, PEPD device (INT33A1, Modern Standby _DSM), -s0ixacnortc, -s0ixecwake (dropped), S0ixStandby.kext (labrouss 0.5.4), S3/S4 sleep failure (no S3 firmware), SSDT-DEEPIDLE.aml, SSDT-PEPD-STA.aml (+1 more)

### Community 70 - "Sleep deadlock on Tiger Lake"
Cohesion: 0.25
Nodes (9): USB port map, Display Sleep workaround (pmset), AppleIntelFramebuffer slow ack, pmset parameters, Sleep deadlock on Tiger Lake, USB wake assertions (2.4G receiver, 58200), Deep Idle sleep (S0ixStandby), pmset display-sleep workaround (+1 more)

### Community 71 - "BTLEAdvFixup.kext"
Cohesion: 0.29
Nodes (7): BTLEAdvFixup 0.9.1, IntelBTPatcher.kext, AirDrop via ForbiddenItlwm AWDL, BlueToolFixup.kext, BTLEAdvFixup.kext, btpin LaunchDaemon, btpin (README 2.5)

## Ambiguous Edges - Review These
- `psi_extract.py` → `xmm_psi.py`  [AMBIGUOUS]
  docs/analysis/psi_extract.py.md · relation: conceptually_related_to
- `PerfLimitProbe (rolled back)` → `CPU PL1 power throttle`  [AMBIGUOUS]
  HANDOFF_CONTEXT.md · relation: conceptually_related_to
- `Display Sleep workaround (pmset)` → `Deep Idle sleep (S0ixStandby)`  [AMBIGUOUS]
  docs/SLEEP_AND_POWER_MANAGEMENT.md · relation: conceptually_related_to
- `Deep Idle sleep (S0ixStandby)` → `pmset display-sleep workaround`  [AMBIGUOUS]
  README.md · relation: conceptually_related_to

## Knowledge Gaps
- **108 isolated node(s):** `inst`, `pad`, `prim`, `t`, `d` (+103 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 269 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)
- **42 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `PostInstall/Tools` connect `Swift Tools and WhateverXe Probes` to `mtlleak_check.swift`, `vtransfer_check.swift`?**
  _High betweenness centrality (0.269) - this node is a cross-community bridge._
- **What connects `inst`, `pad`, `prim` to the rest of the system?**
  _108 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `subprocess` be split into smaller, more focused modules?**
  _Cohesion score 0.06354642313546423 - nodes in this community are weakly interconnected._
- **Why does `WEXRaplProbe property` connect `Swift Tools and WhateverXe Probes` to `subprocess`?**
  _High betweenness centrality (0.232) - this node is a cross-community bridge._
- **Should `WhateverXe GPU and Boot-args` be split into smaller, more focused modules?**
  _Cohesion score 0.07056451612903226 - nodes in this community are weakly interconnected._

### Low-confidence Hints
_AMBIGUOUS edges — the extractor was unsure. Verify before acting on these._

- **What is the exact relationship between `psi_extract.py` and `xmm_psi.py`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._
- **What is the exact relationship between `PerfLimitProbe (rolled back)` and `CPU PL1 power throttle`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._