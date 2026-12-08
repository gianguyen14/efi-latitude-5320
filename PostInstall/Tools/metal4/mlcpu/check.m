// Run t.mlpackage with Core ML on the CPU only and compare with the same maths done here.
// This is the reference a GPU implementation will be checked against.
#import <CoreML/CoreML.h>
#import "graph.h"

static MLMultiArray *array(NSArray *shape, float (^value)(int)) {
    MLMultiArray *a = [[MLMultiArray alloc] initWithShape:shape dataType:MLMultiArrayDataTypeFloat32 error:nil];
    int rows = [shape[0] intValue], cols = [shape[1] intValue];
    for (int r = 0; r < rows; r++)
        for (int c = 0; c < cols; c++) a[@[@(r), @(c)]] = @(value(r * cols + c));
    return a;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSError *e = nil;
        NSURL *built = [MLModel compileModelAtURL:[NSURL fileURLWithPath:@(argv[1])] error:&e];
        MLModelConfiguration *config = [MLModelConfiguration new];
        config.computeUnits = MLComputeUnitsCPUOnly;
        MLModel *model = built ? [MLModel modelWithContentsOfURL:built configuration:config error:&e] : nil;
        if (!model) { printf("FAIL load: %s\n", e.localizedDescription.UTF8String); return 1; }

        MLMultiArray *x = array(@[@8, @16], ^float(int i) { return (i % 7) - 3; });
        MLMultiArray *w = array(@[@16, @4], ^float(int i) { return (i % 5) * 0.5f - 1; });
        id<MLFeatureProvider> in = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"x": x, @"w": w} error:&e];
        MLMultiArray *y = [[[model predictionFromFeatures:in error:&e] featureValueForName:@"out"] multiArrayValue];
        if (!y) { printf("FAIL run: %s\n", e.localizedDescription.UTF8String); return 1; }

        int bad = 0, clipped = 0;
        for (int r = 0; r < 8; r++)
            for (int c = 0; c < 4; c++) {
                float sum = 0;
                for (int k = 0; k < 16; k++) sum += x[@[@(r), @(k)]].floatValue * w[@[@(k), @(c)]].floatValue;
                clipped += sum < 0;
                bad += fabsf(y[@[@(r), @(c)]].floatValue - MAX(sum, 0)) > 1e-4;
            }
        printf("%s: %d/32 wrong, %d clipped by relu\n", bad ? "FAIL" : "PASS", bad, clipped);

        // the same package through our reader
        NSData *(^bytes)(MLMultiArray *) = ^(MLMultiArray *a) {
            NSMutableData *d = [NSMutableData data];
            for (int i = 0; i < a.count; i++) { float f = a[i].floatValue; [d appendBytes:&f length:4]; }
            return (NSData *)d;
        };
        NSString *why = nil;
        NSData *ours = runGraph([NSURL fileURLWithPath:@(argv[2])], @{@"x": bytes(x), @"w": bytes(w)}, &why);
        if (!ours) { printf("FAIL reader: %s\n", why.UTF8String); return 1; }
        int differ = ours.length != 128;
        for (int i = 0; !differ && i < 32; i++) differ += fabsf(((const float *)ours.bytes)[i] - y[i].floatValue) > 1e-4;
        printf("%s: reader vs Core ML\n", differ ? "FAIL" : "PASS");
        return bad || differ;
    }
}
