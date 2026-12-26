// hang_kill.swift: try to provoke the Iris Xe GPU hang by killing processes that have GPU work in flight.
// IT CAN FREEZE THE MACHINE: save everything first. Idea from the load described in WhateverXe issue #239.
//   swiftc -O hang_kill.swift -o ~/gpu-tools/hang_kill
//   ~/gpu-tools/hang_kill [minutes, default 25] [decode|metal, default decode]
//   ~/gpu-tools/hang_kill probe          (makes the test clip and checks hardware decode; harmless)
// Parent: draws in a window and every 1-2 s kill -9s one of 5 children, then starts a new one.
// Children: decode an H.264 clip (mode decode) and keep Metal compute work queued.
// Stops at the first new .gpuRestart report, a stall of 8 s, 98 °C for 30 s or the time limit. Ctrl+C stops it.
// Log (flushed at once, survives a freeze): ~/gpu-snapshots/hang_kill.log
import AppKit
import AVFoundation
import Metal
import QuartzCore
import VideoToolbox

let args = CommandLine.arguments
let home = NSHomeDirectory()
let clip = URL(fileURLWithPath: home + "/gpu-tools/hang_kill_clip.mov")
let reports = "/Library/Logs/DiagnosticReports"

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
kernel void cs(device uint *b [[buffer(0)]], uint i [[thread_position_in_grid]]) {
    uint x = b[i];
    for (int k = 0; k < 64; k++) x = x * 1664525u + i;
    b[i] = x;
}
"""

func makeClip() {
    if FileManager.default.fileExists(atPath: clip.path) { return }
    try! FileManager.default.createDirectory(at: clip.deletingLastPathComponent(), withIntermediateDirectories: true)
    let partial = clip.appendingPathExtension("part.mov")
    try? FileManager.default.removeItem(at: partial)
    let writer = try! AVAssetWriter(outputURL: partial, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080])
    writer.add(input)
    guard writer.startWriting() else { fatalError("cannot write clip: \(String(describing: writer.error))") }
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<150 {
        while !input.isReadyForMoreMediaData { usleep(2000) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        let pb = buffer!
        CVPixelBufferLockBaseAddress(pb, [])
        let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt32.self)
        let stride = CVPixelBufferGetBytesPerRow(pb) / 4
        var seed = UInt32(frame) &* 2654435761
        for y in 0..<1080 {
            for x in 0..<1920 {
                if x % 8 == 0 { seed = seed &* 1664525 &+ 1013904223 }
                base[y * stride + x] = 0xff000000 | (seed >> 8)
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        adaptor.append(pb, withPresentationTime: CMTime(value: Int64(frame), timescale: 30))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else { fatalError("clip failed: \(String(describing: writer.error))") }
    try! FileManager.default.moveItem(at: partial, to: clip)
}

/// Decodes the clip once with a decoder that must be hardware. Returns frames decoded, or nil if refused.
func decodeOnce() -> Int? {
    let asset = AVURLAsset(url: clip)
    guard let track = asset.tracks(withMediaType: .video).first,
          let reader = try? AVAssetReader(asset: asset) else { return nil }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil) // compressed samples
    reader.add(output)
    guard reader.startReading() else { return nil }
    var session: VTDecompressionSession?
    var frames = 0
    while let sample = output.copyNextSampleBuffer() {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { continue }
        if session == nil {
            let spec = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
            let image = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                         kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: spec,
                imageBufferAttributes: image, outputCallback: nil, decompressionSessionOut: &session) == noErr else { return nil }
        }
        VTDecompressionSessionDecodeFrame(session!, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: nil) { status, _, image, _, _ in if status == noErr && image != nil { frames += 1 } }
    }
    if let s = session {
        VTDecompressionSessionWaitForAsynchronousFrames(s)
        VTDecompressionSessionInvalidate(s)
    }
    return frames
}

// MARK: child
func victim(_ mode: String) -> Never {
    let parent = getppid()
    let device = MTLCreateSystemDefaultDevice()!
    let library = try! device.makeLibrary(source: shaderSource, options: nil)
    let compute = try! device.makeComputePipelineState(function: library.makeFunction(name: "cs")!)
    if mode == "decode" {
        Thread.detachNewThread {
            while true { autoreleasepool { _ = decodeOnce() }; usleep(150_000) }
        }
    }
    let queue = device.makeCommandQueue()!
    let buffer = device.makeBuffer(length: 1 << 20, options: .storageModePrivate)!
    let inFlight = DispatchSemaphore(value: 4)
    while getppid() == parent { // exit if the parent is gone
        autoreleasepool {
            if inFlight.wait(timeout: .now() + 1) == .timedOut { return }
            let cb = queue.makeCommandBuffer()!
            let encoder = cb.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(compute)
            encoder.setBuffer(buffer, offset: 0, index: 0)
            encoder.dispatchThreads(MTLSize(width: 1 << 18, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            encoder.endEncoding()
            cb.addCompletedHandler { _ in inFlight.signal() }
            cb.commit()
        }
    }
    exit(0)
}

if args.count > 2 && args[1] == "victim" { victim(args[2]) }

makeClip()
let probed = decodeOnce()
print("clip: \(clip.path)")
print("hardware H.264 decode: \(probed.map { "yes, \($0) frames" } ?? "NOT available")")
if args.count > 1 && args[1] == "probe" { exit(probed == nil ? 1 : 0) }

let minutes = args.count > 1 ? Double(args[1]) ?? 25 : 25
let mode = args.count > 2 ? args[2] : "decode"
if mode != "decode" && mode != "metal" { print("mode must be decode or metal"); exit(1) }
if mode == "decode" && probed == nil { print("no hardware decode: use mode metal"); exit(1) }

// MARK: parent
let logPath = home + "/gpu-snapshots/hang_kill.log"
try? FileManager.default.createDirectory(atPath: home + "/gpu-snapshots", withIntermediateDirectories: true)
let logFile = open(logPath, O_WRONLY | O_APPEND | O_CREAT, 0o600)
let clock = DateFormatter()
clock.dateFormat = "dd/MM HH:mm:ss"
func log(_ text: String) {
    let line = "\(clock.string(from: Date())) \(text)\n"
    print(line, terminator: "")
    fflush(stdout)
    _ = line.withCString { write(logFile, $0, strlen($0)) }
    fsync(logFile)
}
func reportNames() -> Set<String> {
    Set(((try? FileManager.default.contentsOfDirectory(atPath: reports)) ?? []).filter { $0.hasSuffix(".gpuRestart") })
}
func temperature() -> Double? {
    let tool = home + "/Library/Application Support/freezewatch/smcsensors"
    guard FileManager.default.isExecutableFile(atPath: tool) else { return nil }
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.standardOutput = pipe
    guard (try? process.run()) != nil else { return nil }
    let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard let range = text.range(of: "TC0P(sp78)=") else { return nil }
    return Double(text[range.upperBound...].prefix { $0.isNumber || $0 == "." })
}

let lock = NSLock()
var children: [Process] = []
var kills = 0, presented = 0, stopping = false
let start = Date()
let before = reportNames()

func spawn() -> Process {
    let p = Process()
    p.executableURL = Bundle.main.executableURL
    p.arguments = ["victim", mode]
    p.standardOutput = FileHandle.nullDevice
    try! p.run()
    return p
}
func stop(_ why: String, _ code: Int32) -> Never {
    lock.lock()
    stopping = true
    for child in children where child.isRunning { kill(child.processIdentifier, SIGKILL) }
    lock.unlock()
    log("STOP: \(why) after \(Int(Date().timeIntervalSince(start))) s, \(kills) kills")
    exit(code)
}

let device = MTLCreateSystemDefaultDevice()!
let library = try! device.makeLibrary(source: shaderSource, options: nil)
let descriptor = MTLRenderPipelineDescriptor()
descriptor.vertexFunction = library.makeFunction(name: "vs")
descriptor.fragmentFunction = library.makeFunction(name: "fs")
let color = descriptor.colorAttachments[0]!
color.pixelFormat = .bgra8Unorm
color.isBlendingEnabled = true
color.sourceRGBBlendFactor = .sourceAlpha
color.destinationRGBBlendFactor = .oneMinusSourceAlpha
let render = try! device.makeRenderPipelineState(descriptor: descriptor)

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 640, height: 400),
                      styleMask: [.titled], backing: .buffered, defer: false)
window.title = "hang_kill (Ctrl+C in Terminal to stop)"
let layer = CAMetalLayer()
layer.device = device
layer.pixelFormat = .bgra8Unorm
layer.drawableSize = CGSize(width: 1280, height: 800)
window.contentView!.wantsLayer = true
window.contentView!.layer = layer
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

signal(SIGINT, SIG_IGN)
let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
interrupt.setEventHandler { stop("Ctrl+C", 0) }
interrupt.resume()

let flags = ProcessInfo.processInfo
var size = 0
sysctlbyname("kern.bootargs", nil, &size, nil, 0)
var raw = [CChar](repeating: 0, count: max(size, 1))
sysctlbyname("kern.bootargs", &raw, &size, nil, 0)
let tested = String(cString: raw).split(separator: " ")
    .filter { ["-wexhiz", "-wexpushconst", "-wexstatecache", "-wex-tgl-hold-render-wake"].contains(String($0)) }
log("START mode=\(mode) minutes=\(Int(minutes)) macOS \(flags.operatingSystemVersionString) flags: \(tested.joined(separator: " "))")

for _ in 0..<5 { // staggered: starting them all at once spikes the CPU to its thermal limit
    lock.lock(); children.append(spawn()); lock.unlock()
    usleep(1_500_000)
}

Thread.detachNewThread { // present load
    let queue = device.makeCommandQueue()!
    while true {
        autoreleasepool {
            guard let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { usleep(10_000); return }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let encoder = cb.makeRenderCommandEncoder(descriptor: pass)!
            encoder.setRenderPipelineState(render)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3, instanceCount: 6)
            encoder.endEncoding()
            cb.present(drawable)
            cb.addCompletedHandler { _ in lock.lock(); presented += 1; lock.unlock() }
            cb.commit()
            cb.waitUntilScheduled()
        }
    }
}

Thread.detachNewThread { // killer
    while true {
        usleep(UInt32.random(in: 1_000_000...2_000_000))
        lock.lock()
        if !stopping && !children.isEmpty {
            let i = Int.random(in: 0..<children.count)
            if children[i].isRunning { kill(children[i].processIdentifier, SIGKILL); kills += 1 }
            children[i] = spawn()
        }
        lock.unlock()
    }
}

Thread.detachNewThread { // watchdog
    var last = 0, stalled = 0, tick = 0, hot = 0
    while true {
        sleep(1)
        tick += 1
        lock.lock(); let now = presented; lock.unlock()
        let fresh = reportNames().subtracting(before)
        if !fresh.isEmpty { stop("GPU HANG: \(fresh.sorted().first!)", 2) }
        stalled = now == last ? stalled + 1 : 0
        if stalled >= 8 { stop("STALL: nothing drawn for 8 s", 3) }
        last = now
        let temp = temperature()
        // This laptop touches 100 °C on any burst and the CPU throttles itself; stop only if it stays there.
        hot = (temp ?? 0) >= 98 ? hot + 1 : 0
        if hot >= 30 { stop("too hot, 98 °C or more for 30 s", 4) }
        if tick % 15 == 0 { log("t=\(tick)s kills=\(kills) frames=\(now) temp=\(temp.map { String(Int($0)) } ?? "?")") }
        if Date().timeIntervalSince(start) >= minutes * 60 { stop("finished, no hang", 0) }
    }
}

app.run()
