// Run the graph inside a .mtlpackage on the CPU. MPSGraph only loads the file and prints it
// (debugDescription, MLIR text); nothing here touches the GPU.
// ponytail: float32, matmul without transpose and relu; anything else is refused by name.
// Large constants have not been looked at: real models carry weights, this test model does not.
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>

typedef struct { int rows, cols; NSMutableData *data; } Matrix;

static NSArray<NSArray<NSString *> *> *matches(NSString *pattern, NSString *text) {
    NSMutableArray *all = [NSMutableArray array];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    for (NSTextCheckingResult *m in [re matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSMutableArray *groups = [NSMutableArray array];
        for (NSUInteger i = 0; i < m.numberOfRanges; i++)
            [groups addObject:[m rangeAtIndex:i].location == NSNotFound ? @"" : [text substringWithRange:[m rangeAtIndex:i]]];
        [all addObject:groups];
    }
    return all;
}

// inputs: name -> float32 NSData in row order. Returns the returned value, or nil with *why set.
static NSData *runGraph(NSURL *package, NSDictionary<NSString *, NSData *> *inputs, NSString **why) {
    NSURL *graph = [package URLByAppendingPathComponent:@"library.mpsgraphpackage"];
    NSString *text = [[[MPSGraphExecutable alloc] initWithMPSGraphPackageAtURL:graph compilationDescriptor:nil] debugDescription];
    if (!text) { *why = @"package did not load"; return nil; }
    text = [text stringByReplacingOccurrencesOfString:@" loc\\([^)]*\\)" withString:@""
                                             options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];

    NSMutableDictionary<NSString *, NSValue *> *shape = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSData *> *value = [NSMutableDictionary dictionary];
    for (NSArray *a in matches(@"(%arg\\d+): tensor<(\\d+)x(\\d+)xf32> \\{mps\\.arg\\d+ = \"([^\"]+)\"\\}", text)) {
        NSData *d = inputs[a[4]];
        if (d.length != 4u * [a[2] intValue] * [a[3] intValue]) { *why = [@"missing or wrong size input " stringByAppendingString:a[4]]; return nil; }
        value[a[1]] = d;
        shape[a[1]] = [NSValue valueWithSize:NSMakeSize([a[2] intValue], [a[3] intValue])];
    }

    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSArray *ret = matches(@"^\\s*return (%\\w+) ", line).firstObject;
        if (ret) return value[ret[1]];
        NSArray *op = matches(@"^\\s*(%\\w+) = \"?([\\w.]+)\"?\\(([^)]*)\\)(.*)-> tensor<(\\d+)x(\\d+)xf32>", line).firstObject;
        if (!op) {
            if ([line containsString:@"func.func"]) continue;
            if ([line containsString:@" = "] && [line containsString:@"%"]) { *why = [@"cannot read: " stringByAppendingString:line]; return nil; }
            continue;
        }
        NSArray *args = [op[3] componentsSeparatedByString:@", "];
        int rows = [op[5] intValue], cols = [op[6] intValue];
        NSMutableData *out = [NSMutableData dataWithLength:4u * rows * cols];
        float *o = out.mutableBytes;
        for (NSString *a in args)
            if (!value[a]) { *why = [@"unknown value " stringByAppendingString:a]; return nil; }
        const float *x = value[args[0]].bytes;
        if ([op[2] isEqual:@"mps.relu"]) {
            for (int i = 0; i < rows * cols; i++) o[i] = MAX(x[i], 0);
        } else if ([op[2] isEqual:@"mps.matmul"] && args.count == 2 && ![op[4] containsString:@"= true"]) {
            int inner = shape[args[0]].sizeValue.height;
            const float *w = value[args[1]].bytes;
            for (int r = 0; r < rows; r++)
                for (int c = 0; c < cols; c++)
                    for (int k = 0; k < inner; k++) o[r * cols + c] += x[r * inner + k] * w[k * cols + c];
        } else {
            *why = [@"unsupported op " stringByAppendingString:op[2]];
            return nil;
        }
        value[op[1]] = out;
        shape[op[1]] = [NSValue valueWithSize:NSMakeSize(rows, cols)];
    }
    *why = @"no return";
    return nil;
}
