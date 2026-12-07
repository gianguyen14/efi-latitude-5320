// Gives VideoToolbox an AV1 decoder in the calling process only; cdf_path is the file cdfgen wrote.
#include <MacTypes.h>
OSStatus vtav1_register(const char *cdf_path);
