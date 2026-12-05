// Native version of link.py: the metallib with Apple's ray tracing and the missing builtins linked in.
#import <Foundation/Foundation.h>
#ifdef __cplusplus
extern "C" {
#endif
// nil when linking failed (the reason is appended to log). *changed = number of functions that needed linking.
NSData *wexLink(NSData *metallib, NSMutableString *log, NSString *__strong *listing, NSUInteger *changed, NSUInteger *count);
#ifdef __cplusplus
}
#endif
