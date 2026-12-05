// command line form of wexlink, same files as link.py:  wexlink <path without .metallib>
#import "wexlink.h"
int main(int argc, char **argv) { @autoreleasepool {
    if (argc != 2) { fprintf(stderr, "usage: wexlink <path without .metallib>\n"); return 2; }
    NSString *path = @(argv[1]), *listing = nil; NSMutableString *log = [NSMutableString new]; NSUInteger changed = 0, count = 0;
    NSData *in = [NSData dataWithContentsOfFile:[path stringByAppendingString:@".metallib"]];
    NSData *out = in ? wexLink(in, log, &listing, &changed, &count) : nil;
    fputs(log.UTF8String, stdout);
    if (!out) return 1;
    [listing writeToFile:[path stringByAppendingString:@".linked.ll"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [out writeToFile:[path stringByAppendingString:@".linked.metallib"] atomically:NO];
    printf("functions %lu linked %lu wrote %lu\n", (unsigned long)count, (unsigned long)changed, (unsigned long)out.length);
    return 0;
}}
