# Graph Report - efi-latitude-5320  (2026-12-05)

## Corpus Check
- 163 files · ~91,442 words
- Verdict: corpus is large enough that graph structure adds value.
- Unclassified: 177 file(s) not represented in the graph (top: (none) 44, .plist 37, .icns 30)
- WARNING: 177 of 343 files seen (52%) have no supported extractor and are missing from this graph entirely. It may look complete while representing only part of the codebase.

## Summary
- 939 nodes · 1309 edges · 114 communities (48 shown, 66 thin omitted)
- Extraction: 95% EXTRACTED · 5% INFERRED · 0% AMBIGUOUS · INFERRED: 59 edges (avg confidence: 0.86)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `c44bc581`
- Run `git rev-parse HEAD` and compare to check if the graph is stale.
- Run `graphify update .` after code changes (no API cost).

## Community Hubs (Navigation)
- subprocess
- WhateverXe GPU and Boot-args
- wexlink.mm
- query.metal
- vtencode_check.swift
- CPU Power Limit (PL1/ECDPTF)
- install_wa3.sh
- Recommended BIOS settings
- hang_kill.swift
- mtlleak_check.swift
- vtbgra.c
- metal_raytracing
- searched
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
- re
- trace.sh script
- cases.sh
- all.metal
- box.metal
- motion.metal
- esp.sh
- inst.metal
- metal3/run.sh
- render.metal
- sample.sh
- app.sh
- primdata.metal
- curve.metal
- vis.metal
- primgeo.metal
- system.sh
- bench.sh
- pack.metal
- vis.sh
- build-shim.sh
- native.sh
- sandbox.sh
- globals.sh
- WexMeshEncoder
- EFI folder structure
- S0ixStandby.kext (labrouss 0.5.4)
- Sleep deadlock on Tiger Lake
- btpin.c
- cpuclock.c
- Metal
- bundle.sh
- redirect.sh
- adapter.sh
- pack.sh
- builtins.sh
- builtins_ref.h
- BTLEAdvFixup.kext
- airplayfix.sh
- mesh/run.sh
- Picture
- vtransfer_check.swift
- dylib.sh script
- driver.sh
- vtencode_verify.swift
- flags.sh
- CoreVideo
- smcsensors.c
- run
- PostInstall/Tools

## God Nodes (most connected - your core abstractions)
1. `WexMeshEncoder` - 32 edges
2. `lower()` - 18 edges
3. `WexTable` - 13 edges
4. `main()` - 10 edges
5. `Picture` - 10 edges
6. `Metal` - 10 edges
7. `main()` - 9 edges
8. `WhateverXe.kext` - 9 edges
9. `main()` - 8 edges
10. `my_create()` - 8 edges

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

## Communities (114 total, 66 thin omitted)

### Community 0 - "subprocess"
Cohesion: 0.05
Nodes (39): freezewatch.sh, S0ixStandby PMC page, S0ixStandby kext, OpenCore config.plist, sleep_power_test.py, WEXXmmProbe property, WEXXmmPsi property, xmm_regs.py (+31 more)

### Community 1 - "WhateverXe GPU and Boot-args"
Cohesion: 0.11
Nodes (18): AppleIntelTGLCompat, Iris Xe Tiger Lake graphics patch, Graphics boot-args, WhateverXe v0.6.1 tailored, wrapTGLRecovery, App Store GPU hang (VTDecoder fixed batch 0x402db000), EFI repository (efi-latitude-5320), Bounded engine reset (-wexnoreset toggles) (+10 more)

### Community 2 - "wexlink.mm"
Cohesion: 0.06
Nodes (12): NSObject, -initWithLibrarybinaryDatadeviceerror, WexHandle, WexTable, -putat, -setBufferoffsetatIndex, -setBuffersoffsetswithRange, -setFunctionatIndex (+4 more)

### Community 3 - "query.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 4 - "vtencode_check.swift"
Cohesion: 0.17
Nodes (5): CoreMedia, -wexnohwdecode, check(), check(), VideoToolbox

### Community 5 - "CPU Power Limit (PL1/ECDPTF)"
Cohesion: 0.08
Nodes (22): config.plist (ACPI/Add), cpuclock.c, efi_selftest.py, config.plist, S0ixStandby, IOPMDeepIdleSupported (Deep Idle), SSDT-DEEPIDLE.dsl, Dell EC DPTF client (ECDV.DPST) (+14 more)

### Community 7 - "Recommended BIOS settings"
Cohesion: 0.18
Nodes (11): BIOS defaults restore procedure, Fastboot = Thorough, SATA/NVMe Operation = AHCI/NVMe, Secure Boot Disabled, VT-d Enabled, SK hynix BC711 NVMe, PC711Probe.kext, macOS Tahoe 26.7.1 (+3 more)

### Community 8 - "hang_kill.swift"
Cohesion: 0.08
Nodes (19): AppKit, AVFoundation, decodeOnce(), log(), reportNames(), spawn(), stop(), temperature() (+11 more)

### Community 9 - "mtlleak_check.swift"
Cohesion: 0.07
Nodes (30): Darwin, boot-args -wexxferfix -wexvafix -wexleakfix, WhateverXe Graphics 0.4.4, WhateverXe issue 47 (Metal command buffer leak), amfi_get_out_of_my_way=0x1, Boot-args table, amfi_get_out_of_my_way=0x1, Camera / video call GPU reset storm (+22 more)

### Community 10 - "vtbgra.c"
Cohesion: 0.21
Nodes (3): my_create(), my_cwo(), patched()

### Community 12 - "searched"
Cohesion: 0.40
Nodes (3): answer(), property(), searched()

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
Cohesion: 0.13
Nodes (17): adapter(), constant(), convert(), fields(), fix_table_store(), helper(), libir(), link() (+9 more)

### Community 53 - "many.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 55 - "re"
Cohesion: 0.12
Nodes (17): decode(), registers(), as_buffers(), emulate(), call(), emulate_visible(), call(), fits_call() (+9 more)

### Community 58 - "all.metal"
Cohesion: 0.10
Nodes (27): alpha(), box(), BoxAnswer, curve(), cutout(), Hit, inst, pad (+19 more)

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

### Community 64 - "render.metal"
Cohesion: 0.15
Nodes (10): Hit, inst, pad, prim, t, k(), Ray, d (+2 more)

### Community 67 - "primdata.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 68 - "curve.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 69 - "vis.metal"
Cohesion: 0.18
Nodes (5): Edit, Op, Params, k, vis()

### Community 70 - "primgeo.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 73 - "pack.metal"
Cohesion: 0.13
Nodes (27): half(), k0(), k1(), k10(), k11(), k12(), k13(), k14() (+19 more)

### Community 79 - "WexMeshEncoder"
Cohesion: 0.08
Nodes (32): WexMeshDraw, WexMeshEncoder, -byteslengthrendervertexIndex, -conformsToProtocol, -device, -drawMeshThreadgroupsthreadsPerObjectThreadgroupthreadsPerMeshThreadgroup, -drawMeshThreadgroupsWithIndirectBufferindirectBufferOffsetthreadsPerObjectThreadgroupthreadsPerMeshThreadgroup, -drawMeshThreadsthreadsPerObjectThreadgroupthreadsPerMeshThreadgroup (+24 more)

### Community 83 - "EFI folder structure"
Cohesion: 0.18
Nodes (11): SpeedStep / Speed Shift Enabled, Bluetooth stack, CPUFriend + HWP, Wi-Fi AirportItlwm, AirportItlwm.kext, AppleALC.kext alcid=33, BlueToolFixup/IntelBTPatcher/IntelBluetoothFirmware, CPUFriend + CPUFriendDataProvider (+3 more)

### Community 84 - "S0ixStandby.kext (labrouss 0.5.4)"
Cohesion: 0.22
Nodes (9): Block Sleep Disabled, PEPD device (INT33A1, Modern Standby _DSM), -s0ixacnortc, -s0ixecwake (dropped), S0ixStandby.kext (labrouss 0.5.4), S3/S4 sleep failure (no S3 firmware), SSDT-DEEPIDLE.aml, SSDT-PEPD-STA.aml (+1 more)

### Community 85 - "Sleep deadlock on Tiger Lake"
Cohesion: 0.25
Nodes (9): USB port map, Display Sleep workaround (pmset), AppleIntelFramebuffer slow ack, pmset parameters, Sleep deadlock on Tiger Lake, USB wake assertions (2.4G receiver, 58200), Deep Idle sleep (S0ixStandby), pmset display-sleep workaround (+1 more)

### Community 86 - "btpin.c"
Cohesion: 0.14
Nodes (8): BlueToolFixup/BTLEAdvFixup, bluetoothd, addChunk(), main(), matches(), parsePatterns(), scan(), x86Slice()

### Community 87 - "cpuclock.c"
Cohesion: 0.15
Nodes (6): powermetrics, now(), run(), cpulimit_probe.sh script, main(), now()

### Community 89 - "Metal"
Cohesion: 0.19
Nodes (4): Foundation, Metal, timed(), pct()

### Community 91 - "redirect.sh"
Cohesion: 0.67
Nodes (3): inside(), redirect.sh script, TEMPORAL

### Community 92 - "adapter.sh"
Cohesion: 0.54
Nodes (7): asuser(), finish(), place(), putback(), adapter.sh script, check(), sha()

### Community 95 - "builtins_ref.h"
Cohesion: 0.18
Nodes (9): main(), want(), ref_from_rgb9e5(), ref_from_small(), ref_input(), ref_rg11b10(), ref_rgb9e5(), ref_small() (+1 more)

### Community 96 - "BTLEAdvFixup.kext"
Cohesion: 0.29
Nodes (7): BTLEAdvFixup 0.9.1, IntelBTPatcher.kext, AirDrop via ForbiddenItlwm AWDL, BlueToolFixup.kext, BTLEAdvFixup.kext, btpin LaunchDaemon, btpin (README 2.5)

### Community 97 - "airplayfix.sh"
Cohesion: 0.33
Nodes (4): ControlCenter, airplayfix.sh script, install_airplayfix.sh script, uninstall_airplayfix.sh script

### Community 100 - "Picture"
Cohesion: 0.12
Nodes (16): How, ARRAYS, GROUPS, INDIRECT, MIXED, THREADS, Picture, CELLS (+8 more)

### Community 101 - "vtransfer_check.swift"
Cohesion: 0.22
Nodes (5): AppleIntelTGLGraphicsVADriver crash with 420v scaling, MachO, buffer(), fill(), mean()

### Community 104 - "vtencode_verify.swift"
Cohesion: 0.57
Nodes (4): expectedLuma(), fill(), gradient(), measure()

### Community 110 - "CoreVideo"
Cohesion: 0.33
Nodes (4): CoreGraphics, CoreVideo, ms(), pct()

### Community 111 - "smcsensors.c"
Cohesion: 0.43
Nodes (5): AppleSMC, call(), k4(), main(), rd()

### Community 113 - "PostInstall/Tools"
Cohesion: 0.40
Nodes (4): WEXRaplProbe property, WhateverXe kext, PostInstall/Tools, wexcapture.sh script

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
- **171 isolated node(s):** `-initWithLibrarybinaryDatadeviceerror`, `-conformsToProtocol`, `-forwardInvocation`, `-isKindOfClass`, `-memoryBarrierWithResourcescountafterStagesbeforeStages` (+166 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 421 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)
- **66 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `half()` connect `pack.metal` to `builtins_ref.h`?**
  _High betweenness centrality (0.264) - this node is a cross-community bridge._
- **What connects `-initWithLibrarybinaryDatadeviceerror`, `-conformsToProtocol`, `-forwardInvocation` to the rest of the system?**
  _171 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `subprocess` be split into smaller, more focused modules?**
  _Cohesion score 0.05432098765432099 - nodes in this community are weakly interconnected._
- **Should `WhateverXe GPU and Boot-args` be split into smaller, more focused modules?**
  _Cohesion score 0.1111111111111111 - nodes in this community are weakly interconnected._

### Low-confidence Hints
_AMBIGUOUS edges — the extractor was unsure. Verify before acting on these._

- **What is the exact relationship between `psi_extract.py` and `xmm_psi.py`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._
- **What is the exact relationship between `PerfLimitProbe (rolled back)` and `CPU PL1 power throttle`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._
- **What is the exact relationship between `Display Sleep workaround (pmset)` and `Deep Idle sleep (S0ixStandby)`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._