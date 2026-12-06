import Metal
setbuf(stdout, nil)
let d = MTLCreateSystemDefaultDevice()!
let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
do {
    let lib = try d.makeLibrary(data: bytes.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData)
    print("library loaded:", lib.functionNames)
    let p = try d.makeComputePipelineState(function: lib.makeFunction(name: "k")!)
    print("PIPELINE CREATED  maxThreads", p.maxTotalThreadsPerThreadgroup, "simdWidth", p.threadExecutionWidth, "staticTGmem", p.staticThreadgroupMemoryLength)
    exit(0)   // releasing the object is tested separately
} catch { print("error:", (error as NSError).localizedDescription.prefix(200)) }
