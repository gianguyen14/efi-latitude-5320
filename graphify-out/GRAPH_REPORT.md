# Graph Report - efi-latitude-5320  (2026-12-06)

## Corpus Check
- 199 files · ~130,494 words
- Verdict: corpus is large enough that graph structure adds value.
- Unclassified: 178 file(s) not represented in the graph (top: (none) 44, .plist 37, .icns 30)
- WARNING: 178 of 380 files seen (47%) have no supported extractor and are missing from this graph entirely. It may look complete while representing only part of the codebase.

## Summary
- 1377 nodes · 2288 edges · 159 communities (76 shown, 83 thin omitted)
- Extraction: 97% EXTRACTED · 3% INFERRED · 0% AMBIGUOUS · INFERRED: 61 edges (avg confidence: 0.85)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `4a26295d`
- Run `git rev-parse HEAD` and compare to check if the graph is stale.
- Run `graphify update .` after code changes (no API cost).

## Community Hubs (Navigation)
- av1hdr.c
- WhateverXe.kext
- WexTable
- query.metal
- vtransfer_check.swift
- CPU Power Limit (PL1/ECDPTF)
- install_wa3.sh
- Recommended BIOS settings
- subprocess
- gfx044.sh
- airplayfix.sh
- metal_raytracing
- rec.sh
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
- WexM4Render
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
- struct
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
- sys
- EFI folder structure
- S0ixStandby.kext (labrouss 0.5.4)
- Sleep deadlock on Tiger Lake
- btpin.c
- rendadd.sh
- bundle.sh
- redirect.sh
- adapter.sh
- pack.sh
- builtins.sh
- after.sh
- builtins_ref.h
- hang_repro.swift
- mesh/run.sh
- av1dec.c
- ca.sh
- dylib.sh script
- driver.sh
- argtab.sh
- flags.sh
- plistlib
- sign.sh
- stdio
- gpu_all.sh
- features.sh
- cpuclock.c
- Boot-args table
- pmc_decode.py
- lv.sh
- BTLEAdvFixup.kext
- vtencode_check.swift
- vp9/driver.sh
- raplprobe.py
- gencmds.py
- prepare.sh
- hang_kill.swift
- vtencode_verify.swift
- Metal
- smcsensors.c
- CoreVideo
- mtlleak_check.swift
- regprobe.c
- check
- String
- WexM4Compiler
- WexM4Archive
- Iris Xe Tiger Lake graphics patch
- WexM4Encoder
- WexM4Buffer
- WexM4Queue
- WexM4Residency
- -endCompute
- WexM4Heap
- NSObject
- WexM4Table
- freezewatch.sh
- -runcountoptions
- WexM4Encoder
- -wexnohwdecode
- WexM4Feedback
- NSObject
- metal4/app.sh
- metal4/run.sh

## God Nodes (most connected - your core abstractions)
1. `-op` - 66 edges
2. `-op` - 66 edges
3. `WexM4Render` - 59 edges
4. `WexM4Encoder` - 53 edges
5. `WexMeshEncoder` - 32 edges
6. `WexM4Compiler` - 28 edges
7. `-endBlit` - 22 edges
8. `WexM4Queue` - 21 edges
9. `-blit` - 20 edges
10. `WexM4Buffer` - 20 edges

## Surprising Connections (you probably didn't know these)
- `ForbiddenItlwm 0.5.4-beta.2` --semantically_similar_to--> `AirDrop via ForbiddenItlwm AWDL`  [INFERRED] [semantically similar]
  docs/AIRDROP.md → HANDOFF_CONTEXT.md
- `freezewatch.sh` --references--> `sample()`  [INFERRED]
  docs/analysis/freezewatch.sh.md → PostInstall/Tools/gpufreq_watch.py
- `xmm_regs.py` --references--> `read()`  [INFERRED]
  docs/analysis/xmm_regs.py.md → PostInstall/Tools/xmm/xmm_regs.py
- `WhateverXe v0.6.1 tailored` --semantically_similar_to--> `WhateverXe.kext`  [INFERRED] [semantically similar]
  docs/HARDWARE_AND_PATCHES.md → HANDOFF_CONTEXT.md
- `Sleep deadlock on Tiger Lake` --semantically_similar_to--> `S3/S4 sleep failure (no S3 firmware)`  [INFERRED] [semantically similar]
  docs/SLEEP_AND_POWER_MANAGEMENT.md → HANDOFF_CONTEXT.md

## Import Cycles
- None detected.

## Hyperedges (group relationships)
- **airplayfix install flow** — postinstall_tools_airplayfix_install_airplayfix, postinstall_tools_airplayfix_vtbgra, postinstall_tools_airplayfix_airplayfix [EXTRACTED 0.75]
- **freezewatch install flow** — postinstall_tools_install_freezewatch, postinstall_tools_smcsensors, postinstall_tools_freezewatch [EXTRACTED 0.75]
- **AirDrop AWDL stack** — docs_airdrop_forbiddenitlwm, docs_airdrop_btleadvfixup, docs_airdrop_wifip2pd, docs_airdrop_awdl0, docs_airdrop_itlawdl_flags [EXTRACTED 0.85]
- **Deep Idle sleep stack** — handoff_context_s0ixstandby, handoff_context_ssdt_pepd_sta, handoff_context_ssdt_deepidle, handoff_context_pepd, handoff_context_ssdt_s3 [EXTRACTED 0.85]
- **GPU reset storm fix set** — handoff_context_wexnoposh, handoff_context_wexleakfix, handoff_context_wexteardownfix, handoff_context_wexnoccs [EXTRACTED 0.85]
- **XMM 7360 modem probe/decode tools** — postinstall_tools_xmm_xmm_decode, postinstall_tools_xmm_xmm_psi, postinstall_tools_xmm_xmm_regs, postinstall_tools_xmm_xmm_reset [EXTRACTED 0.85]

## Communities (159 total, 83 thin omitted)

### Community 0 - "av1hdr.c"
Cohesion: 0.19
Nodes (28): av1_next(), clip(), delta_q(), f(), filters(), frame_and_render_size(), frame_header(), global_motion() (+20 more)

### Community 1 - "WhateverXe.kext"
Cohesion: 0.15
Nodes (13): App Store GPU hang (VTDecoder fixed batch 0x402db000), EFI repository (efi-latitude-5320), Bounded engine reset (-wexnoreset toggles), Dell Latitude 5320 (i5-1145G7, Iris Xe), WhateverXe fork repository, WhateverXe.kext, WhateverXe-Graphics payload (0.4.4), XHCI-unsupported.kext (must stay enabled) (+5 more)

### Community 2 - "WexTable"
Cohesion: 0.09
Nodes (10): WexHandle, WexTable, -gpuResourceID, -putat, -setBufferoffsetatIndex, -setBuffersoffsetswithRange, -setFunctionatIndex, -setFunctionswithRange (+2 more)

### Community 3 - "query.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 4 - "vtransfer_check.swift"
Cohesion: 0.15
Nodes (8): AppleIntelTGLGraphicsVADriver crash with 420v scaling, -wexgvanoassert, VA driver crash +0x1336f3 (GVA pixel transfer), MachO, buffer(), fill(), mean(), vaLoaded()

### Community 5 - "CPU Power Limit (PL1/ECDPTF)"
Cohesion: 0.09
Nodes (18): config.plist (ACPI/Add), cpuclock.c, efi_selftest.py, config.plist, S0ixStandby, Dell EC DPTF client (ECDV.DPST), SSDT-ECDPTF.dsl, SSDT-PL1.dsl (+10 more)

### Community 7 - "Recommended BIOS settings"
Cohesion: 0.18
Nodes (11): BIOS defaults restore procedure, Fastboot = Thorough, SATA/NVMe Operation = AHCI/NVMe, Secure Boot Disabled, VT-d Enabled, SK hynix BC711 NVMe, PC711Probe.kext, macOS Tahoe 26.7.1 (+3 more)

### Community 8 - "subprocess"
Cohesion: 0.12
Nodes (12): WEXXmmProbe property, WEXXmmPsi property, xmm_regs.py, WEXXmmReset property, reference(), decode(), registers(), main() (+4 more)

### Community 9 - "gfx044.sh"
Cohesion: 0.43
Nodes (6): boot-args -wexxferfix -wexvafix -wexleakfix, WhateverXe Graphics 0.4.4, check_pkg(), need_root(), PATH, gfx044.sh script

### Community 10 - "airplayfix.sh"
Cohesion: 0.33
Nodes (4): ControlCenter, airplayfix.sh script, install_airplayfix.sh script, uninstall_airplayfix.sh script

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
Cohesion: 0.07
Nodes (32): adapter(), constant(), convert(), fields(), fix_table_store(), helper(), libir(), link() (+24 more)

### Community 53 - "many.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 55 - "WexM4Render"
Cohesion: 0.07
Nodes (47): -op, WexM4Render, -add, -barrierAfterEncoderStagesbeforeEncoderStagesvisibilityOptions, -barrierAfterQueueStagesbeforeStagesvisibilityOptions, -barrierAfterStagesbeforeQueueStagesvisibilityOptions, -dispatchThreadsPerTile, -drawIndexedPrimitivesindexCountindexTypeindexBufferindexBufferLength (+39 more)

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
Cohesion: 0.36
Nodes (8): args(), get(), known(), put(), esp.sh script, status(), uuid(), without()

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

### Community 69 - "struct"
Cohesion: 0.21
Nodes (10): freezewatch.sh, line(), sample(), captures(), decode(), history(), is_history(), main() (+2 more)

### Community 70 - "primgeo.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 73 - "pack.metal"
Cohesion: 0.06
Nodes (47): Args, bias, first, in, more, flip(), k(), Op (+39 more)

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
Cohesion: 0.18
Nodes (8): BlueToolFixup/BTLEAdvFixup, bluetoothd, addChunk(), main(), matches(), parsePatterns(), scan(), x86Slice()

### Community 91 - "redirect.sh"
Cohesion: 0.67
Nodes (3): inside(), redirect.sh script, TEMPORAL

### Community 92 - "adapter.sh"
Cohesion: 0.54
Nodes (7): asuser(), finish(), place(), putback(), adapter.sh script, check(), sha()

### Community 96 - "after.sh"
Cohesion: 0.83
Nodes (3): load(), say(), after.sh script

### Community 97 - "builtins_ref.h"
Cohesion: 0.18
Nodes (10): half(), main(), want(), ref_from_rgb9e5(), ref_from_small(), ref_input(), ref_rg11b10(), ref_rgb9e5() (+2 more)

### Community 98 - "hang_repro.swift"
Cohesion: 0.27
Nodes (7): churnLoad(), finish(), presentLoad(), running(), smallLoad(), stop(), temperature()

### Community 100 - "av1dec.c"
Cohesion: 0.07
Nodes (37): address(), check(), die(), distance(), emit_n(), finish_batch(), frame_state(), fresh() (+29 more)

### Community 101 - "ca.sh"
Cohesion: 0.83
Nodes (3): key(), request(), ca.sh script

### Community 103 - "driver.sh"
Cohesion: 0.83
Nodes (3): lv(), driver.sh script, swap_back()

### Community 111 - "plistlib"
Cohesion: 0.23
Nodes (4): sleep_power_test.py, battery(), main(), s0ix()

### Community 119 - "cpuclock.c"
Cohesion: 0.21
Nodes (6): powermetrics, now(), run(), cpulimit_probe.sh script, main(), now()

### Community 120 - "Boot-args table"
Cohesion: 0.38
Nodes (7): Boot-args table, Camera / video call GPU reset storm, -s0ixd3, -wexleakfix / TGL POSH leak fix, -wexnoccs, -wexnoposh, -wexteardownfix

### Community 121 - "pmc_decode.py"
Cohesion: 0.22
Nodes (11): S0ixStandby PMC page, S0ixStandby kext, IOPMDeepIdleSupported (Deep Idle), SSDT-DEEPIDLE.dsl, ACPI Patch PEPD._STA to XSTA, SSDT-PEPD-STA.dsl, dw(), ltr_text() (+3 more)

### Community 123 - "BTLEAdvFixup.kext"
Cohesion: 0.29
Nodes (7): BTLEAdvFixup 0.9.1, IntelBTPatcher.kext, AirDrop via ForbiddenItlwm AWDL, BlueToolFixup.kext, BTLEAdvFixup.kext, btpin LaunchDaemon, btpin (README 2.5)

### Community 124 - "vtencode_check.swift"
Cohesion: 0.19
Nodes (8): CoreMedia, CoreVideo, WEXRaplProbe property, WhateverXe kext, PostInstall/Tools, check(), wexcapture.sh script, VideoToolbox

### Community 125 - "vp9/driver.sh"
Cohesion: 0.60
Nodes (5): installed(), loads(), root(), driver.sh script, switch()

### Community 126 - "raplprobe.py"
Cohesion: 0.38
Nodes (8): bits(), decode(), ec(), ecline(), main(), read_blob(), row(), val()

### Community 127 - "gencmds.py"
Cohesion: 0.47
Nodes (3): clean(), fields(), load()

### Community 129 - "hang_kill.swift"
Cohesion: 0.15
Nodes (7): AppKit, AVFoundation, reportNames(), spawn(), temperature(), pct(), QuartzCore

### Community 130 - "vtencode_verify.swift"
Cohesion: 0.57
Nodes (4): expectedLuma(), fill(), gradient(), measure()

### Community 131 - "Metal"
Cohesion: 0.12
Nodes (5): Foundation, Metal, timed(), pct(), run()

### Community 132 - "smcsensors.c"
Cohesion: 0.43
Nodes (5): AppleSMC, call(), k4(), main(), rd()

### Community 133 - "CoreVideo"
Cohesion: 0.40
Nodes (3): CoreGraphics, ms(), pct()

### Community 134 - "mtlleak_check.swift"
Cohesion: 0.33
Nodes (5): Darwin, WhateverXe issue 47 (Metal command buffer leak), WindowServer memory leak (Metal POSH buffer), mallocInUse(), run()

### Community 136 - "regprobe.c"
Cohesion: 0.09
Nodes (13): my_create(), my_cwo(), patched(), decode(), factory(), finalize(), invalidate(), main() (+5 more)

### Community 138 - "String"
Cohesion: 0.10
Nodes (13): decodeOnce(), log(), stop(), victim(), pipeline(), texture(), Way, based (+5 more)

### Community 139 - "WexM4Compiler"
Cohesion: 0.10
Nodes (34): WexM4Compiler, -device, -finished, -initOndescriptor, -label, -newBinaryFunctionWithDescriptorcompilerTaskOptionscompletionHandler, -newBinaryFunctionWithDescriptorcompilerTaskOptionserror, -newComputePipelineStateWithDescriptorcompilerTaskOptionscompletionHandler (+26 more)

### Community 140 - "WexM4Archive"
Cohesion: 0.29
Nodes (6): WexM4Archive, -newBinaryFunctionWithDescriptorerror, -newComputePipelineStateWithDescriptordynamicLinkingDescriptorerror, -newComputePipelineStateWithDescriptorerror, -newRenderPipelineStateWithDescriptordynamicLinkingDescriptorerror, -newRenderPipelineStateWithDescriptorerror

### Community 141 - "Iris Xe Tiger Lake graphics patch"
Cohesion: 0.40
Nodes (5): AppleIntelTGLCompat, Iris Xe Tiger Lake graphics patch, Graphics boot-args, WhateverXe v0.6.1 tailored, wrapTGLRecovery

### Community 142 - "WexM4Encoder"
Cohesion: 0.27
Nodes (20): -copyFromBuffersourceOffsetsourceBytesPerRowsourceBytesPerImagesourceSizetoTexturedestinationSlicedestinationLeveldestinationOrigin, -copyFromBuffersourceOffsetsourceBytesPerRowsourceBytesPerImagesourceSizetoTexturedestinationSlicedestinationLeveldestinationOriginoptions, -copyFromBuffersourceOffsettoBufferdestinationOffsetsize, -copyFromTexturesourceSlicesourceLevelsourceOriginsourceSizetoBufferdestinationOffsetdestinationBytesPerRowdestinationBytesPerImage, -copyFromTexturesourceSlicesourceLevelsourceOriginsourceSizetoBufferdestinationOffsetdestinationBytesPerRowdestinationBytesPerImageoptions, -copyFromTexturesourceSlicesourceLevelsourceOriginsourceSizetoTexturedestinationSlicedestinationLeveldestinationOrigin, -copyFromTexturesourceSlicesourceLeveltoTexturedestinationSlicedestinationLevelsliceCountlevelCount, -copyFromTexturetoTexture (+12 more)

### Community 143 - "WexM4Buffer"
Cohesion: 0.12
Nodes (23): -initOn, WexM4Buffer, -beginCommandBufferWithAllocator, -beginCommandBufferWithAllocatoroptions, -computeCommandEncoder, -device, -initOn, -machineLearningCommandEncoder (+15 more)

### Community 144 - "WexM4Queue"
Cohesion: 0.15
Nodes (15): WexM4Queue, -addResidencySet, -addResidencySetscount, -commitcount, -commitcountoptions, -copyBufferMappingsFromBuffertoBufferoperationscount, -copyTextureMappingsFromTexturetoTextureoperationscount, -device (+7 more)

### Community 145 - "WexM4Residency"
Cohesion: 0.16
Nodes (13): WexM4Residency, -addAllocation, -addAllocationscount, -allAllocations, -allocatedSize, -allocationCount, -containsAllocation, -device (+5 more)

### Community 146 - "-endCompute"
Cohesion: 0.24
Nodes (18): -renderCommandEncoderWithDescriptor, -buildAccelerationStructuredescriptorscratchBuffer, -copyAccelerationStructuretoAccelerationStructure, -copyAndCompactAccelerationStructuretoAccelerationStructure, -endEncoding, -insertDebugSignpost, -refitAccelerationStructuredescriptordestinationscratchBufferoptions, -waitForFencebeforeEncoderStages (+10 more)

### Community 147 - "WexM4Heap"
Cohesion: 0.38
Nodes (6): WexM4Heap, -count, -initWith, -invalidateCounterRange, -resolveCounterRange, -type

### Community 148 - "NSObject"
Cohesion: 0.29
Nodes (6): WexM4Allocator, -allocatedSize, -device, -initOnlabel, -label, -reset

### Community 149 - "WexM4Table"
Cohesion: 0.24
Nodes (9): WexM4Table, -device, -initOndescriptor, -label, -setAddressatIndex, -setAddressattributeStrideatIndex, -setResourceatBufferIndex, -setSamplerStateatIndex (+1 more)

### Community 150 - "freezewatch.sh"
Cohesion: 0.43
Nodes (5): alert(), append(), sample(), freezewatch.sh script, install_freezewatch.sh script

### Community 151 - "-runcountoptions"
Cohesion: 0.56
Nodes (8): -endCommandBuffer, -commandBuffer, -runcountoptions, -signalDrawable, -signalEventvalue, -waitForEventvalue, -commandBuffer, -commit

### Community 152 - "WexM4Encoder"
Cohesion: 0.15
Nodes (19): WexM4Encoder, -barrierAfterEncoderStagesbeforeEncoderStagesvisibilityOptions, -barrierAfterQueueStagesbeforeStagesvisibilityOptions, -barrierAfterStagesbeforeQueueStagesvisibilityOptions, -copyFromTensorsourceOriginsourceDimensionstoTensordestinationOrigindestinationDimensions, -dispatchThreadgroupsthreadsPerThreadgroup, -dispatchThreadgroupsWithIndirectBufferthreadsPerThreadgroup, -dispatchThreadsthreadsPerThreadgroup (+11 more)

### Community 153 - "-wexnohwdecode"
Cohesion: 0.33
Nodes (6): amfi_get_out_of_my_way=0x1, amfi_get_out_of_my_way=0x1, Mirra (iPhone Mirroring tool), -wexnohwdecode, airplayfix tool (AirPlay mirroring black fix), iPhone Mirroring via Mirra

### Community 154 - "WexM4Feedback"
Cohesion: 0.29
Nodes (4): WexM4Feedback, -error, -GPUEndTime, -GPUStartTime

### Community 155 - "NSObject"
Cohesion: 0.18
Nodes (7): NSObject, -initWithLibrarybinaryDatadeviceerror, WexM4Task, -compiler, -status, -waitUntilCompleted, WexFunction

## Ambiguous Edges - Review These
- `xmm_psi.py` → `psi_extract.py`  [AMBIGUOUS]
  docs/analysis/psi_extract.py.md · relation: conceptually_related_to
- `PerfLimitProbe (rolled back)` → `CPU PL1 power throttle`  [AMBIGUOUS]
  HANDOFF_CONTEXT.md · relation: conceptually_related_to
- `Display Sleep workaround (pmset)` → `Deep Idle sleep (S0ixStandby)`  [AMBIGUOUS]
  docs/SLEEP_AND_POWER_MANAGEMENT.md · relation: conceptually_related_to
- `Deep Idle sleep (S0ixStandby)` → `pmset display-sleep workaround`  [AMBIGUOUS]
  README.md · relation: conceptually_related_to

## Knowledge Gaps
- **238 isolated node(s):** `-compiler`, `-status`, `-error`, `-GPUStartTime`, `-GPUEndTime` (+233 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 552 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)
- **83 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `half()` connect `builtins_ref.h` to `pack.metal`?**
  _High betweenness centrality (0.200) - this node is a cross-community bridge._
- **What connects `-compiler`, `-status`, `-error` to the rest of the system?**
  _238 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `WexTable` be split into smaller, more focused modules?**
  _Cohesion score 0.08994708994708994 - nodes in this community are weakly interconnected._
- **Why does `k1()` connect `pack.metal` to `builtins_ref.h`?**
  _High betweenness centrality (0.099) - this node is a cross-community bridge._
- **Should `CPU Power Limit (PL1/ECDPTF)` be split into smaller, more focused modules?**
  _Cohesion score 0.09259259259259259 - nodes in this community are weakly interconnected._

### Low-confidence Hints
_AMBIGUOUS edges — the extractor was unsure. Verify before acting on these._

- **What is the exact relationship between `xmm_psi.py` and `psi_extract.py`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._
- **What is the exact relationship between `PerfLimitProbe (rolled back)` and `CPU PL1 power throttle`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._