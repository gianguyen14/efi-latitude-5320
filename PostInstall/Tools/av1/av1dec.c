// Decodes an AV1 IVF file on the Tiger Lake video engine, from an ordinary process.
//   ./av1dec file.ivf cdf.bin                      builds every frame's batches, submits nothing (AV1_DUMP=1 prints them)
//   ./av1dec file.ivf cdf.bin out.yuv [frames]     submits them and writes the shown frames as I420
// Command contents after Mesa's anv_av1_decode_video_tile and intel/media-driver's Gen12 AV1 decoder (both MIT);
// submission after XeVP9 (MIT), see avdsend.c. 8 bit 4:2:0, no superres, no intra block copy, no film grain.
// Only for AppleIntelTGLGraphicsVADriver 16.0.32, checked before use.
#include <dlfcn.h>
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "av1dec.h"
#include "av1hdr.h"
#include "avp_cmds.h"

#define DRIVER "/Library/GPUBundles/AppleIntelTGLGraphicsVADriver.bundle.beforevp9/Contents/MacOS/AppleIntelTGLGraphicsVADriver"
enum { AT_CREATE = 0x2b903, AT_CTOR = 0x21756, AT_INIT = 0x2180a, AT_EXEC = 0x2190a, AT_WAIT = 0x226e6, AT_ALLOC = 0x9710 };
enum { MAGIC = 0x41563031, CDF_BYTES = 15104, MOCS_IMG = 0x1a, MOCS_DF = 0x0e, MOCS_MV = 0x12 };  // MOCS: Apple's HEVC batches
// Apple's kernel driver (AppleIntelTGLGraphics 16.0.0) remembers every patched address of one submission in an array of
// 128 words inside the video context and never checks the index (IGAccelVideoContext::set_current_resource, 0x77ff8:
// context[0x10f0 + 4*n] = flags). Number 151 lands on a pointer the next instructions follow: kernel panic. So a
// submission never carries more than BIND_MAX addresses, and a frame's tiles are split over several submissions.
enum { BATCH_MAX = 16384, KERNEL_BINDS = 128, BIND_MAX = 120, SURFACES = 12 };
_Static_assert(BIND_MAX <= KERNEL_BINDS, "past the kernel's array");

typedef struct { uint32_t class_, pad0; uint64_t type; uint32_t engine, pad1; uint64_t one;
                 uint32_t width, height, raw, count, fourcc, five; void *next; } Request;     // 0x40 bytes
typedef struct { uint32_t n, pad; Request **requests; void **contexts; } Container;
typedef struct { uint64_t cpu; void *resource, *shared, *private_; } Entry;
typedef struct { uint32_t external, count, size, allocated; Entry e[1]; } Buffer;
typedef struct { Buffer b; uint32_t id; uint8_t *cpu; size_t size; } Mem;

static uint32_t batch[BATCH_MAX];
static struct { uint32_t at, id, write; } reloc[BIND_MAX];
static int used, relocs, filled;
static void *device;
static uint8_t *drv;

// a tool exits; inside another program (the library entry points below) the error returns to the caller
static jmp_buf *trap;
static const char *trapped;
static void die(const char *why) {
    if (trap) { trapped = why; longjmp(*trap, 1); }
    fprintf(stderr, "%s\n", why); _exit(1);
}

static void put(uint32_t *c, int bit, int width, uint64_t value) {
    for (int i = 0; i < width; i++, bit++)
        if (value >> i & 1) c[bit / 32] |= 1u << (bit % 32);
}
#define SET(c, field, value) put(c, field, (uint64_t)(value))
static uint32_t *emit_n(int n) {
    if (used + n > BATCH_MAX) die("batch too long");
    uint32_t *c = batch + used;
    memset(c, 0, 4 * n);      // fields are ORed in: a later submission must not inherit the previous one's bits
    used += n;
    return c;
}
#define EMIT(c, cmd) uint32_t *c = emit_n(cmd##__length); cmd##__defaults(c)

// an address field of the command c: patched by the kernel with the buffer's GPU address
static void address(uint32_t *c, int bit, int width, const Mem *m, int write) {
    if (relocs >= BIND_MAX) die("too many addresses for one submission: the kernel would panic");
    if (bit % 32 || width < 45) die("bad relocation");
    reloc[relocs].at = (uint32_t)(c - batch) + bit / 32;
    reloc[relocs].id = m->id;
    reloc[relocs++].write = write;
}
// address and its attribute dword (index i of an array of addresses)
#define BUF(c, name, m, mocs, write) do { address(c, AVP_PIPE_BUF_ADDR_STATE__##name##Address, m, write); \
    SET(c, AVP_PIPE_BUF_ADDR_STATE__##name##AddressAttributes_MOCS, mocs); } while (0)

static struct spare { Mem *m; struct spare *next; } *spares;
static int buffers;
static size_t buffer_bytes;
// ponytail: freed buffers are kept and reused, never returned to the driver; find its release call if the pool grows
static void release(Mem *m) {
    if (!m) return;
    struct spare *x = malloc(sizeof *x);
    if (x) *x = (struct spare){m, spares}, spares = x;
}
static Mem *mem(size_t size) {
    size = (size + 4095) & ~(size_t)4095;
    struct spare **best = 0;
    for (struct spare **x = &spares; *x; x = &(*x)->next)
        if ((*x)->m->size >= size && (*x)->m->size <= 2 * size && (!best || (*x)->m->size < (*best)->m->size)) best = x;
    if (best) {
        struct spare *x = *best;
        Mem *m = x->m;
        *best = x->next;
        free(x);
        memset(m->cpu, 0, m->size);
        return m;
    }
    Mem *m = calloc(1, sizeof *m);
    m->size = size;
    m->b.count = 1;
    m->b.size = (uint32_t)m->size;
    int r = ((int (*)(void *, Buffer *))(drv + AT_ALLOC))(device, &m->b);
    if (r || !m->b.allocated || !m->b.e[0].shared || !m->b.e[0].cpu) die("no buffer");
    m->id = *(uint32_t *)((uint8_t *)m->b.e[0].shared + 0x100);
    m->cpu = (uint8_t *)m->b.e[0].cpu;
    if (!m->id) die("buffer without id");
    memset(m->cpu, 0, m->size);
    buffers++;
    buffer_bytes += m->size;
    return m;
}

// scratch buffers: cachelines per superblock for a 4096 wide frame (Mesa's table, 128 pixel column), four times over
static Mem *scratch(int per_sb, int extra) { return mem((size_t)(per_sb * 256 + extra) * 64 * 4); }

static struct {
    Mem *bsd_line, *bsd_tile, *ip_line, *ip_tile, *mv_line, *mv_tile, *lr_meta_col, *lr_line_y, *lr_line_u, *lr_line_v,
        *db_line[3], *db_tile[3], *db_col[3], *cdef_line, *cdef_tile, *cdef_col, *cdef_meta_line, *cdef_meta_col,
        *cdef_corner, *sr_col[3], *lr_col[3], *dbd;
} s;

static void scratch_all(void) {
    s.bsd_line = scratch(4, 0);  s.bsd_tile = scratch(4, 0);  s.ip_line = scratch(4, 0);  s.ip_tile = scratch(4, 0);
    s.mv_line = scratch(8, 0);   s.mv_tile = scratch(8, 0);   s.lr_meta_col = scratch(1, 1);
    s.lr_line_y = scratch(1, 0); s.lr_line_u = scratch(1, 0); s.lr_line_v = scratch(1, 0);
    for (int i = 0; i < 3; i++) {
        s.db_line[i] = scratch(i ? 4 : 17, 0);
        s.db_tile[i] = scratch(i ? 4 : 17, 0);
        s.db_col[i] = scratch(i ? 4 : 16, 0);
        s.sr_col[i] = scratch(i ? 16 : 44, i ? 16 : 44);
        s.lr_col[i] = scratch(i ? 9 : 17, 2);
    }
    s.cdef_line = scratch(16, 1); s.cdef_tile = scratch(16, 1); s.cdef_col = scratch(16, 1);
    s.cdef_meta_line = scratch(1, 0); s.cdef_meta_col = scratch(1, 1); s.cdef_corner = scratch(1, 0);
    s.dbd = mem(65536);
}

// a decoded picture and what later frames need of it
typedef struct {
    Mem *out, *mv, *cdf;                                    // Y tiled NV12, motion vectors, CDF tables it leaves behind
    int pitch, uv_rows, width, height, mi_cols, mi_rows, type, order_hint, order_hints[8];
    int deep;                                               // 10 bit: two bytes a sample
    Mem *seg; int has_seg;                                 // segment map, made when a frame first needs one
} Surface;
// ref[0] is the frame being decoded; seg_in: the primary reference's segment map, when this frame predicts from or keeps it
typedef struct { Surface *ref[8]; Mem *cdf_in, *bits, *seg_in; int seg_zero; } Picture;

static int distance(const Av1Seq *q, int a, int b) {        // 5.9.2 get_relative_dist
    if (!q->order_hint) return 0;
    int m = 1 << (q->order_hint_bits - 1), d = a - b;
    return (d & (m - 1)) - (d & m);
}

// which references project their motion vectors (intel/media-driver SetupMotionFieldProjection), bit 0 = LAST
static int projects(const Picture *pic, int r) {
    const Surface *c = pic->ref[0], *x = pic->ref[r];
    return x->type != AV1_KEY && x->type != AV1_INTRA_ONLY && x->mi_cols == c->mi_cols && x->mi_rows == c->mi_rows;
}
static int motion_field_mask(const Av1Seq *q, const Av1Frame *f, const Picture *pic) {
    enum { LAST = 1, LAST2 = 2, GOLDEN = 4, BWD = 5, ALT2 = 6, ALT = 7 };
    if (f->intra || !f->ref_frame_mvs || !q->order_hint) return 0;
    int mask = 0, stamp = 2, now = f->order_hint;
    if (pic->ref[LAST]->order_hints[ALT] != pic->ref[GOLDEN]->order_hint && projects(pic, LAST)) mask |= 1 << (LAST - 1);
    stamp--;
    static const int forward[2] = {BWD, ALT2};
    for (int i = 0; i < 2; i++) {
        int r = forward[i];
        if (distance(q, pic->ref[r]->order_hint, now) > 0 && projects(pic, r)) mask |= 1 << (r - 1), stamp--;
    }
    if (distance(q, pic->ref[ALT]->order_hint, now) > 0 && stamp >= 0 && projects(pic, ALT)) mask |= 1 << (ALT - 1), stamp--;
    if (stamp >= 0 && projects(pic, LAST2)) mask |= 1 << (LAST2 - 1);
    return mask;
}

static void frame_state(const Av1 *p, const Picture *pic) {
    const Av1Frame *f = &p->frame;
    const Av1Seq *q = &p->seq;
    for (int i = 0; i < 2; i++) {
        EMIT(w, MI_FORCE_WAKEUP);
        SET(w, MI_FORCE_WAKEUP__HEVCPowerWellControl, 1);
        SET(w, MI_FORCE_WAKEUP__MaskBits, 768);
    }
    uint32_t *fl = emit_n(4);
    MI_FLUSH_DW__defaults(fl);
    fl[0] = (fl[0] & ~0x3fu) | 2;
    SET(fl, MI_FLUSH_DW__VideoPipelineCacheInvalidate, 1);
    { EMIT(c, AVP_VD_CONTROL_STATE); SET(c, AVP_VD_CONTROL_STATE__VDControlState_PipelineInitialization, 1); }
    { EMIT(c, MFX_WAIT); SET(c, MFX_WAIT__MFXSyncControlFlag, 1); }
    { EMIT(c, AVP_PIPE_MODE_SELECT); }                                       // decode, single engine
    { EMIT(c, MFX_WAIT); SET(c, MFX_WAIT__MFXSyncControlFlag, 1); }
    for (int r = -1; r < (f->intra ? 0 : 8); r++) {                          // current picture, then every reference name
        const Surface *x = pic->ref[r < 0 ? 0 : r];
        EMIT(c, AVP_SURFACE_STATE);
        if (r >= 0) SET(c, AVP_SURFACE_STATE__SurfaceID, 6 + r);
        SET(c, AVP_SURFACE_STATE__SurfaceFormat, x->deep ? 13 : 4);          // P010, or planar 4:2:0 8 bit
        SET(c, AVP_SURFACE_STATE__SurfacePitchMinus1, x->pitch - 1);
        SET(c, AVP_SURFACE_STATE__YOffsetforUCb, x->uv_rows);
    }
    {
        EMIT(c, AVP_PIPE_BUF_ADDR_STATE);
        BUF(c, DecodedOutputFrameBuffer, pic->ref[0]->out, MOCS_IMG, 1);
        BUF(c, CurrentFrameMVWriteBuffer, pic->ref[0]->mv, MOCS_MV, 1);
        for (int r = 0; !f->intra && r < 8; r++) {
            address(c, 32 + 64 * r, 64, pic->ref[r]->out, 0);                 // ReferencePictureAddress[r]
            address(c, 1248 + 64 * r, 64, pic->ref[r]->mv, 0);                // CollocatedMVTemporalBufferAddress[r]
        }
        SET(c, AVP_PIPE_BUF_ADDR_STATE__IntraBCDecodedOutputFrameBufferAddressAttributes_MOCS, MOCS_IMG);
        SET(c, AVP_PIPE_BUF_ADDR_STATE__ReferencePictureAttributes_MOCS, MOCS_IMG);
        SET(c, AVP_PIPE_BUF_ADDR_STATE__CollocatedMVTemporalBufferAttributes_MOCS, MOCS_MV);
        BUF(c, BitstreamLineRowstoreBuffer, s.bsd_line, MOCS_DF, 1);
        BUF(c, BitstreamTileLineRowstoreBuffer, s.bsd_tile, MOCS_DF, 1);
        BUF(c, IntraPredictionLineRowstoreBuffer, s.ip_line, MOCS_DF, 1);
        BUF(c, IntraPredictionTileLineRowstoreBuffer, s.ip_tile, MOCS_DF, 1);
        BUF(c, SpatialMotionVectorLineBuffer, s.mv_line, MOCS_DF, 1);
        BUF(c, SpatialMotionVectorTileLineBuffer, s.mv_tile, MOCS_DF, 1);
        BUF(c, LoopRestorationMetaTileColumnBuffer, s.lr_meta_col, MOCS_DF, 1);
        BUF(c, LoopRestorationFilterTileLineYBuffer, s.lr_line_y, MOCS_DF, 1);
        BUF(c, LoopRestorationFilterTileLineUBuffer, s.lr_line_u, MOCS_DF, 1);
        BUF(c, LoopRestorationFilterTileLineVBuffer, s.lr_line_v, MOCS_DF, 1);
        BUF(c, DeblockerFilterLineYBuffer, s.db_line[0], MOCS_DF, 1);
        BUF(c, DeblockerFilterLineUBuffer, s.db_line[1], MOCS_DF, 1);
        BUF(c, DeblockerFilterLineVBuffer, s.db_line[2], MOCS_DF, 1);
        BUF(c, DeblockerFilterTileLineYBuffer, s.db_tile[0], MOCS_DF, 1);
        BUF(c, DeblockerFilterTileLineUBuffer, s.db_tile[1], MOCS_DF, 1);
        BUF(c, DeblockerFilterTileLineVBuffer, s.db_tile[2], MOCS_DF, 1);
        BUF(c, DeblockerFilterTileColumnYBuffer, s.db_col[0], MOCS_DF, 1);
        BUF(c, DeblockerFilterTileColumnUBuffer, s.db_col[1], MOCS_DF, 1);
        BUF(c, DeblockerFilterTileColumnVBuffer, s.db_col[2], MOCS_DF, 1);
        BUF(c, CDEFFilterLineBuffer, s.cdef_line, MOCS_DF, 1);
        BUF(c, CDEFFilterTileLineBuffer, s.cdef_tile, MOCS_DF, 1);
        BUF(c, CDEFFilterTileColumnBuffer, s.cdef_col, MOCS_DF, 1);
        BUF(c, CDEFFilterMetaTileLineBuffer, s.cdef_meta_line, MOCS_DF, 1);
        BUF(c, CDEFFilterMetaTileColumnBuffer, s.cdef_meta_col, MOCS_DF, 1);
        BUF(c, CDEFFilterTopLeftCornerBuffer, s.cdef_corner, MOCS_DF, 1);
        BUF(c, SuperResTileColumnYBuffer, s.sr_col[0], MOCS_DF, 1);
        BUF(c, SuperResTileColumnUBuffer, s.sr_col[1], MOCS_DF, 1);
        BUF(c, SuperResTileColumnVBuffer, s.sr_col[2], MOCS_DF, 1);
        BUF(c, LoopRestorationFilterTileColumnYBuffer, s.lr_col[0], MOCS_DF, 1);
        BUF(c, LoopRestorationFilterTileColumnUBuffer, s.lr_col[1], MOCS_DF, 1);
        BUF(c, LoopRestorationFilterTileColumnVBuffer, s.lr_col[2], MOCS_DF, 1);
        BUF(c, CDFTablesInitializationBuffer, pic->cdf_in, MOCS_IMG, 0);
        if (!f->disable_frame_end_update_cdf) BUF(c, CDFTablesBackwardAdaptationBuffer, pic->ref[0]->cdf, MOCS_IMG, 1);
        else SET(c, AVP_PIPE_BUF_ADDR_STATE__CDFTablesBackwardAdaptationBufferAddressAttributes_MOCS, MOCS_IMG);
        // intel/media-driver binds the map to read when the frame uses the previous one, to write when it codes a new one
        if (pic->seg_in) BUF(c, AV1SegmentIDReadBuffer, pic->seg_in, MOCS_IMG, 0);
        else SET(c, AVP_PIPE_BUF_ADDR_STATE__AV1SegmentIDReadBufferAddressAttributes_MOCS, MOCS_IMG);
        if (f->seg_enabled && f->seg_update_map) BUF(c, AV1SegmentIDWriteBuffer, pic->ref[0]->seg, MOCS_IMG, 1);
        else SET(c, AVP_PIPE_BUF_ADDR_STATE__AV1SegmentIDWriteBufferAddressAttributes_MOCS, MOCS_IMG);
        SET(c, AVP_PIPE_BUF_ADDR_STATE__DecodedFrameStatusErrorBufferAddressAttributes_MOCS, MOCS_IMG);
        BUF(c, DecodedBlockDataStreamoutBuffer, s.dbd, MOCS_DF, 1);
    }
    {
        EMIT(c, AVP_IND_OBJ_BASE_ADDR_STATE);
        address(c, AVP_IND_OBJ_BASE_ADDR_STATE__AVPIndirectBitstreamObjectBaseAddress, pic->bits, 0);
        SET(c, AVP_IND_OBJ_BASE_ADDR_STATE__AVPIndirectBitstreamObjectAddressAttributes_MOCS, MOCS_IMG);
    }
    int lr[3], any_lr = 0;
    static const int remap[4] = {0, 3, 1, 2};                                // coded lr_type -> none, wiener, sgrproj, switchable
    for (int i = 0; i < 3; i++) any_lr |= lr[i] = remap[f->lr_type[i]];
    {
        EMIT(c, AVP_PIC_STATE);
        SET(c, AVP_PIC_STATE__FrameWidth, f->width - 1);
        SET(c, AVP_PIC_STATE__FrameHeight, f->height - 1);
        SET(c, AVP_PIC_STATE__SequenceChromaSubSamplingFormat, 1);           // 4:2:0 (Mesa's SS_420)
        SET(c, AVP_PIC_STATE__SequencePixelBitDepthIdc, q->bit_depth > 8);
        SET(c, AVP_PIC_STATE__SequenceSuperblockSizeUsed, q->sb128);
        SET(c, AVP_PIC_STATE__SequenceEnableOrderHintFlag, q->order_hint);
        SET(c, AVP_PIC_STATE__SequenceOrderHintBitsMinus1, q->order_hint ? q->order_hint_bits - 1 : 0);
        SET(c, AVP_PIC_STATE__SequenceEnableFilterIntraFlag, q->filter_intra);
        SET(c, AVP_PIC_STATE__SequenceEnableIntraEdgeFilterFlag, q->intra_edge);
        SET(c, AVP_PIC_STATE__SequenceEnableDualFilterFlag, q->dual_filter);
        SET(c, AVP_PIC_STATE__SequenceEnableInterIntraCompoundFlag, q->interintra);
        SET(c, AVP_PIC_STATE__SequenceEnableMaskedCompoundFlag, q->masked);
        SET(c, AVP_PIC_STATE__SequenceEnableJointCompoundFlag, q->jnt_comp);
        SET(c, AVP_PIC_STATE__AllowScreenContentToolsFlag, f->screen_content);
        SET(c, AVP_PIC_STATE__ForceIntegerMVFlag, f->integer_mv);
        SET(c, AVP_PIC_STATE__AllowWarpedMotionFlag, f->warped);
        SET(c, AVP_PIC_STATE__UseCDEFFilterFlag, !f->coded_lossless && q->cdef && !f->intrabc);
        SET(c, AVP_PIC_STATE__FrameLevelLoopRestorationFilterEnable, any_lr != 0);
        SET(c, AVP_PIC_STATE__FrameType, f->type);
        SET(c, AVP_PIC_STATE__IntraOnlyFlag, f->intra);
        SET(c, AVP_PIC_STATE__ErrorResilientModeFlag, f->error_resilient);
        SET(c, AVP_PIC_STATE__AllowIntraBCFlag, f->intrabc);
        SET(c, AVP_PIC_STATE__PrimaryReferenceFrameIdx, f->primary_ref);
        SET(c, AVP_PIC_STATE__SegmentationEnableFlag, f->seg_enabled);
        SET(c, AVP_PIC_STATE__SegmentationUpdateMapFlag, f->seg_update_map);
        SET(c, AVP_PIC_STATE__PreSkipSegmentIDFlag, f->seg_preskip);
        SET(c, AVP_PIC_STATE__LastActiveSegmentSegmentID, f->seg_last_active);
        SET(c, AVP_PIC_STATE__SegmentMapisZeroFlag, pic->seg_zero);
        SET(c, AVP_PIC_STATE__SegmentIDBufferStreamInEnableFlag, pic->seg_in != 0);
        SET(c, AVP_PIC_STATE__SegmentIDBufferStreamOutEnableFlag, f->seg_enabled && f->seg_update_map);
        SET(c, AVP_PIC_STATE__DeltaQPresentFlag, f->delta_q_present);
        SET(c, AVP_PIC_STATE__DeltaQRes, f->delta_q_res);
        SET(c, AVP_PIC_STATE__FrameCodedLosslessMode, f->coded_lossless);
        SET(c, AVP_PIC_STATE__BaseQindex, f->base_q);
        SET(c, AVP_PIC_STATE__YdcdeltaQ, f->dq_y_dc);
        SET(c, AVP_PIC_STATE__UdcdeltaQ, f->dq_u_dc);
        SET(c, AVP_PIC_STATE__UacdeltaQ, f->dq_u_ac);
        SET(c, AVP_PIC_STATE__VdcdeltaQ, f->dq_v_dc);
        SET(c, AVP_PIC_STATE__VacdeltaQ, f->dq_v_ac);
        SET(c, AVP_PIC_STATE__AllowHighPrecisionMV, f->high_precision_mv);
        SET(c, AVP_PIC_STATE__FrameLevelReferenceModeSelect, f->reference_select);
        SET(c, AVP_PIC_STATE__McompFilterType, f->interp_filter);
        SET(c, AVP_PIC_STATE__MotionModeSwitchableFlag, f->motion_switchable);
        SET(c, AVP_PIC_STATE__UseReferenceFrameMVSetFlag, f->ref_frame_mvs);
        SET(c, AVP_PIC_STATE__CurrentFrameOrderHint, f->order_hint);
        SET(c, AVP_PIC_STATE__ReducedTxSetUsed, f->reduced_tx_set);
        SET(c, AVP_PIC_STATE__FrameTransformMode, f->tx_mode);
        SET(c, AVP_PIC_STATE__SkipModePresentFlag, f->skip_mode_present);
        SET(c, AVP_PIC_STATE__SegmentationTemporalUpdateFlag, !f->intra && f->seg_temporal);
        SET(c, AVP_PIC_STATE__SkipModePresentFlag, f->skip_mode_present);
        SET(c, AVP_PIC_STATE__SkipModeFrame0, f->skip_mode_frame[0]);
        SET(c, AVP_PIC_STATE__SkipModeFrame1, f->skip_mode_frame[1]);
        int bias = 0, side = 0;
        for (int r = 1; !f->intra && q->order_hint && r < 8; r++) {
            int d = distance(q, pic->ref[r]->order_hint, f->order_hint);
            if (d > 0) bias |= 1 << r;
            if (d > 0 || pic->ref[r]->order_hint == f->order_hint) side |= 1 << r;
        }
        SET(c, AVP_PIC_STATE__ReferenceFrameSignBias, bias);
        SET(c, AVP_PIC_STATE__ReferenceFrameSide, side);
        // global motion, in the reduced precision the engine takes (Mesa); identity and intra frames come out as zeros
        for (int r = 1; !f->intra && r < 8; r++) {
            int type = f->gm_type[r], w[6];
            put(c, 259 + 3 * (r - 1), 2, type);
            for (int i = 0; i < 6; i++) w[i] = f->s.gm[r][i];
            if (type >= 2) { w[2] = (w[2] - (1 << 16)) >> 1; w[3] >>= 1; }
            if (type == 3) { w[4] >>= 1; w[5] = (w[5] - (1 << 16)) >> 1; }
            else { w[4] = -w[3]; w[5] = w[2]; }
            if (type == 0) w[2] = w[3] = w[4] = w[5] = 0;
            if (type >= 1) {
                int shift = type == 1 ? 13 + !f->high_precision_mv : 10;
                w[0] >>= shift; w[1] >>= shift;
            } else w[0] = w[1] = 0;
            for (int i = 0; i < 6; i++) put(c, 288 + 16 * ((r - 1) * 6 + i), 16, (uint64_t)w[i]);
        }
        // sizes and 14 bit scale factors of every reference, order hints
        for (int r = 0; !f->intra && r < 8; r++) {
            const Surface *x = pic->ref[r];
            put(c, 992 + 32 * r, 16, x->width - 1);
            put(c, 1008 + 32 * r, 16, x->height - 1);
            uint32_t h = r ? (uint32_t)(((uint64_t)x->width * 16384 + (f->width >> 1)) / f->width) : 16384;
            uint32_t v = r ? (uint32_t)(((uint64_t)x->height * 16384 + (f->height >> 1)) / f->height) : 16384;
            put(c, 1248 + 32 * r, 16, v);
            put(c, 1264 + 32 * r, 16, h);
            if (q->order_hint) put(c, 1504 + 8 * r, 8, x->order_hint);
        }
        put(c, 964, 3, 1); put(c, 968, 3, 2); put(c, 972, 3, 3); put(c, 976, 3, 4);   // ReferenceFrameIdx1..7
        put(c, 980, 3, 5); put(c, 984, 3, 6); put(c, 988, 3, 7);
    }
    {
        EMIT(c, AVP_INTER_PRED_STATE);
        SET(c, AVP_INTER_PRED_STATE__ActiveReferenceBitmask, motion_field_mask(q, f, pic));
        for (int r = 1; !f->intra && q->order_hint && r < 8; r++)          // SavedOrderHints0..6: those of each reference
            for (int j = 0; j < 7; j++) put(c, (r == 1 ? 32 : 96 + 64 * (r - 2)) + 8 * j, 8, pic->ref[r]->order_hints[1 + j]);
    }
    for (int i = 0; i < 8; i++) {
        EMIT(c, AVP_SEGMENT_STATE);
        int mask = 0;
        for (int j = 0; j < 8; j++) mask |= (f->s.feature_enabled[i][j] != 0) << j;
        SET(c, AVP_SEGMENT_STATE__SegmentID, i);
        SET(c, AVP_SEGMENT_STATE__SegmentFeatureMask, mask);
        SET(c, AVP_SEGMENT_STATE__SegmentDeltaQindex, f->s.feature_data[i][0]);
        SET(c, AVP_SEGMENT_STATE__SegmentBlockSkipFlag, f->s.feature_data[i][6]);
        SET(c, AVP_SEGMENT_STATE__SegmentBlockGlobalMVFlag, f->s.feature_data[i][7]);
        SET(c, AVP_SEGMENT_STATE__SegmentDeltaLoopFilterLevelLumaVertical, f->s.feature_data[i][1]);
        SET(c, AVP_SEGMENT_STATE__SegmentDeltaLoopFilterLevelLumaHorizontal, f->s.feature_data[i][2]);
        SET(c, AVP_SEGMENT_STATE__SegmentDeltaLoopFilterLevelChromaU, f->s.feature_data[i][3]);
        SET(c, AVP_SEGMENT_STATE__SegmentDeltaLoopFilterLevelChromaV, f->s.feature_data[i][4]);
        SET(c, AVP_SEGMENT_STATE__SegmentReferenceFrame, f->s.feature_data[i][5]);
        SET(c, AVP_SEGMENT_STATE__SegmentLosslessFlag, f->lossless[i]);
        int flat = f->lossless[i] || !f->qmatrix;
        SET(c, AVP_SEGMENT_STATE__SegmentLumaYQMLevel, flat ? 15 : f->qm_y);
        SET(c, AVP_SEGMENT_STATE__SegmentChromaUQMLevel, flat ? 15 : f->qm_u);
        SET(c, AVP_SEGMENT_STATE__SegmentChromaVQMLevel, flat ? 15 : f->qm_v);
        if (!f->seg_enabled) break;
    }
    {
        EMIT(c, AVP_INLOOP_FILTER_STATE);
        SET(c, AVP_INLOOP_FILTER_STATE__LumaYDeblockerFilterLevelVertical, f->lf_level[0]);
        SET(c, AVP_INLOOP_FILTER_STATE__LumaYDeblockerFilterLevelHorizontal, f->lf_level[1]);
        SET(c, AVP_INLOOP_FILTER_STATE__ChromaUDeblockerFilterLevel, f->lf_level[2]);
        SET(c, AVP_INLOOP_FILTER_STATE__ChromaVDeblockerFilterLevel, f->lf_level[3]);
        SET(c, AVP_INLOOP_FILTER_STATE__DeblockerFilterSharpnessLevel, f->lf_sharpness);
        SET(c, AVP_INLOOP_FILTER_STATE__DeblockerFilterModeRefDeltaEnableFlag, f->lf_delta_enabled);
        SET(c, AVP_INLOOP_FILTER_STATE__DeblockerDeltaLFResolution, f->delta_lf_res);
        SET(c, AVP_INLOOP_FILTER_STATE__DeblockerFilterDeltaLFMultiFlag, f->delta_lf_multi);
        SET(c, AVP_INLOOP_FILTER_STATE__DeblockerFilterDeltaLFPresentFlag, f->delta_lf_present);
        for (int i = 0; i < 8; i++) put(c, 64 + 8 * i, 7, (uint64_t)f->s.ref_deltas[i]);
        for (int i = 0; i < 2; i++) put(c, 128 + 8 * i, 7, (uint64_t)f->s.mode_deltas[i]);
        static const int ys[8] = {160, 166, 172, 178, 192, 198, 204, 210}, uvs[8] = {224, 230, 236, 242, 256, 262, 268, 274};
        for (int i = 0; i < 1 << f->cdef_bits; i++) {
            put(c, ys[i], 6, f->cdef_y_pri[i] * 4 + f->cdef_y_sec[i]);
            put(c, uvs[i], 6, f->cdef_uv_pri[i] * 4 + f->cdef_uv_sec[i]);
        }
        SET(c, AVP_INLOOP_FILTER_STATE__CDEFBits, f->cdef_bits);
        SET(c, AVP_INLOOP_FILTER_STATE__CDEFFilterDmpaingFactorMinus3, f->cdef_damping - 3);
        SET(c, AVP_INLOOP_FILTER_STATE__SuperResUpscaledFrameWidthMinus1, f->upscaled_width - 1);
        SET(c, AVP_INLOOP_FILTER_STATE__SuperResDenom, 8);
        SET(c, AVP_INLOOP_FILTER_STATE__FrameLoopRestorationFilterLumaY, lr[0]);
        SET(c, AVP_INLOOP_FILTER_STATE__FrameLoopRestorationFilterChromaU, lr[1]);
        SET(c, AVP_INLOOP_FILTER_STATE__FrameLoopRestorationFilterChromaV, lr[2]);
        SET(c, AVP_INLOOP_FILTER_STATE__LoopRestorationUnitSizeLumaY, any_lr ? 1 + f->lr_unit_shift : 0);
        SET(c, AVP_INLOOP_FILTER_STATE__UseSameLoopRestorationUnitSizeChromasUVFlag, (lr[1] || lr[2]) && !f->lr_uv_shift);
    }
}

// Each submission is a tile group of its own to the engine, as in intel/media-driver where a submission carries one
// application tile group (Av1DecodeTilePkt_G12_Base::SetAvpTileCodingParams): group number, tile number inside the group,
// start and end flags. The picture state is repeated for every tile there too (a second level batch run per tile).
static void tile_batch(const Av1 *p, int n, int group, int first, int closes) {
    const Av1Frame *f = &p->frame;
    const Av1Seq *q = &p->seq;
    int col = n % f->tile_cols, row = n / f->tile_cols, log = q->sb128 ? 5 : 4, round = (1 << log) - 1;
    int last = n == f->tile_cols * f->tile_rows - 1;
    {
        EMIT(c, AVP_TILE_CODING);
        SET(c, AVP_TILE_CODING__FrameTileID, n);
        SET(c, AVP_TILE_CODING__TGTileNum, n - first);
        SET(c, AVP_TILE_CODING__TileGroupID, group);
        SET(c, AVP_TILE_CODING__TileColumnPositioninSBUnit, f->col_start[col] >> log);
        SET(c, AVP_TILE_CODING__TileRowPositioninSBUnit, f->row_start[row] >> log);
        SET(c, AVP_TILE_CODING__TileWidthinSBMinus1, ((f->col_start[col + 1] - f->col_start[col] + round) >> log) - 1);
        SET(c, AVP_TILE_CODING__TileHeightinSBMinus1, ((f->row_start[row + 1] - f->row_start[row] + round) >> log) - 1);
        SET(c, AVP_TILE_CODING__IsLastTileofRowFlag, col == f->tile_cols - 1);
        SET(c, AVP_TILE_CODING__IsLastTileofColumnFlag, row == f->tile_rows - 1);
        SET(c, AVP_TILE_CODING__IsStartTileofTileGroupFlag, n == first);
        SET(c, AVP_TILE_CODING__IsEndTileofTileGroupFlag, closes);
        SET(c, AVP_TILE_CODING__IsLastTileofFrameFlag, last);
        SET(c, AVP_TILE_CODING__DisableCDFUpdateFlag, f->disable_cdf_update);
        SET(c, AVP_TILE_CODING__DisableFrameContextUpdateFlag, f->disable_frame_end_update_cdf || n != f->context_tile);
        SET(c, AVP_TILE_CODING__NumberofActiveBEPipes, 1);
        SET(c, AVP_TILE_CODING__NumofTileColumnsinFrameMinus1, f->tile_cols - 1);
        SET(c, AVP_TILE_CODING__NumofTileRowsinFrameMinus1, f->tile_rows - 1);
    }
    {
        EMIT(c, AVP_BSD_OBJECT);
        SET(c, AVP_BSD_OBJECT__TileIndirectBSDDataLength, p->tile[n].size);
        SET(c, AVP_BSD_OBJECT__TileIndirectDataStartAddress, p->tile[n].offset);
    }
    if (closes) {                                                            // last tile of this submission
        { EMIT(c, AVP_VD_CONTROL_STATE); SET(c, AVP_VD_CONTROL_STATE__VDControlState_MemoryImplicitFlush, 1); }
        EMIT(c, VD_PIPELINE_FLUSH);
        SET(c, VD_PIPELINE_FLUSH__AVPPipelineDone, 1);
        SET(c, VD_PIPELINE_FLUSH__VDCommandMessageParserDone, 1);
        SET(c, VD_PIPELINE_FLUSH__AVPPipelineCommandFlush, 1);
    }
}

static void finish_batch(const Mem *fence, uint32_t marker) {
    uint32_t *c = emit_n(4); c[0] = 0x13000002;                              // MI_FLUSH_DW
    c = emit_n(4); c[0] = 0x10000002; c[3] = marker;                         // MI_STORE_DATA_IMM
    address(c, 32, 64, fence, 1);
    c = emit_n(4); c[0] = 0x13000002;
    c = emit_n(2); c[0] = 0x05000000;                                        // MI_BATCH_BUFFER_END
}

static long size_of(void *o, void *a1, uint32_t *data, uint32_t *side) { *data = used; *side = 3 + 5 * relocs + 5; return 0; }
static long nothing(void) { return 0; }
static long fill(void *o, void *a1, uint8_t *st) {
    uint32_t *cmd = *(uint32_t **)(st + 0x70), *base = *(uint32_t **)(st + 0x10), *t = *(uint32_t **)(st + 0x78);
    if (!cmd || !base || !t) return 7;
    int token = 3 + 5 * relocs + 5;
    memcpy(cmd, batch, 4 * used);
    *(uint32_t **)(st + 0x70) = cmd + used;
    memset(t, 0, 4 * token);
    t[0] = 0x8200u | (uint32_t)token << 16;                                  // CodecHAL side band token
    t[1] = (uint32_t)(cmd - base);
    for (int i = 0; i < relocs; i++) {
        uint32_t *e = t + 3 + 5 * i;
        e[0] = 1u | reloc[i].write << 4 | reloc[i].at << 5;                  // valid, 64 bit address
        e[1] = reloc[i].id;
    }
    *(uint32_t **)(st + 0x78) = t + token;
    filled = 1;
    return 0;
}

static int starts(uintptr_t at, const char *bytes, size_t n) { return !memcmp(drv + at, bytes, n); }

static uint8_t *slurp(const char *path, size_t *size) {
    FILE *f = fopen(path, "rb");
    if (!f || fseek(f, 0, SEEK_END)) die("cannot read input");
    long n = ftell(f);
    rewind(f);
    uint8_t *d = malloc(n);
    if (!d || fread(d, 1, n, f) != (size_t)n) die("cannot read input");
    fclose(f);
    *size = n;
    return d;
}

// byte (x, y) of a Y tiled surface: 4 KB tiles of 128 bytes by 32 rows, stored as columns 16 bytes wide
static size_t ytile(int x, int y, int pitch) {
    return (size_t)(y / 32) * pitch * 32 + x / 128 * 4096 + x % 128 / 16 * 512 + y % 32 * 16 + x % 16;
}

// I420, or for 10 bit the same with two bytes a sample in the low bits (yuv420p10le); the surface keeps them high (P010)
static void write_i420(const Surface *x, FILE *out) {
    for (int plane = 0; plane < 3; plane++) {
        int w = plane ? (x->width + 1) / 2 : x->width, h = plane ? (x->height + 1) / 2 : x->height, n = x->deep + 1;
        for (int y = 0; y < h; y++)
            for (int i = 0; i < w; i++) {
                int at = (plane ? 2 * i + plane - 1 : i) * n, row = plane ? x->uv_rows + y : y;
                int v = x->out->cpu[ytile(at, row, x->pitch)];
                if (x->deep) v = (v | x->out->cpu[ytile(at + 1, row, x->pitch)] << 8) >> 6;
                if (fputc(v & 255, out) == EOF || (x->deep && fputc(v >> 8, out) == EOF)) die("cannot write output");
            }
    }
}

struct Av1Dec { Av1 p; Surface pool[SURFACES], *slot[AV1_REFS]; Mem *bits; int over; };
static Av1Dec *st;                                       // the stream being decoded

// a surface no reference slot holds, sized for this frame (a buffer of another size is left to the exit of the process)
static Surface *fresh(const Av1Frame *f, int deep) {
    for (int i = 0; i < SURFACES; i++) {
        Surface *x = &st->pool[i];
        int held = 0;
        for (int k = 0; k < AV1_REFS; k++) held |= st->slot[k] == x;
        if (held) continue;
        if (x->width != f->width || x->height != f->height || x->deep != deep) {
            int rows = (f->height + 127) & ~127;                             // whole superblocks
            x->pitch = ((f->width << deep) + 127) & ~127;                    // bytes
            x->deep = deep;
            x->uv_rows = rows;
            release(x->out);
            x->out = mem((size_t)x->pitch * (rows + rows / 2 + 32));
            if (!x->mv) x->mv = mem(1 << 20);
            if (!x->cdf) x->cdf = mem(2 * CDF_BYTES);
        }
        x->width = f->width; x->height = f->height; x->mi_cols = f->mi_cols; x->mi_rows = f->mi_rows;
        x->type = f->type; x->order_hint = f->order_hint;
        x->has_seg = 0;
        memcpy(x->order_hints, f->order_hints, sizeof x->order_hints);
        return x;
    }
    die("out of surfaces");
    return 0;
}

static void check(const Av1 *p) {
    const Av1Frame *f = &p->frame;
    if (f->intrabc || (p->seq.bit_depth != 8 && p->seq.bit_depth != 10) || p->seq.mono || !p->seq.sub_x || !p->seq.sub_y || f->width != f->upscaled_width)
        die("unsupported: only 8 or 10 bit 4:2:0 without superres or intra block copy");
    if (p->tiles != f->tile_cols * f->tile_rows || f->width > 4096 || f->height > 4096) die("unsupported: tiles or size");
}

// the engine: one context of the driver and the buffers every stream shares
static uint8_t *o;
static void *queue;
static Mem *defaults[4], *fence_mem;
static uint32_t marker = MAGIC;
static int frames, quiet, dead, dump;

static void engine_open(int width, int height, const uint8_t *cdf) {
    void *h = dlopen(DRIVER, RTLD_NOW);
    if (!h) die(dlerror());
    int (*create)(void ***, const void *, void *) = (int (*)(void ***, const void *, void *))dlsym(h, "AVD_CreateAVDAccelerator");
    Dl_info info;
    if (!create || !dladdr((void *)create, &info)) die("no driver entry");
    drv = info.dli_fbase;
    if ((uint8_t *)create - drv != AT_CREATE || !starts(AT_CTOR, "\x55\x48\x89\xe5\x41\x56\x53\x49\x89\xfe", 10) ||
        !starts(AT_INIT, "\x55\x48\x89\xe5\x41\x57\x41\x56\x53\x50\x49\x89\xd7", 13) ||
        !starts(AT_EXEC, "\x55\x48\x89\xe5\x41\x57\x41\x56\x41\x55\x41\x54\x53\x48", 14) || !starts(AT_WAIT, "\x55\x48\x89\xe5", 4) ||
        !starts(AT_ALLOC, "\x55\x48\x89\xe5\x41\x57\x41\x56\x41\x55\x41\x54\x53\x50", 14))
        die("this is not the driver build the offsets come from");
    uint8_t params[0x28] = {0}, reply[0x200] = {0};
    void **table = 0;
    if (create(&table, params, reply) || !table) die("no accelerator");
    struct { int32_t service, pad; void *user; } rp = {-1, 0, 0};
    uint8_t *renderer = 0;
    if (((int (*)(uint8_t **, void *))table[1])(&renderer, &rp) || !renderer) die("no renderer");
    static Request q = {.class_ = 1, .type = 0x800, .engine = 0x3e9, .one = 1, .raw = 0x72617762, .count = 1,
                        .fourcc = 0x4e563132, .five = 5};
    q.width = width; q.height = height;
    Request *requests[1] = {&q};
    void *contexts[1] = {0};
    Container c = {1, 0, requests, contexts}, *cp = &c;
    if (((int (*)(void *, Container **))table[3])(renderer, &cp) || !contexts[0]) die("no HEVC context");
    static void *methods[2 + 13];
    for (int i = 2; i < 15; i++) methods[i] = (void *)nothing;
    methods[2 + 6] = (void *)size_of;
    methods[2 + 12] = (void *)fill;
    o = calloc(1, 0x1000);
    ((void (*)(void *))(drv + AT_CTOR))(o);
    *(void ***)o = &methods[2];
    if ((int)((long (*)(void *, void *, void *))(drv + AT_INIT))(o, renderer, &q)) die("no context of our own");
    queue = *(void **)(o + 0x10);
    device = *(void **)(renderer + 0x38);
    if (!queue || !device) die("no queue");

    for (int i = 0; i < 4; i++) {
        defaults[i] = mem(2 * CDF_BYTES);
        memcpy(defaults[i]->cpu, cdf + i * CDF_BYTES, CDF_BYTES);
    }
    scratch_all();
    fence_mem = mem(4096);
}

// decodes the frame the parser just returned (AV1_FRAME) and fills the reference slots; returns its surface
static Surface *decode(Av1 *p, const uint8_t *packet, uint32_t len, int send) {
    const Av1Frame *f = &p->frame;
    check(p);
    Picture pic = {{0}};
    pic.ref[0] = fresh(f, p->seq.bit_depth > 8);
    for (int r = 1; !f->intra && r < 8; r++)
        if (!(pic.ref[r] = st->slot[f->ref_index[r - 1]]) || pic.ref[r]->order_hint != f->order_hints[r])
            die("reference missing, or not the one the parser means");
    // CDF tables to start from: defaults for the quantiser, or what the primary reference frame left
    if (f->primary_ref == 7) pic.cdf_in = defaults[f->base_q <= 20 ? 0 : f->base_q <= 60 ? 1 : f->base_q <= 120 ? 2 : 3];
    else if (st->slot[f->ref_index[f->primary_ref]]) pic.cdf_in = st->slot[f->ref_index[f->primary_ref]]->cdf;
    else die("primary reference never decoded");
    if (!st->bits || st->bits->size < len) { release(st->bits); st->bits = mem((size_t)len * 2 + 65536); }
    memcpy(st->bits->cpu, packet, len);
    pic.bits = st->bits;
    if (f->seg_enabled) {
        Surface *x = pic.ref[0];
        if (!x->seg) x->seg = mem(64 * 64 * 64);                              // a cacheline per superblock, 4096x4096
        if (!f->seg_update_map || f->seg_temporal) {
            const Surface *from = f->primary_ref == 7 ? 0 : st->slot[f->ref_index[f->primary_ref]];
            if (from && from->has_seg && from->mi_cols == x->mi_cols && from->mi_rows == x->mi_rows) pic.seg_in = from->seg;
            else pic.seg_zero = 1;
        }
        // a map that is kept is copied, so that every surface owns its own (the engine has finished with it)
        if (!f->seg_update_map && pic.seg_in) memcpy(x->seg->cpu, pic.seg_in->cpu, x->seg->size);
        else if (!f->seg_update_map) memset(x->seg->cpu, 0, x->seg->size);
        x->has_seg = f->seg_update_map || pic.seg_in != 0;
    }
    // a frame that does not adapt its tables backwards leaves the ones it started from
    if (f->disable_frame_end_update_cdf) memcpy(pic.ref[0]->cdf->cpu, pic.cdf_in->cpu, CDF_BYTES);

    // every tile of a frame takes the same addresses: count them, then fill submissions up to the limit
    used = relocs = 0;
    frame_state(p, &pic);
    tile_batch(p, 0, 0, 0, 0);
    int per_tile = relocs, step = (BIND_MAX - 1) / per_tile;
    if (!quiet) printf("frame %d: type %d %dx%d q %d, %dx%d tiles, order %d, primary %d, mfmv %#x, %d addresses a tile%s\n",
           frames, f->type, f->width, f->height, f->base_q, f->tile_cols, f->tile_rows, f->order_hint, f->primary_ref,
           motion_field_mask(&p->seq, f, &pic), per_tile, f->show ? "" : ", not shown");
    if (send && !quiet) fsync(1);                                              // on disk before the GPU is touched
    for (int start = 0, part = 0; start < p->tiles; start += step, part++) {
        int end = start + step < p->tiles ? start + step : p->tiles;
        used = relocs = filled = 0;
        for (int n = start; n < end; n++) {
            frame_state(p, &pic);
            tile_batch(p, n, part, start, n == end - 1);
        }
        finish_batch(fence_mem, ++marker);
        if (!send) {
            if (!quiet) printf("submission %d: tiles %d..%d, %d dwords, %d addresses (kernel holds %d)\n", part, start, end - 1,
                   used, relocs, KERNEL_BINDS);
            for (int i = 0; dump && i < used; i++) printf("%08x%c", batch[i], i % 8 == 7 || i == used - 1 ? '\n' : ' ');
            continue;
        }
        volatile uint32_t *word = (volatile uint32_t *)fence_mem->cpu;
        uint32_t *fence = 0;
        int r = (int)((long (*)(void *, void *, uint32_t **))(drv + AT_EXEC))(o, 0, &fence);
        if (r || !fence || !filled) { fprintf(stderr, "submit: %d, filled %d\n", r, filled); dead = 1; die("submission refused"); }
        r = ((int (*)(void *, uint32_t, uint32_t, uint32_t))(drv + AT_WAIT))(queue, fence[1], 0, 1000000);
        for (int i = 0; i < 2000 && *word != marker; i++) usleep(1000);
        if (*word != marker) {
            fprintf(stderr, "frame %d submission %d NOT finished (wait %#x)\n", frames, part, r);
            dead = 1;      // never submit again from this process
            die("the video engine did not finish");
        }
    }
    frames++;
    for (int k = 0; k < AV1_REFS; k++) if (f->refresh >> k & 1) st->slot[k] = pic.ref[0];
    return pic.ref[0];
}

// ---- streams inside another program ----------------------------------------------------------------------------
static int open_, dry;

const char *av1dec_start(Av1Dec **out, const uint8_t *cdf, const uint8_t *config, size_t size, int width, int height) {
    *out = 0;
    if (dead) return "the video engine failed earlier in this process";
    if (width < 16 || height < 16 || width > 4096 || height > 4096) return "size";
    Av1Dec *d = calloc(1, sizeof *d);
    if (!d) return "no memory";
    size_t pos = 0;
    const char *why = 0;
    if (size && av1_next(&d->p, config, size, &pos) != AV1_OK) why = "bad configuration record";
    else if (d->p.have_seq && (d->p.seq.film_grain || d->p.seq.superres || d->p.seq.bit_depth > 10 || d->p.seq.mono ||
                               !d->p.seq.sub_x || !d->p.seq.sub_y))
        why = "only 8 or 10 bit 4:2:0 without film grain or superres";
    if (why) { free(d); return why; }
    jmp_buf env;
    if (setjmp(env)) { trap = 0; dead = 1; free(d); return trapped; }
    trap = &env;
    quiet = !getenv("AV1_LOG");
    dry = getenv("AV1_DRY") != 0;
    if (!open_) { engine_open(width, height, cdf); open_ = 1; }
    trap = 0;
    *out = d;
    return 0;
}

const char *av1dec_decode(Av1Dec *d, const uint8_t *packet, size_t len, Av1Picture *out) {
    memset(out, 0, sizeof *out);
    if (d->over || dead) return "no decoder";
    jmp_buf env;
    if (setjmp(env)) { trap = 0; d->over = 1; return trapped; }   // parser and slots are stale now: the stream is over
    trap = &env;
    st = d;
    const Surface *shown = 0, *last = 0;
    for (size_t pos = 0;;) {
        int got = av1_next(&d->p, packet, len, &pos);
        if (got == AV1_OK) break;
        if (got < 0) die("cannot parse, or film grain");
        const Av1Frame *f = &d->p.frame;
        if (got == AV1_SHOWN) {
            Surface *x = d->slot[f->show_index];
            if (!x) die("shows a frame never decoded");
            for (int k = 0; f->type == AV1_KEY && k < AV1_REFS; k++) d->slot[k] = x;
            shown = x;
        } else {
            last = decode(&d->p, packet, (uint32_t)len, !dry);
            if (f->show) shown = last;
        }
        av1_done(&d->p);
    }
    trap = 0;
    const Surface *x = shown ? shown : last;     // a sample with only a hidden frame still gets a picture (as ArcXe)
    if (x) *out = (Av1Picture){x->out->cpu, x->pitch, x->uv_rows, x->width, x->height, x->deep};
    return 0;
}

void av1dec_stop(Av1Dec *d) {
    if (!d) return;
    for (int i = 0; i < SURFACES; i++) { release(d->pool[i].out); release(d->pool[i].mv); release(d->pool[i].cdf); release(d->pool[i].seg); }
    release(d->bits);
    free(d);
    if (!quiet) printf("stream closed: %d buffers, %zu MB held by this process\n", buffers, buffer_bytes >> 20);
}

void av1dec_nv12(const Av1Picture *p, uint8_t *y, size_t y_stride, uint8_t *uv, size_t uv_stride) {
    for (int plane = 0; plane < 2; plane++) {
        int w = (plane ? (p->width + 1) / 2 * 2 : p->width) << p->deep, h = plane ? (p->height + 1) / 2 : p->height;
        for (int row = 0; row < h; row++) {
            uint8_t *to = plane ? uv + row * uv_stride : y + row * y_stride;
            for (int i = 0; i < w; i += 16)      // 16 bytes in a row lie together in a Y tile
                memcpy(to + i, p->base + ytile(i, (plane ? p->uv_rows : 0) + row, p->pitch), w - i < 16 ? w - i : 16);
        }
    }
}

#ifndef AV1DEC_LIB
int main(int argc, char **argv) {
    if (argc < 3) die("usage: av1dec file.ivf cdf.bin [out.yuv [frames]]");
    setvbuf(stdout, 0, _IONBF, 0);
    size_t size, cdf_size;
    uint8_t *ivf = slurp(argv[1], &size), *cdf = slurp(argv[2], &cdf_size);
    if (size < 44 || memcmp(ivf, "DKIF", 4) || cdf_size != 4 * CDF_BYTES) die("not an IVF file and its CDF tables");
    int send = argc >= 4, limit = argc >= 5 ? atoi(argv[4]) : 1 << 30;
    dump = getenv("AV1_DUMP") != 0;
    FILE *out = send ? fopen(argv[3], "wb") : 0;
    if (send && !out) die("cannot write output");
    static Av1 p;                                     // the first frame gives the size the context is made for
    uint32_t len = ivf[32] | ivf[33] << 8 | ivf[34] << 16 | (uint32_t)ivf[35] << 24;
    if (len > size - 44) die("short packet");
    size_t pos = 0;
    if (av1_next(&p, ivf + 44, len, &pos) != AV1_FRAME) die("first packet holds no frame");
    const Av1Frame *first = &p.frame;

    engine_open(first->width, first->height, cdf);
    if (!(st = calloc(1, sizeof *st))) die("no memory");
    int shown = 0;
    memset(&p, 0, sizeof p);
    for (size_t at = 32; at + 12 <= size && shown < limit; at += 12 + len) {
        len = ivf[at] | ivf[at + 1] << 8 | ivf[at + 2] << 16 | (uint32_t)ivf[at + 3] << 24;
        if (len > size - at - 12) die("short packet");
        const uint8_t *packet = ivf + at + 12;
        for (size_t used_bytes = 0; shown < limit;) {
            int got = av1_next(&p, packet, len, &used_bytes);
            if (got == AV1_OK) break;
            if (got < 0) die("cannot parse, or film grain");
            const Av1Frame *f = &p.frame;
            if (got == AV1_SHOWN) {
                Surface *x = st->slot[f->show_index];
                if (!x) die("shows a frame never decoded");
                if (out) write_i420(x, out);
                printf("shown again: slot %d (output %d)\n", f->show_index, shown++);
                for (int k = 0; f->type == AV1_KEY && k < AV1_REFS; k++) st->slot[k] = x;
                av1_done(&p);
                continue;
            }
            Surface *x = decode(&p, packet, len, send);
            if (f->show) { if (out) write_i420(x, out); shown++; }
            av1_done(&p);
        }
    }
    if (out && fclose(out)) die("cannot write output");
    printf("%d frames decoded, %d output%s\n", frames, shown, send ? "" : ", nothing submitted");
    _exit(0);
}
#endif
