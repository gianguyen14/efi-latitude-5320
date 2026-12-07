// Gives VideoToolbox an AV1 decoder in the calling process only; cdf_path is the file cdfgen wrote.
#include <MacTypes.h>
OSStatus vtav1_register(const char *cdf_path);
#include <stddef.h>
#include <stdint.h>
OSStatus vtav1_register_tables(const uint8_t *cdf, size_t size);      // the same with the file's contents
