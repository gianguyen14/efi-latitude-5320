// Native version of link.py: the metallib with Apple's ray tracing and the missing builtins linked in.
#import <Foundation/Foundation.h>
#ifdef __cplusplus
extern "C" {
#endif
// nil when linking failed (the reason is appended to log). *changed = number of functions that needed linking.
NSData *wexLink(NSData *metallib, NSMutableString *log, NSString *__strong *listing, NSUInteger *changed, NSUInteger *count);
// wexRecursionLimit: how many levels of recursion the kernel of that name was unrolled to; 0 when it does not recurse.
NSUInteger wexRecursionLimit(NSString *kernel);
// wexAddressTable: the name of a global in the metallib whose constant data holds an address, or nil.
NSString *wexAddressTable(NSData *library);
// wexStatic: also turns program-scope bindings into arguments. The metallib with every call into a dynamic library linked in; dylib() returns that library's metallib.
// nil when anything stays unresolved. *changed = functions that took something.
NSData *wexStatic(NSData *library, NSData *(^dylib)(NSString *installName), NSMutableString *log, NSUInteger *changed);
// Both below return a one-function metallib "wexrt_function"; templateLibrary is a metallib holding only a kernel of that name.
//
// wexJoin: a kernel linked with the functions of its pipeline, which may come from other libraries.
// linked: @[name, bitcode, @(BOOL intersection)] each.
NSData *wexJoin(NSData *kernel, NSString *name, NSArray<NSArray *> *linked, NSData *templateLibrary, NSMutableString *log);
// wexLimit: the function with a threadgroup size limit written into its bitcode, in the form
// [[max_total_threads_per_threadgroup(n)]] compiles to. nil when it cannot be done or the function already carries one.
NSData *wexLimit(NSData *function, NSString *name, NSUInteger limit, NSData *templateLibrary, NSMutableString *log);
#ifdef __cplusplus
}
#endif
