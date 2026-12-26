// Test only: makes one process load another Metal driver bundle, by answering its MetalPluginName query with
// $WEXPLUGIN (a name relative to the system's driver directories, "../" allowed). Used by redirect.sh.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdio.h>
#include <stdlib.h>
static CFTypeRef answer(CFStringRef key, CFTypeRef real) {
    const char *name = getenv("WEXPLUGIN");
    if (!name || !key || !CFEqual(key, CFSTR("MetalPluginName"))) return real;
    if (getenv("RTVERBOSE")) fprintf(stderr, "redirect: MetalPluginName answered\n");
    if (real) CFRelease(real);
    return CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
}
static CFTypeRef property(io_registry_entry_t e, CFStringRef key, CFAllocatorRef a, IOOptionBits o) {
    return answer(key, IORegistryEntryCreateCFProperty(e, key, a, o));
}
static CFTypeRef searched(io_registry_entry_t e, const io_name_t plane, CFStringRef key, CFAllocatorRef a, IOOptionBits o) {
    return answer(key, IORegistryEntrySearchCFProperty(e, plane, key, a, o));
}
__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *with, *of; } table[] = {
    {(const void *)property, (const void *)IORegistryEntryCreateCFProperty},
    {(const void *)searched, (const void *)IORegistryEntrySearchCFProperty},
};
