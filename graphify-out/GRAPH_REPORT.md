# Graph Report - efi-latitude-5320  (2026-12-05)

## Corpus Check
- 138 files · ~64,006 words
- Verdict: corpus is large enough that graph structure adds value.
- Unclassified: 176 file(s) not represented in the graph (top: (none) 44, .plist 37, .icns 30)
- WARNING: 176 of 317 files seen (56%) have no supported extractor and are missing from this graph entirely. It may look complete while representing only part of the codebase.

## Summary
- 764 nodes · 1060 edges · 83 communities (34 shown, 49 thin omitted)
- Extraction: 95% EXTRACTED · 5% INFERRED · 0% AMBIGUOUS · INFERRED: 50 edges (avg confidence: 0.86)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `8caf8189`
- Run `git rev-parse HEAD` and compare to check if the graph is stale.
- Run `graphify update .` after code changes (no API cost).

## Community Hubs (Navigation)
- subprocess
- WhateverXe GPU and Boot-args
- WexTable
- Hit
- vtransfer_check.swift
- CPU Power Limit (PL1/ECDPTF)
- install_wa3.sh
- EFI folder structure
- hang_repro.swift
- mtlleak_check.swift
- vtbgra.c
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
- tables.py
- trace.sh script
- cases.sh
- all.metal
- box.metal
- motion.metal
- esp.sh
- inst.metal
- Ray
- render.metal
- sample.sh
- app.sh
- primdata.metal
- curve.metal
- primgeo.metal
- system.sh
- bench.sh
- cpuclock.c
- build-shim.sh
- native.sh
- sandbox.sh
- searched
- smcsensors.c
- airplayfix.sh
- bundle.sh
- redirect.sh script

## God Nodes (most connected - your core abstractions)
1. `lower()` - 17 edges
2. `WexTable` - 13 edges
3. `main()` - 10 edges
4. `Metal` - 10 edges
5. `WhateverXe.kext` - 9 edges
6. `main()` - 8 edges
7. `my_create()` - 8 edges
8. `searched()` - 8 edges
9. `EFI folder structure` - 8 edges
10. `read()` - 7 edges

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

## Communities (83 total, 49 thin omitted)

### Community 0 - "subprocess"
Cohesion: 0.06
Nodes (37): freezewatch.sh, OpenCore config.plist, sleep_power_test.py, WEXXmmProbe property, WEXXmmPsi property, xmm_regs.py, WEXXmmReset property, line() (+29 more)

### Community 1 - "WhateverXe GPU and Boot-args"
Cohesion: 0.07
Nodes (32): amfi_get_out_of_my_way=0x1, AppleIntelTGLCompat, Boot-args table, Iris Xe Tiger Lake graphics patch, Graphics boot-args, WhateverXe v0.6.1 tailored, wrapTGLRecovery, amfi_get_out_of_my_way=0x1 (+24 more)

### Community 2 - "WexTable"
Cohesion: 0.10
Nodes (10): WexHandle, WexTable, -putat, -setBufferoffsetatIndex, -setBuffersoffsetswithRange, -setFunctionatIndex, -setFunctionswithRange, -setOpaqueTriangleIntersectionFunctionWithSignatureatIndex (+2 more)

### Community 3 - "Hit"
Cohesion: 0.40
Nodes (5): Hit, inst, pad, prim, t

### Community 4 - "vtransfer_check.swift"
Cohesion: 0.06
Nodes (24): CoreGraphics, CoreMedia, CoreVideo, WEXRaplProbe property, WhateverXe kext, AppleIntelTGLGraphicsVADriver crash with 420v scaling, -wexgvanoassert, PostInstall/Tools (+16 more)

### Community 5 - "CPU Power Limit (PL1/ECDPTF)"
Cohesion: 0.06
Nodes (26): config.plist (ACPI/Add), cpuclock.c, efi_selftest.py, config.plist, S0ixStandby, S0ixStandby PMC page, S0ixStandby kext, IOPMDeepIdleSupported (Deep Idle) (+18 more)

### Community 7 - "EFI folder structure"
Cohesion: 0.05
Nodes (40): BIOS defaults restore procedure, Block Sleep Disabled, Fastboot = Thorough, SATA/NVMe Operation = AHCI/NVMe, Secure Boot Disabled, SpeedStep / Speed Shift Enabled, VT-d Enabled, SK hynix BC711 NVMe (+32 more)

### Community 8 - "hang_repro.swift"
Cohesion: 0.05
Nodes (23): AppKit, AVFoundation, Foundation, Metal, timed(), pct(), run(), decodeOnce() (+15 more)

### Community 9 - "mtlleak_check.swift"
Cohesion: 0.14
Nodes (15): Darwin, boot-args -wexxferfix -wexvafix -wexleakfix, WhateverXe Graphics 0.4.4, WhateverXe issue 47 (Metal command buffer leak), alert(), append(), sample(), freezewatch.sh script (+7 more)

### Community 10 - "vtbgra.c"
Cohesion: 0.21
Nodes (3): my_create(), my_cwo(), patched()

### Community 11 - "metal_raytracing"
Cohesion: 0.21
Nodes (3): k(), k(), k()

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
Cohesion: 0.14
Nodes (14): AirportItlwm.kext (fallback), awdl0 interface / AWDL, Intel AX201 Wi-Fi, BTLEAdvFixup 0.9.1, ForbiddenItlwm 0.5.4-beta.2, IntelBTPatcher.kext, -itlawdl* boot flags, com.apple.wifip2pd launchd service (+6 more)

### Community 52 - "llvm.py"
Cohesion: 0.13
Nodes (17): adapter(), constant(), convert(), fields(), fix_table_store(), helper(), libir(), link() (+9 more)

### Community 53 - "many.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 55 - "tables.py"
Cohesion: 0.11
Nodes (8): emulate(), call(), function_id(), one_copy_of_each_constant(), prepare(), split_args(), Unsupported, wrapper()

### Community 58 - "all.metal"
Cohesion: 0.10
Nodes (26): alpha(), box(), BoxAnswer, curve(), cutout(), Hit, inst, pad (+18 more)

### Community 59 - "box.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 60 - "motion.metal"
Cohesion: 0.14
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 61 - "esp.sh"
Cohesion: 0.39
Nodes (7): args(), get(), put(), esp.sh script, status(), uuid(), without()

### Community 62 - "inst.metal"
Cohesion: 0.14
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 63 - "Ray"
Cohesion: 0.50
Nodes (3): Ray, d, o

### Community 64 - "render.metal"
Cohesion: 0.15
Nodes (10): Hit, inst, pad, prim, t, k(), Ray, d (+2 more)

### Community 67 - "primdata.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 68 - "curve.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 70 - "primgeo.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 73 - "cpuclock.c"
Cohesion: 0.19
Nodes (6): powermetrics, now(), run(), cpulimit_probe.sh script, main(), now()

### Community 79 - "searched"
Cohesion: 0.42
Nodes (3): answer(), property(), searched()

### Community 84 - "smcsensors.c"
Cohesion: 0.43
Nodes (5): AppleSMC, call(), k4(), main(), rd()

### Community 85 - "airplayfix.sh"
Cohesion: 0.33
Nodes (4): ControlCenter, airplayfix.sh script, install_airplayfix.sh script, uninstall_airplayfix.sh script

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
- **139 isolated node(s):** `WEXRT_DISABLE`, `inst`, `pad`, `prim`, `t` (+134 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 355 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)
- **49 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `PostInstall/Tools` connect `vtransfer_check.swift` to `mtlleak_check.swift`?**
  _High betweenness centrality (0.110) - this node is a cross-community bridge._
- **What connects `WEXRT_DISABLE`, `inst`, `pad` to the rest of the system?**
  _139 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `subprocess` be split into smaller, more focused modules?**
  _Cohesion score 0.05822784810126582 - nodes in this community are weakly interconnected._
- **Why does `-wexnohwdecode` connect `WhateverXe GPU and Boot-args` to `vtransfer_check.swift`?**
  _High betweenness centrality (0.108) - this node is a cross-community bridge._
- **Should `WhateverXe GPU and Boot-args` be split into smaller, more focused modules?**
  _Cohesion score 0.07056451612903226 - nodes in this community are weakly interconnected._

### Low-confidence Hints
_AMBIGUOUS edges — the extractor was unsure. Verify before acting on these._

- **What is the exact relationship between `psi_extract.py` and `xmm_psi.py`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._
- **What is the exact relationship between `PerfLimitProbe (rolled back)` and `CPU PL1 power throttle`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._