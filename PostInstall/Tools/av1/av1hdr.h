// AV1 sequence, frame and tile group headers (AV1 bitstream specification, sections 5.5, 5.9, 5.11 and 7.20): what a
// hardware picture state needs, plus where every tile lies. Large scale tiles are not handled; a frame that applies
// film grain is refused.
#include <stddef.h>
#include <stdint.h>

enum { AV1_KEY, AV1_INTER, AV1_INTRA_ONLY, AV1_SWITCH };
enum { AV1_REFS = 8, AV1_PER_FRAME = 7, AV1_MAX_TILES = 512 };
enum { AV1_OK, AV1_FRAME, AV1_SHOWN, AV1_BAD = -1, AV1_UNSUPPORTED = -2 };

typedef struct {
    int profile, still, reduced;
    int decoder_model, equal_picture_interval, removal_time_bits, presentation_time_bits;
    int op_count, op_idc[32], op_model[32];
    int width_bits, height_bits, max_width, max_height;
    int frame_ids, id_len, delta_id_len;
    int sb128, filter_intra, intra_edge, interintra, masked, warped, dual_filter, order_hint, jnt_comp, ref_mvs;
    int force_screen_content, force_integer_mv, order_hint_bits, superres, cdef, restoration;
    int bit_depth, mono, planes, sub_x, sub_y, color_range, separate_uv_q, film_grain;
} Av1Seq;

typedef struct {                       // what a frame leaves behind for later ones
    int ref_deltas[8], mode_deltas[2];
    int feature_enabled[8][8], feature_data[8][8];
    int32_t gm[8][6];
} Av1Saved;

typedef struct {
    int valid, id, upscaled_width, width, height, render_width, render_height, type, order_hint;
    int order_hints[8];
    Av1Saved saved;
} Av1Ref;

typedef struct {
    int show_existing, show_index, type, intra, show, showable, error_resilient;
    int disable_cdf_update, screen_content, integer_mv, frame_id, size_override, order_hint, primary_ref;
    int refresh, intrabc, ref_index[AV1_PER_FRAME], order_hints[8];
    int width, upscaled_width, height, render_width, render_height, mi_cols, mi_rows, superres_denom;
    int high_precision_mv, interp_filter, motion_switchable, ref_frame_mvs, disable_frame_end_update_cdf;
    int tile_cols, tile_rows, tile_cols_log2, tile_rows_log2, context_tile, tile_size_bytes;
    int col_start[65], row_start[65];                                        // in 4x4 units
    int base_q, dq_y_dc, dq_u_dc, dq_u_ac, dq_v_dc, dq_v_ac, qmatrix, qm_y, qm_u, qm_v;
    int seg_enabled, seg_update_map, seg_temporal, seg_update_data, seg_preskip, seg_last_active;
    int delta_q_present, delta_q_res, delta_lf_present, delta_lf_res, delta_lf_multi;
    int coded_lossless, all_lossless, lossless[8], qindex[8];
    int lf_level[4], lf_sharpness, lf_delta_enabled;
    int cdef_damping, cdef_bits, cdef_y_pri[8], cdef_y_sec[8], cdef_uv_pri[8], cdef_uv_sec[8];
    int lr_type[3], lr_unit_shift, lr_uv_shift;                              // lr_type as coded
    int tx_mode, reference_select, skip_mode_present, skip_mode_frame[2], warped, reduced_tx_set;
    int gm_type[8];
    Av1Saved s;                                                              // loop filter deltas, segmentation, global motion
} Av1Frame;

typedef struct { uint32_t offset, size; int number; } Av1Tile;               // offset from the start of the packet

typedef struct {
    Av1Seq seq;
    int have_seq, in_frame;
    Av1Frame frame;
    Av1Ref ref[AV1_REFS];
    Av1Tile tile[AV1_MAX_TILES];
    int tiles;
    void (*trace)(const char *name, long long value);                        // every syntax element read, may be 0
} Av1;

// Reads OBUs from data[*pos..size). Returns AV1_FRAME when a frame's headers and all its tiles are in p->frame and
// p->tile (call av1_done after decoding it), AV1_SHOWN for show_existing_frame, AV1_OK when the data is used up.
int av1_next(Av1 *p, const uint8_t *data, size_t size, size_t *pos);
// Reference update process: stores the frame just returned in the slots it refreshes.
void av1_done(Av1 *p);
