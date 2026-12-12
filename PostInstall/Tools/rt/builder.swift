import Metal
import Foundation
setbuf(stdout, nil)
let d = MTLCreateSystemDefaultDevice()!
let lib = try d.makeLibrary(URL: URL(fileURLWithPath: "/System/Library/Frameworks/Metal.framework/Versions/A/Resources/" + CommandLine.arguments[1]))
let names = lib.functionNames.sorted()
print("functions:", names.count)
var res = [String: Int](); var sample = [String: String]()
for n in names.prefix(Int(CommandLine.arguments[2])!) {
    let f = lib.makeFunction(name: n)
    var key = "ok"
    FileHandle.standardError.write((n + "\n").data(using: .utf8)!)
    if let f = f {
        if f.functionType != .kernel { key = "not a kernel" }
        else { do {
            var g = f
            if !f.functionConstantsDictionary.isEmpty {
                let v = MTLFunctionConstantValues(); var zero = [UInt8](repeating: 0, count: 64)
                for c in f.functionConstantsDictionary.values { v.setConstantValue(&zero, type: c.type, index: c.index) }
                g = try lib.makeFunction(name: n, constantValues: v); key = "ok (constants=0)"
            }
            _ = try d.makeComputePipelineState(function: g) } catch { key = "ERR " + String((error as NSError).localizedDescription.prefix(70)) } }
    } else { key = "constants-only function" }
    if key.hasPrefix("ERR") { print("F", n, f.map { $0.functionConstantsDictionary.count } ?? 0) } else { print("P", n) }
    res[key, default: 0] += 1; if sample[key] == nil { sample[key] = n }
}
for (k, v) in res.sorted(by: { $0.value > $1.value }) { print(v, k, "| e.g.", sample[k]!.prefix(60)) }
