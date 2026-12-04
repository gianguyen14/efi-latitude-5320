# Graph Report - efi-latitude-5320  (2026-12-04)

## Corpus Check
- 97 files · ~42,598 words
- Verdict: corpus is large enough that graph structure adds value.
- Unclassified: 175 file(s) not represented in the graph (top: (none) 44, .plist 37, .icns 30)
- WARNING: 175 of 275 files seen (64%) have no supported extractor and are missing from this graph entirely. It may look complete while representing only part of the codebase.

## Summary
- 468 nodes · 655 edges · 52 communities (17 shown, 35 thin omitted)
- Extraction: 92% EXTRACTED · 7% INFERRED · 1% AMBIGUOUS · INFERRED: 46 edges (avg confidence: 0.86)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `336f4668`
- Run `git rev-parse HEAD` and compare to check if the graph is stale.
- Run `graphify update .` after code changes (no API cost).

## Community Hubs (Navigation)
- subprocess
- WhateverXe GPU and Boot-args
- vtbgra.c
- ForbiddenItlwm 0.5.4-beta.2
- Swift Tools and WhateverXe Probes
- CPU Power Limit (PL1/ECDPTF)
- install_wa3.sh
- BIOS and Platform Settings
- hang_repro.swift
- Graphics 0.4.4 and Metal Leak
- smcsensors.c
- plistlib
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
- vtransfer_check.swift
- heavy_run.sh

## God Nodes (most connected - your core abstractions)
1. `main()` - 10 edges
2. `WhateverXe.kext` - 9 edges
3. `main()` - 8 edges
4. `my_create()` - 8 edges
5. `EFI folder structure` - 8 edges
6. `read()` - 7 edges
7. `Metal` - 7 edges
8. `Boot-args table` - 7 edges
9. `S0ixStandby.kext (labrouss 0.5.4)` - 7 edges
10. `save()` - 6 edges

## Surprising Connections (you probably didn't know these)
- `freezewatch.sh` --references--> `sample()`  [INFERRED]
  docs/analysis/freezewatch.sh.md → PostInstall/Tools/gpufreq_watch.py
- `xmm_regs.py` --references--> `read()`  [INFERRED]
  docs/analysis/xmm_regs.py.md → PostInstall/Tools/xmm/xmm_regs.py
- `ForbiddenItlwm 0.5.4-beta.2` --semantically_similar_to--> `AirDrop via ForbiddenItlwm AWDL`  [INFERRED] [semantically similar]
  docs/AIRDROP.md → HANDOFF_CONTEXT.md
- `sleep_power_test.py` --references--> `battery()`  [INFERRED]
  docs/analysis/sleep_power_test.py.md → PostInstall/Tools/s0ix/sleep_power_test.py
- `sleep_power_test.py` --references--> `s0ix()`  [INFERRED]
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

## Communities (52 total, 35 thin omitted)

### Community 0 - "subprocess"
Cohesion: 0.09
Nodes (27): freezewatch.sh, WEXXmmProbe property, WEXXmmPsi property, xmm_regs.py, WEXXmmReset property, line(), sample(), captures() (+19 more)

### Community 1 - "WhateverXe GPU and Boot-args"
Cohesion: 0.08
Nodes (30): amfi_get_out_of_my_way=0x1, AppleIntelTGLCompat, Boot-args table, Iris Xe Tiger Lake graphics patch, Graphics boot-args, WhateverXe v0.6.1 tailored, wrapTGLRecovery, amfi_get_out_of_my_way=0x1 (+22 more)

### Community 2 - "vtbgra.c"
Cohesion: 0.12
Nodes (7): ControlCenter, airplayfix.sh script, install_airplayfix.sh script, uninstall_airplayfix.sh script, my_create(), my_cwo(), patched()

### Community 3 - "ForbiddenItlwm 0.5.4-beta.2"
Cohesion: 0.14
Nodes (14): AirportItlwm.kext (fallback), awdl0 interface / AWDL, Intel AX201 Wi-Fi, BTLEAdvFixup 0.9.1, ForbiddenItlwm 0.5.4-beta.2, IntelBTPatcher.kext, -itlawdl* boot flags, com.apple.wifip2pd launchd service (+6 more)

### Community 4 - "Swift Tools and WhateverXe Probes"
Cohesion: 0.06
Nodes (21): CoreGraphics, CoreMedia, CoreVideo, WEXRaplProbe property, WhateverXe kext, Foundation, PostInstall/Tools, Metal (+13 more)

### Community 5 - "CPU Power Limit (PL1/ECDPTF)"
Cohesion: 0.08
Nodes (20): config.plist (ACPI/Add), cpuclock.c, efi_selftest.py, config.plist, S0ixStandby, Dell EC DPTF client (ECDV.DPST), SSDT-ECDPTF.dsl, SSDT-PL1.dsl (+12 more)

### Community 7 - "BIOS and Platform Settings"
Cohesion: 0.05
Nodes (41): BIOS defaults restore procedure, Block Sleep Disabled, Fastboot = Thorough, SATA/NVMe Operation = AHCI/NVMe, Secure Boot Disabled, SpeedStep / Speed Shift Enabled, VT-d Enabled, SK hynix BC711 NVMe (+33 more)

### Community 8 - "hang_repro.swift"
Cohesion: 0.09
Nodes (18): AppKit, AVFoundation, decodeOnce(), log(), reportNames(), spawn(), stop(), temperature() (+10 more)

### Community 9 - "Graphics 0.4.4 and Metal Leak"
Cohesion: 0.13
Nodes (16): Darwin, boot-args -wexxferfix -wexvafix -wexleakfix, WhateverXe Graphics 0.4.4, WhateverXe issue 47 (Metal command buffer leak), WindowServer memory leak (Metal POSH buffer), alert(), append(), sample() (+8 more)

### Community 10 - "smcsensors.c"
Cohesion: 0.10
Nodes (11): powermetrics, AppleSMC, now(), run(), cpulimit_probe.sh script, main(), now(), call() (+3 more)

### Community 11 - "plistlib"
Cohesion: 0.09
Nodes (16): S0ixStandby PMC page, S0ixStandby kext, OpenCore config.plist, sleep_power_test.py, IOPMDeepIdleSupported (Deep Idle), SSDT-DEEPIDLE.dsl, ACPI Patch PEPD._STA to XSTA, SSDT-PEPD-STA.dsl (+8 more)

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

### Community 50 - "vtransfer_check.swift"
Cohesion: 0.15
Nodes (8): AppleIntelTGLGraphicsVADriver crash with 420v scaling, -wexgvanoassert, VA driver crash +0x1336f3 (GVA pixel transfer), MachO, buffer(), fill(), mean(), vaLoaded()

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
- **78 isolated node(s):** `CoreGraphics`, `MachO`, `AVFoundation`, `Darwin`, `PATH` (+73 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 204 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)
- **35 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `PostInstall/Tools` connect `Swift Tools and WhateverXe Probes` to `Graphics 0.4.4 and Metal Leak`, `vtransfer_check.swift`?**
  _High betweenness centrality (0.350) - this node is a cross-community bridge._
- **What connects `CoreGraphics`, `MachO`, `AVFoundation` to the rest of the system?**
  _78 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `subprocess` be split into smaller, more focused modules?**
  _Cohesion score 0.09200603318250378 - nodes in this community are weakly interconnected._
- **Why does `WEXRaplProbe property` connect `Swift Tools and WhateverXe Probes` to `subprocess`?**
  _High betweenness centrality (0.298) - this node is a cross-community bridge._
- **Should `WhateverXe GPU and Boot-args` be split into smaller, more focused modules?**
  _Cohesion score 0.07586206896551724 - nodes in this community are weakly interconnected._

### Low-confidence Hints
_AMBIGUOUS edges — the extractor was unsure. Verify before acting on these._

- **What is the exact relationship between `psi_extract.py` and `xmm_psi.py`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._
- **What is the exact relationship between `PerfLimitProbe (rolled back)` and `CPU PL1 power throttle`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._