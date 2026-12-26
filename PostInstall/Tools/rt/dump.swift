import Metal
import Foundation
let d = MTLCreateSystemDefaultDevice()!
let lib = try d.makeLibrary(source: String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8), options: nil) as! NSObject
let s = NSSelectorFromString("libraryDataContents")
if lib.responds(to: s), let r = lib.perform(s)?.takeUnretainedValue() as? Data { try r.write(to: URL(fileURLWithPath: CommandLine.arguments[2])); print("bytes", r.count) } else { print("no data") }
