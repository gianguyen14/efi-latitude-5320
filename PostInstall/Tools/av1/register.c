// wexav1.dylib: gives the process it is loaded into the AV1 decoder. shimhook.c loads it; the CDF tables are built in.
#include <stdio.h>
#include <stdlib.h>
#include "vtav1.h"
#include "cdf.inc"                              // xxd -i of the file cdfgen writes

__attribute__((constructor)) static void start(void) {
    OSStatus err = vtav1_register_tables(cdf_bin, cdf_bin_len);
    if (getenv("WEXAV1_LOG")) fprintf(stderr, "wexav1: decoder registered: %d\n", (int)err);
}
