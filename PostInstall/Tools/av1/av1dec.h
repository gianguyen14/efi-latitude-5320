// The decoder of av1dec.c for use inside a program (build with -DAV1DEC_LIB). Any number of streams, one thread at a time for all of them.
// The functions return 0, or why they failed. After a failure of av1dec_decode the stream is over.
#include <stddef.h>
#include <stdint.h>

// Y tiled NV12, or P010 when deep (10 bit); pitch in bytes; base 0: no picture
typedef struct { const uint8_t *base; int pitch, uv_rows, width, height, deep; } Av1Picture;

// cdf: the four default table sets cdfgen writes; config: the OBUs of the av1C record (may be empty)
typedef struct Av1Dec Av1Dec;
const char *av1dec_start(Av1Dec **out, const uint8_t *cdf, const uint8_t *config, size_t size, int width, int height);
// one sample (temporal unit); the picture is valid until the next call. AV1_DRY=1 in the environment submits nothing.
const char *av1dec_decode(Av1Dec *d, const uint8_t *packet, size_t size, Av1Picture *out);
void av1dec_stop(Av1Dec *d);
void av1dec_nv12(const Av1Picture *p, uint8_t *y, size_t y_stride, uint8_t *uv, size_t uv_stride);
