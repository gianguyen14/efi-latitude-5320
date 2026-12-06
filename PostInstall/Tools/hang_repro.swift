// hang_repro.swift: try to provoke the Iris Xe GPU hang on demand. It may freeze the machine: save work first.
//   swiftc -O hang_repro.swift -o ~/gpu-tools/hang_repro && ~/gpu-tools/hang_repro [seconds, default 180]
// Three loads at once, modelled on what was present at earlier hangs (not a known reproducer):
//   present  - blended full-window draws presented at display rate (scanline waits)
//   small    - chains of tiny blit + compute buffers alternating two targets, ordered across two queues by events
//   churn    - short-lived command queues and resources created and dropped (context setup / teardown)
// Stops at the first failed command buffer, if completions stall for 8 s, at 97 °C, or after the time limit.
import AppKit
import Metal
import QuartzCore

let seconds = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 180 : 180
guard let device = MTLCreateSystemDefaultDevice() else { fatalError("no Metal device") }

let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct V { float4 p [[position]]; float2 uv; };
vertex V vs(uint i [[vertex_id]], uint n [[instance_id]]) {
    float2 c = float2((i << 1) & 2, i & 2);
    return { float4(c * 2.0 - 1.0 + float2(n % 7) * 0.002, 0, 1), c };
}
fragment float4 fs(V v [[stage_in]]) {
    float a = 0;
    for (int k = 0; k < 12; k++) a += sin(v.uv.x * 37 + k) * cos(v.uv.y * 29 - k);
    return float4(fract(a), v.uv, 0.2);
}
kernel void cs(device uint *b [[buffer(0)]], uint i [[thread_position_in_grid]]) { b[i] = b[i] * 3 + i; }
"""

let library = try! device.makeLibrary(source: shaderSource, options: nil)
let compute = try! device.makeComputePipelineState(function: library.makeFunction(name: "cs")!)
let renderDescriptor = MTLRenderPipelineDescriptor()
renderDescriptor.vertexFunction = library.makeFunction(name: "vs")
renderDescriptor.fragmentFunction = library.makeFunction(name: "fs")
let color = renderDescriptor.colorAttachments[0]!
color.pixelFormat = .bgra8Unorm
color.isBlendingEnabled = true
color.sourceRGBBlendFactor = .sourceAlpha
color.destinationRGBBlendFactor = .oneMinusSourceAlpha
let render = try! device.makeRenderPipelineState(descriptor: renderDescriptor)

let lock = NSLock()
var completed = 0
var failure: String?
let start = Date()

func finish(_ cb: MTLCommandBuffer, _ load: String) {
    cb.addCompletedHandler { done in
        lock.lock()
        completed += 1
        if let error = done.error, failure == nil { failure = "\(load): \(error.localizedDescription)" }
        lock.unlock()
    }
}
func running() -> Bool {
    lock.lock(); defer { lock.unlock() }
    return failure == nil && Date().timeIntervalSince(start) < seconds
}

func presentLoad(_ layer: CAMetalLayer) {
    let queue = device.makeCommandQueue()!
    while running() {
        autoreleasepool {
            guard let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let encoder = cb.makeRenderCommandEncoder(descriptor: pass)!
            encoder.setRenderPipelineState(render)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3, instanceCount: 6)
            encoder.endEncoding()
            cb.present(drawable)
            finish(cb, "present")
            cb.commit()
        }
    }
}

func smallLoad() {
    let a = device.makeCommandQueue()!, b = device.makeCommandQueue()!
    let event = device.makeEvent()!
    let buffers = (0..<2).map { _ in device.makeBuffer(length: 64 * 1024, options: .storageModePrivate)! }
    let inFlight = DispatchSemaphore(value: 16)
    var value: UInt64 = 0
    while running() {
        autoreleasepool {
            inFlight.wait()
            let first = a.makeCommandBuffer()!, second = b.makeCommandBuffer()!
            value += 1
            let blit = first.makeBlitCommandEncoder()!
            blit.fill(buffer: buffers[Int(value & 1)], range: 0..<4096, value: UInt8(value & 255))
            blit.endEncoding()
            first.encodeSignalEvent(event, value: value)
            second.encodeWaitForEvent(event, value: value)
            let encoder = second.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(compute)
            encoder.setBuffer(buffers[Int(value & 1)], offset: 0, index: 0)
            encoder.dispatchThreads(MTLSize(width: 1024, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
            encoder.endEncoding()
            finish(first, "small-blit")
            finish(second, "small-compute")
            second.addCompletedHandler { _ in inFlight.signal() }
            first.commit()
            second.commit()
        }
    }
}

func churnLoad() {
    while running() {
        autoreleasepool {
            let queue = device.makeCommandQueue()!
            let buffer = device.makeBuffer(length: 1 << 20, options: .storageModeShared)!
            let cb = queue.makeCommandBuffer()!
            let encoder = cb.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(compute)
            encoder.setBuffer(buffer, offset: 0, index: 0)
            encoder.dispatchThreads(MTLSize(width: 1 << 18, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            encoder.endEncoding()
            finish(cb, "churn")
            cb.commit()
            // The queue is dropped while its work may still be running.
        }
        usleep(20_000)
    }
}

func temperature() -> Double? {
    let tool = NSHomeDirectory() + "/Library/Application Support/freezewatch/smcsensors"
    guard FileManager.default.isExecutableFile(atPath: tool) else { return nil }
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.standardOutput = pipe
    guard (try? process.run()) != nil else { return nil }
    let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard let range = text.range(of: "TC0P(sp78)=") else { return nil }
    return Double(text[range.upperBound...].prefix { $0.isNumber || $0 == "." })
}

func stop(_ why: String, _ code: Int32) -> Never {
    let stamp = DateFormatter()
    stamp.dateFormat = "HH:mm:ss"
    print("\(stamp.string(from: Date())) \(why) after \(Int(Date().timeIntervalSince(start))) s, \(completed) buffers")
    fflush(stdout)
    exit(code)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 600),
                      styleMask: [.titled], backing: .buffered, defer: false)
window.title = "hang_repro (Ctrl+C in Terminal to stop)"
let layer = CAMetalLayer()
layer.device = device
layer.pixelFormat = .bgra8Unorm
layer.drawableSize = CGSize(width: 1800, height: 1200)
window.contentView!.wantsLayer = true
window.contentView!.layer = layer
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

Thread.detachNewThread { presentLoad(layer) }
Thread.detachNewThread { smallLoad() }
Thread.detachNewThread { churnLoad() }

Thread.detachNewThread {
    var last = 0, stalled = 0, tick = 0
    while true {
        sleep(1)
        tick += 1
        lock.lock(); let now = completed, error = failure; lock.unlock()
        if let error = error { stop("GPU ERROR (\(error))", 2) }
        stalled = now == last ? stalled + 1 : 0
        if stalled >= 8 { stop("STALL: no completion for 8 s", 3) }
        let temp = temperature()
        if let t = temp, t >= 97 { stop("stopped: \(Int(t)) °C", 4) }
        if tick % 10 == 0 { print("t=\(tick)s buffers/s=\(now - last) temp=\(temp.map { String(Int($0)) } ?? "?")"); fflush(stdout) }
        last = now
        if Date().timeIntervalSince(start) >= seconds { stop("finished, no error", 0) }
    }
}

app.run()
