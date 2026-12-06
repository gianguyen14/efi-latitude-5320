// Does freshly drawn GPU content come out right? Fills a 64x64 grid of cells, each with its own colour, into an
// offscreen target in several ways and compares all pixels with what the CPU expects. The ways differ in which
// parts of the GPU they use, so the ones that fail point at the broken part.
// Build: swiftc -O quadcheck.swift -o ~/gpu-tools/quadcheck      Run: quadcheck [rounds]
import Metal

let source = """
#include <metal_stdlib>
using namespace metal;
struct V { float4 p [[position]]; uint cell [[flat]]; };
static V corner(uint i, uint cell) {
    float2 c = float2(cell % 64, cell / 64) + float2(i & 1, i >> 1);
    return {float4(c.x / 32 - 1, 1 - c.y / 32, 0, 1), cell};
}
static float4 colour(uint n) { return unpack_unorm4x8_to_float(0xff000000u | ((n * 2654435761u) & 0x00ffffffu)); }
vertex V vs(uint i [[vertex_id]], constant uint &cell [[buffer(0)]]) { return corner(i, cell); }
vertex V vsInstance(uint i [[vertex_id]], uint cell [[instance_id]]) { return corner(i, cell); }
vertex V vsFull(uint i [[vertex_id]]) { return {float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1), 0}; }
fragment float4 fsTexture(V v [[stage_in]], texture2d<float> t [[texture(0)]]) {
    return t.read(uint2(v.cell % 64, v.cell / 64));
}
fragment float4 fsMath(V v [[stage_in]]) { return colour(v.cell); }
fragment float4 fsPosition(V v [[stage_in]]) { uint2 c = uint2(v.p.xy) / 16; return colour(c.y * 64 + c.x); }
kernel void fill(texture2d<float, access::write> t [[texture(0)]], uint2 p [[thread_position_in_grid]]) {
    uint2 c = p / 16;
    t.write(colour(c.y * 64 + c.x), p);
}
"""

let side = 1024, cell = 16
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
let library = try device.makeLibrary(source: source, options: nil)
func pipeline(_ v: String, _ f: String) throws -> MTLRenderPipelineState {
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = library.makeFunction(name: v)
    d.fragmentFunction = library.makeFunction(name: f)
    d.colorAttachments[0].pixelFormat = .rgba8Unorm
    return try device.makeRenderPipelineState(descriptor: d)
}
enum Way: String, CaseIterable {
    case draws = "4096 draws, textured"
    case drawsMath = "4096 draws, no texture"
    case based = "4096 draws, nothing set between them"
    case instanced = "1 instanced draw, no texture"
    case full = "1 full screen triangle"
    case compute = "compute, no 3D pipeline"
}
let states: [Way: MTLRenderPipelineState] = [.draws: try pipeline("vs", "fsTexture"), .drawsMath: try pipeline("vs", "fsMath"),
    .based: try pipeline("vsInstance", "fsMath"), .instanced: try pipeline("vsInstance", "fsMath"), .full: try pipeline("vsFull", "fsPosition")]
let kernel = try device.makeComputePipelineState(function: library.makeFunction(name: "fill")!)

func texture(_ n: Int, _ usage: MTLTextureUsage) -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: false)
    d.usage = usage
    d.storageMode = .managed
    return device.makeTexture(descriptor: d)!
}
let colours: [UInt32] = (0..<4096).map { 0xff00_0000 | (UInt32($0) &* 2654435761) & 0x00ff_ffff }
let palette = texture(64, .shaderRead)
palette.replace(region: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0, withBytes: colours, bytesPerRow: 256)
let target = texture(side, [.renderTarget, .shaderWrite])
let palettes = Set(colours)

let rounds = CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1]) ?? 50 : 50
var pixels = [UInt32](repeating: 0, count: side * side)
let zeros = pixels
var failed = false
print(device.name)
for way in Way.allCases {
    var badRounds = 0, cleared = 0, otherCell = 0, garbage = 0, wholeCells = 0, partCells = 0
    var example = ""
    for _ in 0..<rounds {
        target.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, withBytes: zeros, bytesPerRow: side * 4)
        let commands = queue.makeCommandBuffer()!
        if way == .compute {
            let e = commands.makeComputeCommandEncoder()!
            e.setComputePipelineState(kernel)
            e.setTexture(target, index: 0)
            e.dispatchThreads(MTLSizeMake(side, side, 1), threadsPerThreadgroup: MTLSizeMake(8, 8, 1))
            e.endEncoding()
        } else {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            pass.colorAttachments[0].storeAction = .store
            let e = commands.makeRenderCommandEncoder(descriptor: pass)!
            e.setRenderPipelineState(states[way]!)
            if way == .draws { e.setFragmentTexture(palette, index: 0) }
            if way == .draws || way == .drawsMath {
                for n in 0..<4096 {
                    var c = UInt32(n)
                    e.setVertexBytes(&c, length: 4, index: 0)
                    e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
            } else if way == .based {
                for n in 0..<4096 { e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1, baseInstance: n) }
            } else if way == .instanced {
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 4096)
            } else {
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            e.endEncoding()
        }
        let blit = commands.makeBlitCommandEncoder()!
        blit.synchronize(resource: target)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if commands.status != .completed { print("\(way.rawValue): command buffer failed: \(String(describing: commands.error))"); exit(2) }
        target.getBytes(&pixels, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        var inCell = [Int](repeating: 0, count: 4096)
        var wrong = 0
        for y in 0..<side {
            for x in 0..<side {
                let n = (y / cell) * 64 + x / cell, got = pixels[y * side + x]
                if got == colours[n] { continue }
                wrong += 1
                inCell[n] += 1
                if got == 0 { cleared += 1 } else if palettes.contains(got) { otherCell += 1 } else { garbage += 1 }
            }
        }
        if wrong == 0 { continue }
        badRounds += 1
        wholeCells += inCell.filter { $0 == cell * cell }.count
        partCells += inCell.filter { $0 > 0 && $0 < cell * cell }.count
        if example.isEmpty, let n = inCell.indices.first(where: { inCell[$0] > 0 && inCell[$0] < cell * cell }) ?? inCell.indices.first(where: { inCell[$0] > 0 }) {
            example = "  first damaged cell \(n % 64),\(n / 64) (. right, 0 never written, c other cell's colour, ? other):\n"
            for y in 0..<cell {
                example += "    "
                for x in 0..<cell {
                    let got = pixels[(n / 64 * cell + y) * side + n % 64 * cell + x]
                    example += got == colours[n] ? "." : got == 0 ? "0" : palettes.contains(got) ? "c" : "?"
                }
                example += "\n"
            }
        }
    }
    print("\(way.rawValue): \(badRounds) of \(rounds) rounds wrong; pixels never written \(cleared), other cell's colour \(otherCell), other \(garbage); cells wholly wrong \(wholeCells), partly \(partCells)")
    if !example.isEmpty { print(example, terminator: "") }
    failed = failed || badRounds > 0
}
exit(failed ? 1 : 0)
