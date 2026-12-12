# Graph Report - efi-latitude-5320  (2026-12-12)

## Corpus Check
- 222 files · ~178,097 words
- Verdict: corpus is large enough that graph structure adds value.
- Unclassified: 179 file(s) not represented in the graph (top: (none) 45, .plist 37, .icns 30)
- WARNING: 179 of 404 files seen (44%) have no supported extractor and are missing from this graph entirely. It may look complete while representing only part of the codebase.

## Summary
- 1649 nodes · 3002 edges · 184 communities (93 shown, 91 thin omitted)
- Extraction: 95% EXTRACTED · 5% INFERRED · 0% AMBIGUOUS · INFERRED: 153 edges (avg confidence: 0.85)
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `d0751906`
- Run `git rev-parse HEAD` and compare to check if the graph is stale.
- Run `graphify update .` after code changes (no API cost).

## Community Hubs (Navigation)
- vtav1.c
- WhateverXe.kext
- -stateOp
- query.metal
- vtransfer_check.swift
- CPU Power Limit (PL1/ECDPTF)
- install_wa3.sh
- Recommended BIOS settings
- subprocess
- stdio
- WexM4Render
- tensorops.metal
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
- lower
- many.metal
- run.sh
- WexM4Buffer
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
- uint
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
- WexM4Encoder
- after.sh
- builtins_ref.h
- WexM4ViewPool
- mesh/run.sh
- av1dec.c
- ca.sh
- dylib.sh script
- driver.sh
- argtab.sh
- flags.sh
- vttest.c
- sign.sh
- tables.py
- gpu_all.sh
- features.sh
- cpuclock.c
- WexM4Pipeline
- subprocess
- lv.sh
- WexTensor
- WexTable
- vp9/driver.sh
- raplprobe.py
- gencmds.py
- prepare.sh
- Metal
- vtencode_verify.swift
- -compute
- WexMLBinding
- CoreVideo
- shimhook.c
- hang_kill.swift
- vis.metal
- vtencode_check.swift
- WexM4Buffer
- WexM4Compiler
- Args
- vtbgra.c
- Boot-args table
- Who
- searched
- mtlleak_check.swift
- hang_repro.swift
- String
- WexM4Heap
- regprobe.c
- metal_stdlib
- mkmodel.py
- mkquant.py
- Way
- WexM4Residency
- How
- metal4/app.sh
- metal4/run.sh
- NSObject
- avdsend.c
- rec.metal
- build.sh
- WexM4Archive
- WexM4Table
- mlcpu/run.sh
- WexM4Allocator
- quadcheck.swift
- run
- is
- WexM4ML
- check
- Mirra (iPhone Mirroring tool)
- Iris Xe Tiger Lake graphics patch
- simdfix.sh script
- WexM4Feedback
- timed
- -popDebugGroup
- btfix.sh
- -insertDebugSignpost

## God Nodes (most connected - your core abstractions)
1. `-stateOp` - 68 edges
2. `WexM4Render` - 61 edges
3. `WexM4Encoder` - 54 edges
4. `-op` - 52 edges
5. `-op` - 52 edges
6. `WexMeshEncoder` - 32 edges
7. `Model` - 29 edges
8. `WexM4Compiler` - 28 edges
9. `-endBlit` - 25 edges
10. `-compute` - 24 edges

## Surprising Connections (you probably didn't know these)
- `freezewatch.sh` --references--> `sample()`  [INFERRED]
  docs/analysis/freezewatch.sh.md → PostInstall/Tools/gpufreq_watch.py
- `xmm_regs.py` --references--> `read()`  [INFERRED]
  docs/analysis/xmm_regs.py.md → PostInstall/Tools/xmm/xmm_regs.py
- `WhateverXe v0.6.1 tailored` --semantically_similar_to--> `WhateverXe.kext`  [INFERRED] [semantically similar]
  docs/HARDWARE_AND_PATCHES.md → HANDOFF_CONTEXT.md
- `ForbiddenItlwm 0.5.4-beta.2` --semantically_similar_to--> `AirDrop via ForbiddenItlwm AWDL`  [INFERRED] [semantically similar]
  docs/AIRDROP.md → HANDOFF_CONTEXT.md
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

## Communities (184 total, 91 thin omitted)

### Community 0 - "vtav1.c"
Cohesion: 0.22
Nodes (11): accepts(), attributes(), decode(), factory(), finalize(), invalidate(), property(), start() (+3 more)

### Community 1 - "WhateverXe.kext"
Cohesion: 0.15
Nodes (13): App Store GPU hang (VTDecoder fixed batch 0x402db000), EFI repository (efi-latitude-5320), Bounded engine reset (-wexnoreset toggles), Dell Latitude 5320 (i5-1145G7, Iris Xe), WhateverXe fork repository, WhateverXe.kext, WhateverXe-Graphics payload (0.4.4), XHCI-unsupported.kext (must stay enabled) (+5 more)

### Community 2 - "-stateOp"
Cohesion: 0.21
Nodes (30): -copyFromBuffersourceOffsetsourceBytesPerRowsourceBytesPerImagesourceSizetoTexturedestinationSlicedestinationLeveldestinationOrigin, -copyFromBuffersourceOffsetsourceBytesPerRowsourceBytesPerImagesourceSizetoTexturedestinationSlicedestinationLeveldestinationOriginoptions, -copyFromBuffersourceOffsettoBufferdestinationOffsetsize, -copyFromTexturesourceSlicesourceLevelsourceOriginsourceSizetoBufferdestinationOffsetdestinationBytesPerRowdestinationBytesPerImage, -copyFromTexturesourceSlicesourceLevelsourceOriginsourceSizetoBufferdestinationOffsetdestinationBytesPerRowdestinationBytesPerImageoptions, -copyFromTexturesourceSlicesourceLevelsourceOriginsourceSizetoTexturedestinationSlicedestinationLeveldestinationOrigin, -copyFromTexturesourceSlicesourceLeveltoTexturedestinationSlicedestinationLevelsliceCountlevelCount, -copyFromTexturetoTexture (+22 more)

### Community 3 - "query.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 4 - "vtransfer_check.swift"
Cohesion: 0.18
Nodes (6): AppleIntelTGLGraphicsVADriver crash with 420v scaling, MachO, buffer(), fill(), mean(), vaLoaded()

### Community 5 - "CPU Power Limit (PL1/ECDPTF)"
Cohesion: 0.08
Nodes (22): config.plist (ACPI/Add), cpuclock.c, efi_selftest.py, config.plist, S0ixStandby, IOPMDeepIdleSupported (Deep Idle), SSDT-DEEPIDLE.dsl, Dell EC DPTF client (ECDV.DPST) (+14 more)

### Community 7 - "Recommended BIOS settings"
Cohesion: 0.18
Nodes (11): BIOS defaults restore procedure, Fastboot = Thorough, SATA/NVMe Operation = AHCI/NVMe, Secure Boot Disabled, VT-d Enabled, SK hynix BC711 NVMe, PC711Probe.kext, macOS Tahoe 26.7.1 (+3 more)

### Community 8 - "subprocess"
Cohesion: 0.12
Nodes (12): WEXXmmProbe property, WEXXmmPsi property, xmm_regs.py, WEXXmmReset property, reference(), decode(), registers(), main() (+4 more)

### Community 9 - "stdio"
Cohesion: 0.17
Nodes (6): AppleSMC, start(), call(), k4(), main(), rd()

### Community 10 - "WexM4Render"
Cohesion: 0.09
Nodes (38): WexM4Render, -add, -barrierAfterEncoderStagesbeforeEncoderStagesvisibilityOptions, -barrierAfterQueueStagesbeforeStagesvisibilityOptions, -barrierAfterStagesbeforeQueueStagesvisibilityOptions, -dispatchThreadsPerTile, -drawIndexedPrimitivesindexCountindexTypeindexBufferindexBufferLength, -drawIndexedPrimitivesindexCountindexTypeindexBufferindexBufferLengthinstanceCount (+30 more)

### Community 11 - "tensorops.metal"
Cohesion: 0.14
Nodes (27): at(), convolution(), least(), matmul(), together(), View, view(), off (+19 more)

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

### Community 52 - "lower"
Cohesion: 0.11
Nodes (19): p(), p(), adapter(), constant(), convert(), fields(), fix_table_store(), helper() (+11 more)

### Community 53 - "many.metal"
Cohesion: 0.15
Nodes (9): Hit, inst, pad, prim, t, k(), Ray, d (+1 more)

### Community 55 - "WexM4Buffer"
Cohesion: 0.15
Nodes (26): -endCommandBuffer, -commandBuffer, -commandBuffer, WexM4Queue, -addResidencySet, -addResidencySetscount, -commitcount, -commitcountoptions (+18 more)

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

### Community 73 - "uint"
Cohesion: 0.14
Nodes (26): k0(), k1(), k10(), k11(), k12(), k13(), k14(), k15() (+18 more)

### Community 79 - "WexMeshEncoder"
Cohesion: 0.08
Nodes (32): WexMeshDraw, WexMeshEncoder, -byteslengthrendervertexIndex, -conformsToProtocol, -device, -drawMeshThreadgroupsthreadsPerObjectThreadgroupthreadsPerMeshThreadgroup, -drawMeshThreadgroupsWithIndirectBufferindirectBufferOffsetthreadsPerObjectThreadgroupthreadsPerMeshThreadgroup, -drawMeshThreadsthreadsPerObjectThreadgroupthreadsPerMeshThreadgroup (+24 more)

### Community 82 - "sys"
Cohesion: 0.11
Nodes (3): OpenCore config.plist, leave(), put()

### Community 83 - "EFI folder structure"
Cohesion: 0.18
Nodes (11): SpeedStep / Speed Shift Enabled, Bluetooth stack, CPUFriend + HWP, Wi-Fi AirportItlwm, AirportItlwm.kext, AppleALC.kext alcid=33, BlueToolFixup/IntelBTPatcher/IntelBluetoothFirmware, CPUFriend + CPUFriendDataProvider (+3 more)

### Community 84 - "S0ixStandby.kext (labrouss 0.5.4)"
Cohesion: 0.20
Nodes (10): Block Sleep Disabled, PEPD device (INT33A1, Modern Standby _DSM), -s0ixacnortc, -s0ixd3, -s0ixecwake (dropped), S0ixStandby.kext (labrouss 0.5.4), S3/S4 sleep failure (no S3 firmware), SSDT-DEEPIDLE.aml (+2 more)

### Community 85 - "Sleep deadlock on Tiger Lake"
Cohesion: 0.25
Nodes (9): USB port map, Display Sleep workaround (pmset), AppleIntelFramebuffer slow ack, pmset parameters, Sleep deadlock on Tiger Lake, USB wake assertions (2.4G receiver, 58200), Deep Idle sleep (S0ixStandby), pmset display-sleep workaround (+1 more)

### Community 86 - "btpin.c"
Cohesion: 0.14
Nodes (8): BlueToolFixup/BTLEAdvFixup, bluetoothd, addChunk(), main(), matches(), parsePatterns(), scan(), x86Slice()

### Community 91 - "redirect.sh"
Cohesion: 0.67
Nodes (3): inside(), redirect.sh script, TEMPORAL

### Community 92 - "adapter.sh"
Cohesion: 0.54
Nodes (7): asuser(), finish(), place(), putback(), adapter.sh script, check(), sha()

### Community 95 - "WexM4Encoder"
Cohesion: 0.15
Nodes (16): WexM4Encoder, -barrierAfterEncoderStagesbeforeEncoderStagesvisibilityOptions, -barrierAfterQueueStagesbeforeStagesvisibilityOptions, -barrierAfterStagesbeforeQueueStagesvisibilityOptions, -copyFromTensorsourceOriginsourceDimensionstoTensordestinationOrigindestinationDimensions, -dispatchThreadgroupsthreadsPerThreadgroup, -dispatchThreadgroupsWithIndirectBufferthreadsPerThreadgroup, -executeCommandsInBufferwithRange (+8 more)

### Community 96 - "after.sh"
Cohesion: 0.83
Nodes (3): load(), say(), after.sh script

### Community 97 - "builtins_ref.h"
Cohesion: 0.18
Nodes (10): half(), main(), want(), ref_from_rgb9e5(), ref_from_small(), ref_input(), ref_rg11b10(), ref_rgb9e5() (+2 more)

### Community 98 - "WexM4ViewPool"
Cohesion: 0.25
Nodes (10): WexM4ViewPool, -baseResourceID, -copyResourceViewsFromPoolsourceRangedestinationIndex, -device, -label, -putat, -resourceViewCount, -setTextureViewatIndex (+2 more)

### Community 100 - "av1dec.c"
Cohesion: 0.06
Nodes (66): address(), av1dec_decode(), av1dec_nv12(), av1dec_start(), av1dec_stop(), check(), decode(), die() (+58 more)

### Community 101 - "ca.sh"
Cohesion: 0.83
Nodes (3): key(), request(), ca.sh script

### Community 103 - "driver.sh"
Cohesion: 0.83
Nodes (3): lv(), driver.sh script, swap_back()

### Community 111 - "vttest.c"
Cohesion: 0.26
Nodes (5): die(), got(), main(), open_stream(), step()

### Community 115 - "tables.py"
Cohesion: 0.13
Nodes (15): as_buffers(), emulate(), call(), emulate_visible(), call(), fits_call(), function_id(), one_copy_of_each_constant() (+7 more)

### Community 119 - "cpuclock.c"
Cohesion: 0.14
Nodes (6): powermetrics, now(), run(), cpulimit_probe.sh script, main(), now()

### Community 120 - "WexM4Pipeline"
Cohesion: 0.14
Nodes (19): WexM4Binary, -functionType, -name, -newRenderPipelineStateWithDescriptordynamicLinkingDescriptorcompilerTaskOptionserror, -dealloc, WexM4Pipeline, -forDepthstencil, -forwardingTargetForSelector (+11 more)

### Community 121 - "subprocess"
Cohesion: 0.16
Nodes (11): S0ixStandby PMC page, S0ixStandby kext, sleep_power_test.py, dw(), ltr_text(), main(), page(), show() (+3 more)

### Community 123 - "WexTensor"
Cohesion: 0.15
Nodes (16): WexTensor, -allocatedSize, -bufferOffset, -copystridesoriginextentsin, -cpuCacheMode, -dataType, -device, -dimensions (+8 more)

### Community 124 - "WexTable"
Cohesion: 0.18
Nodes (10): WexHandle, WexTable, -gpuResourceID, -putat, -setBufferoffsetatIndex, -setBuffersoffsetswithRange, -setFunctionatIndex, -setFunctionswithRange (+2 more)

### Community 125 - "vp9/driver.sh"
Cohesion: 0.60
Nodes (5): installed(), loads(), root(), driver.sh script, switch()

### Community 126 - "raplprobe.py"
Cohesion: 0.38
Nodes (8): bits(), decode(), ec(), ecline(), main(), read_blob(), row(), val()

### Community 127 - "gencmds.py"
Cohesion: 0.47
Nodes (3): clean(), fields(), load()

### Community 129 - "Metal"
Cohesion: 0.25
Nodes (3): Foundation, Metal, pct()

### Community 130 - "vtencode_verify.swift"
Cohesion: 0.57
Nodes (4): expectedLuma(), fill(), gradient(), measure()

### Community 131 - "-compute"
Cohesion: 0.21
Nodes (25): -buildAccelerationStructuredescriptorscratchBuffer, -copyAccelerationStructuretoAccelerationStructure, -copyAndCompactAccelerationStructuretoAccelerationStructure, -endEncoding, -executeCommandsInBufferindirectBuffer, -refitAccelerationStructuredescriptordestinationscratchBuffer, -refitAccelerationStructuredescriptordestinationscratchBufferoptions, -waitForFencebeforeEncoderStages (+17 more)

### Community 132 - "WexMLBinding"
Cohesion: 0.18
Nodes (10): WexMLBinding, -access, -dimensions, -index, -indexType, -isArgument, -isUsed, -name (+2 more)

### Community 133 - "CoreVideo"
Cohesion: 0.33
Nodes (4): CoreGraphics, CoreVideo, ms(), pct()

### Community 134 - "shimhook.c"
Cohesion: 0.28
Nodes (3): beside(), hook(), load()

### Community 135 - "hang_kill.swift"
Cohesion: 0.15
Nodes (7): AppKit, AVFoundation, reportNames(), spawn(), temperature(), pct(), QuartzCore

### Community 136 - "vis.metal"
Cohesion: 0.18
Nodes (5): Edit, Op, Params, k, vis()

### Community 137 - "vtencode_check.swift"
Cohesion: 0.18
Nodes (8): CoreMedia, WEXRaplProbe property, WhateverXe kext, PostInstall/Tools, -wexnohwdecode, check(), wexcapture.sh script, VideoToolbox

### Community 138 - "WexM4Buffer"
Cohesion: 0.13
Nodes (22): -initOn, WexM4Buffer, -beginCommandBufferWithAllocator, -beginCommandBufferWithAllocatoroptions, -computeCommandEncoder, -device, -initOn, -machineLearningCommandEncoder (+14 more)

### Community 139 - "WexM4Compiler"
Cohesion: 0.14
Nodes (25): WexM4Compiler, -device, -finished, -initOndescriptor, -label, -newBinaryFunctionWithDescriptorcompilerTaskOptionscompletionHandler, -newBinaryFunctionWithDescriptorcompilerTaskOptionserror, -newComputePipelineStateWithDescriptorcompilerTaskOptionscompletionHandler (+17 more)

### Community 140 - "Args"
Cohesion: 0.18
Nodes (10): Args, bias, first, in, more, flip(), k(), Op (+2 more)

### Community 141 - "vtbgra.c"
Cohesion: 0.17
Nodes (7): ControlCenter, airplayfix.sh script, install_airplayfix.sh script, uninstall_airplayfix.sh script, my_create(), my_cwo(), patched()

### Community 142 - "Boot-args table"
Cohesion: 0.32
Nodes (8): Boot-args table, Camera / video call GPU reset storm, -wexgvanoassert, VA driver crash +0x1336f3 (GVA pixel transfer), -wexleakfix / TGL POSH leak fix, -wexnoccs, -wexnoposh, -wexteardownfix

### Community 143 - "Who"
Cohesion: 0.25
Nodes (8): Share, share(), mine, of, Who, lane, simdgroup, width

### Community 144 - "searched"
Cohesion: 0.21
Nodes (3): answer(), property(), searched()

### Community 145 - "mtlleak_check.swift"
Cohesion: 0.13
Nodes (16): Darwin, boot-args -wexxferfix -wexvafix -wexleakfix, WhateverXe Graphics 0.4.4, WhateverXe issue 47 (Metal command buffer leak), WindowServer memory leak (Metal POSH buffer), alert(), append(), sample() (+8 more)

### Community 146 - "hang_repro.swift"
Cohesion: 0.39
Nodes (6): churnLoad(), finish(), presentLoad(), running(), smallLoad(), temperature()

### Community 147 - "String"
Cohesion: 0.21
Nodes (4): log(), stop(), victim(), stop()

### Community 148 - "WexM4Heap"
Cohesion: 0.38
Nodes (6): WexM4Heap, -count, -initWith, -invalidateCounterRange, -resolveCounterRange, -type

### Community 149 - "regprobe.c"
Cohesion: 0.24
Nodes (7): decode(), factory(), finalize(), invalidate(), main(), session(), start()

### Community 151 - "mkmodel.py"
Cohesion: 0.22
Nodes (25): act(), big(), cmp(), conv(), deconv(), edge(), feature(), i() (+17 more)

### Community 152 - "mkquant.py"
Cohesion: 0.11
Nodes (5): case(), case(), p(), prog(), q()

### Community 153 - "Way"
Cohesion: 0.25
Nodes (7): Way, based, compute, draws, drawsMath, full, instanced

### Community 154 - "WexM4Residency"
Cohesion: 0.16
Nodes (13): WexM4Residency, -addAllocation, -addAllocationscount, -allAllocations, -allocatedSize, -allocationCount, -containsAllocation, -device (+5 more)

### Community 155 - "How"
Cohesion: 0.29
Nodes (6): How, ARRAYS, GROUPS, INDIRECT, MIXED, THREADS

### Community 158 - "NSObject"
Cohesion: 0.12
Nodes (12): NSObject, -initWithLibrarybinaryDatadeviceerror, WexM4Cuts, WexM4Task, -compiler, -status, WexMLLibrary, -device (+4 more)

### Community 160 - "rec.metal"
Cohesion: 0.38
Nodes (6): fact(), fib(), k(), Op, ping(), pong()

### Community 162 - "WexM4Archive"
Cohesion: 0.29
Nodes (6): WexM4Archive, -newBinaryFunctionWithDescriptorerror, -newComputePipelineStateWithDescriptordynamicLinkingDescriptorerror, -newComputePipelineStateWithDescriptorerror, -newRenderPipelineStateWithDescriptordynamicLinkingDescriptorerror, -newRenderPipelineStateWithDescriptorerror

### Community 163 - "WexM4Table"
Cohesion: 0.24
Nodes (9): WexM4Table, -device, -initOndescriptor, -label, -setAddressatIndex, -setAddressattributeStrideatIndex, -setResourceatBufferIndex, -setSamplerStateatIndex (+1 more)

### Community 165 - "WexM4Allocator"
Cohesion: 0.29
Nodes (6): WexM4Allocator, -allocatedSize, -device, -initOnlabel, -label, -reset

### Community 168 - "quadcheck.swift"
Cohesion: 0.25
Nodes (3): decodeOnce(), pipeline(), texture()

### Community 173 - "WexM4ML"
Cohesion: 0.12
Nodes (16): WexM4ML, -barrierAfterEncoderStagesbeforeEncoderStagesvisibilityOptions, -barrierAfterQueueStagesbeforeStagesvisibilityOptions, -barrierAfterStagesbeforeQueueStagesvisibilityOptions, -dispatchNetworkWithIntermediatesHeap, -setArgumentTable, -setPipelineState, -updateFenceafterEncoderStages (+8 more)

### Community 175 - "Mirra (iPhone Mirroring tool)"
Cohesion: 0.40
Nodes (5): amfi_get_out_of_my_way=0x1, amfi_get_out_of_my_way=0x1, Mirra (iPhone Mirroring tool), airplayfix tool (AirPlay mirroring black fix), iPhone Mirroring via Mirra

### Community 176 - "Iris Xe Tiger Lake graphics patch"
Cohesion: 0.40
Nodes (5): AppleIntelTGLCompat, Iris Xe Tiger Lake graphics patch, Graphics boot-args, WhateverXe v0.6.1 tailored, wrapTGLRecovery

### Community 179 - "WexM4Feedback"
Cohesion: 0.40
Nodes (4): WexM4Feedback, -error, -GPUEndTime, -GPUStartTime

### Community 181 - "-popDebugGroup"
Cohesion: 1.00
Nodes (4): -popDebugGroup, -popDebugGroup, -popDebugGroup, -popDebugGroup

### Community 183 - "-insertDebugSignpost"
Cohesion: 1.00
Nodes (3): -insertDebugSignpost, -insertDebugSignpost, -insertDebugSignpost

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
- **288 isolated node(s):** `-barrierAfterEncoderStagesbeforeEncoderStagesvisibilityOptions`, `-barrierAfterQueueStagesbeforeStagesvisibilityOptions`, `-barrierAfterStagesbeforeQueueStagesvisibilityOptions`, `-setArgumentTableatStages`, `-setColorAttachmentMap` (+283 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 641 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)
- **91 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `half()` connect `builtins_ref.h` to `uint`?**
  _High betweenness centrality (0.200) - this node is a cross-community bridge._
- **What connects `-barrierAfterEncoderStagesbeforeEncoderStagesvisibilityOptions`, `-barrierAfterQueueStagesbeforeStagesvisibilityOptions`, `-barrierAfterStagesbeforeQueueStagesvisibilityOptions` to the rest of the system?**
  _288 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `CPU Power Limit (PL1/ECDPTF)` be split into smaller, more focused modules?**
  _Cohesion score 0.07862903225806452 - nodes in this community are weakly interconnected._
- **Why does `k1()` connect `uint` to `builtins_ref.h`?**
  _High betweenness centrality (0.099) - this node is a cross-community bridge._
- **Should `subprocess` be split into smaller, more focused modules?**
  _Cohesion score 0.12 - nodes in this community are weakly interconnected._

### Low-confidence Hints
_AMBIGUOUS edges — the extractor was unsure. Verify before acting on these._

- **What is the exact relationship between `psi_extract.py` and `xmm_psi.py`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._
- **What is the exact relationship between `PerfLimitProbe (rolled back)` and `CPU PL1 power throttle`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._