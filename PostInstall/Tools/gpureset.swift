// Makes the GPU reset once, on purpose: one compute thread that spins until the driver gives up on it. The loop is
// bounded, so it also ends on its own if no reset comes. Save your work first.
// Build: swiftc -O gpureset.swift -o ~/gpu-tools/gpureset
import Metal

let source = """
#include <metal_stdlib>
using namespace metal;
kernel void spin(device atomic_uint *go [[buffer(0)]], device uint *out [[buffer(1)]]) {
    uint n = 0;
    for (uint i = 0; i < 0xffffffffu && atomic_load_explicit(go, memory_order_relaxed) == 0; i++) n += i;
    *out = n;
}
"""
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
let library = try device.makeLibrary(source: source, options: nil)
let state = try device.makeComputePipelineState(function: library.makeFunction(name: "spin")!)
let go = device.makeBuffer(length: 4, options: .storageModeShared)!
let out = device.makeBuffer(length: 4, options: .storageModeShared)!
let commands = queue.makeCommandBuffer()!
let e = commands.makeComputeCommandEncoder()!
e.setComputePipelineState(state)
e.setBuffer(go, offset: 0, index: 0)
e.setBuffer(out, offset: 0, index: 1)
e.dispatchThreads(MTLSizeMake(1, 1, 1), threadsPerThreadgroup: MTLSizeMake(1, 1, 1))
e.endEncoding()
let start = Date()
commands.commit()
commands.waitUntilCompleted()
print(String(format: "ended after %.1f s: %@", Date().timeIntervalSince(start),
             commands.status == .completed ? "completed, NO reset" : "failed as intended (\(commands.error!.localizedDescription))"))
exit(commands.status == .completed ? 1 : 0)
