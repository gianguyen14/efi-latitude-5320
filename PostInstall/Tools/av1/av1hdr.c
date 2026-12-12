// See av1hdr.h. Names follow the specification so that a trace compares with ffmpeg's trace_headers (check.py).
//   clang -O2 -Wall -DAV1HDR_MAIN av1hdr.c -o av1hdr && ./av1hdr file.ivf
#include "av1hdr.h"
#include <string.h>

typedef struct { const uint8_t *d; size_t bits, at; int over; Av1 *p; } Bits;

static uint32_t raw(Bits *b, int n) {
    uint32_t v = 0;
    while (n--) {
        if (b->at >= b->bits) { b->over = 1; return 0; }
        v = v << 1 | ((b->d[b->at >> 3] >> (7 - (b->at & 7))) & 1);
        b->at++;
    }
    return v;
}
static void note(Bits *b, const char *name, long long v) { if (b->p->trace) b->p->trace(name, v); }
static uint32_t f(Bits *b, const char *name, int n) { uint32_t v = raw(b, n); note(b, name, v); return v; }
static int su(Bits *b, const char *name, int n) {
    int v = (int)raw(b, n), sign = 1 << (n - 1);
    if (v & sign) v -= 2 * sign;
    note(b, name, v);
    return v;
}
static uint32_t ns(Bits *b, const char *name, uint32_t n) {
    int w = 32 - __builtin_clz(n);
    uint32_t m = (1u << w) - n, v = raw(b, w - 1);
    if (v >= m) v = (v << 1) - m + raw(b, 1);
    note(b, name, v);
    return v;
}
static uint32_t uvlc(Bits *b, const char *name) {
    int zeros = 0;
    while (zeros < 32 && !raw(b, 1) && !b->over) zeros++;
    uint32_t v = zeros >= 32 ? 0xffffffffu : raw(b, zeros) + (1u << zeros) - 1;
    note(b, name, v);
    return v;
}
static int clip(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }
static int min(int a, int b) { return a < b ? a : b; }
static int max(int a, int b) { return a > b ? a : b; }

static int sequence_header(Bits *b) {
    Av1Seq s;
    memset(&s, 0, sizeof s);
    s.profile = f(b, "seq_profile", 3);
    s.still = f(b, "still_picture", 1);
    s.reduced = f(b, "reduced_still_picture_header", 1);
    if (s.profile > 2) return AV1_BAD;
    if (s.reduced) {
        f(b, "seq_level_idx", 5);
    } else {
        int delay_bits = 0, display_delay;
        if (f(b, "timing_info_present_flag", 1)) {
            f(b, "num_units_in_display_tick", 32);
            f(b, "time_scale", 32);
            s.equal_picture_interval = f(b, "equal_picture_interval", 1);
            if (s.equal_picture_interval) uvlc(b, "num_ticks_per_picture_minus_1");
            s.decoder_model = f(b, "decoder_model_info_present_flag", 1);
            if (s.decoder_model) {
                delay_bits = f(b, "buffer_delay_length_minus_1", 5) + 1;
                f(b, "num_units_in_decoding_tick", 32);
                s.removal_time_bits = f(b, "buffer_removal_time_length_minus_1", 5) + 1;
                s.presentation_time_bits = f(b, "frame_presentation_time_length_minus_1", 5) + 1;
            }
        }
        display_delay = f(b, "initial_display_delay_present_flag", 1);
        s.op_count = f(b, "operating_points_cnt_minus_1", 5) + 1;
        for (int i = 0; i < s.op_count; i++) {
            s.op_idc[i] = f(b, "operating_point_idc", 12);
            if (f(b, "seq_level_idx", 5) > 7) f(b, "seq_tier", 1);
            if (s.decoder_model && (s.op_model[i] = f(b, "decoder_model_present_for_this_op", 1))) {
                f(b, "decoder_buffer_delay", delay_bits);
                f(b, "encoder_buffer_delay", delay_bits);
                f(b, "low_delay_mode_flag", 1);
            }
            if (display_delay && f(b, "initial_display_delay_present_for_this_op", 1))
                f(b, "initial_display_delay_minus_1", 4);
        }
    }
    s.width_bits = f(b, "frame_width_bits_minus_1", 4) + 1;
    s.height_bits = f(b, "frame_height_bits_minus_1", 4) + 1;
    s.max_width = f(b, "max_frame_width_minus_1", s.width_bits) + 1;
    s.max_height = f(b, "max_frame_height_minus_1", s.height_bits) + 1;
    if (!s.reduced) s.frame_ids = f(b, "frame_id_numbers_present_flag", 1);
    if (s.frame_ids) {
        s.delta_id_len = f(b, "delta_frame_id_length_minus_2", 4) + 2;
        s.id_len = f(b, "additional_frame_id_length_minus_1", 3) + 1 + s.delta_id_len;
        if (s.id_len > 16) return AV1_BAD;
    }
    s.sb128 = f(b, "use_128x128_superblock", 1);
    s.filter_intra = f(b, "enable_filter_intra", 1);
    s.intra_edge = f(b, "enable_intra_edge_filter", 1);
    s.force_screen_content = s.force_integer_mv = 2;
    if (!s.reduced) {
        s.interintra = f(b, "enable_interintra_compound", 1);
        s.masked = f(b, "enable_masked_compound", 1);
        s.warped = f(b, "enable_warped_motion", 1);
        s.dual_filter = f(b, "enable_dual_filter", 1);
        s.order_hint = f(b, "enable_order_hint", 1);
        if (s.order_hint) {
            s.jnt_comp = f(b, "enable_jnt_comp", 1);
            s.ref_mvs = f(b, "enable_ref_frame_mvs", 1);
        }
        if (!f(b, "seq_choose_screen_content_tools", 1)) s.force_screen_content = f(b, "seq_force_screen_content_tools", 1);
        if (s.force_screen_content > 0 && !f(b, "seq_choose_integer_mv", 1))
            s.force_integer_mv = f(b, "seq_force_integer_mv", 1);
        if (s.order_hint) s.order_hint_bits = f(b, "order_hint_bits_minus_1", 3) + 1;
    }
    s.superres = f(b, "enable_superres", 1);
    s.cdef = f(b, "enable_cdef", 1);
    s.restoration = f(b, "enable_restoration", 1);

    int high = f(b, "high_bitdepth", 1);
    s.bit_depth = high ? 10 : 8;
    if (s.profile == 2 && high && f(b, "twelve_bit", 1)) s.bit_depth = 12;
    if (s.profile != 1) s.mono = f(b, "mono_chrome", 1);
    s.planes = s.mono ? 1 : 3;
    int primaries = 2, transfer = 2, matrix = 2;
    if (f(b, "color_description_present_flag", 1)) {
        primaries = f(b, "color_primaries", 8);
        transfer = f(b, "transfer_characteristics", 8);
        matrix = f(b, "matrix_coefficients", 8);
    }
    s.sub_x = s.sub_y = 1;
    if (s.mono) {
        s.color_range = f(b, "color_range", 1);
    } else {
        if (primaries == 1 && transfer == 13 && matrix == 0) {
            s.color_range = 1;
            s.sub_x = s.sub_y = 0;
        } else {
            s.color_range = f(b, "color_range", 1);
            if (s.profile == 1) s.sub_x = s.sub_y = 0;
            else if (s.profile == 2) {
                if (s.bit_depth == 12) {
                    s.sub_x = f(b, "subsampling_x", 1);
                    s.sub_y = s.sub_x ? f(b, "subsampling_y", 1) : 0;
                } else s.sub_y = 0;
            }
            if (s.sub_x && s.sub_y) f(b, "chroma_sample_position", 2);
        }
        s.separate_uv_q = f(b, "separate_uv_delta_q", 1);
    }
    s.film_grain = f(b, "film_grain_params_present", 1);
    if (b->over) return AV1_BAD;
    b->p->seq = s;
    b->p->have_seq = 1;
    return AV1_OK;
}

static int relative_dist(const Av1Seq *s, int a, int c) {
    if (!s->order_hint) return 0;
    int d = a - c, m = 1 << (s->order_hint_bits - 1);
    return (d & (m - 1)) - (d & m);
}

static void past_independence(Av1Saved *s) {
    static const int deltas[8] = {1, 0, 0, 0, -1, 0, -1, -1};
    memset(s, 0, sizeof *s);
    memcpy(s->ref_deltas, deltas, sizeof deltas);
    for (int r = 0; r < 8; r++) s->gm[r][2] = s->gm[r][5] = 1 << 16;
}

static void superres_and_size(Bits *b) {
    Av1Frame *h = &b->p->frame;
    h->superres_denom = 8;
    if (b->p->seq.superres && f(b, "use_superres", 1)) h->superres_denom = f(b, "coded_denom", 3) + 9;
    h->upscaled_width = h->width;
    h->width = (h->upscaled_width * 8 + h->superres_denom / 2) / h->superres_denom;
    h->mi_cols = 2 * ((h->width + 7) >> 3);
    h->mi_rows = 2 * ((h->height + 7) >> 3);
}

static void frame_and_render_size(Bits *b) {
    Av1Frame *h = &b->p->frame;
    const Av1Seq *s = &b->p->seq;
    if (h->size_override) {
        h->width = f(b, "frame_width_minus_1", s->width_bits) + 1;
        h->height = f(b, "frame_height_minus_1", s->height_bits) + 1;
    } else {
        h->width = s->max_width;
        h->height = s->max_height;
    }
    superres_and_size(b);
    if (f(b, "render_and_frame_size_different", 1)) {
        h->render_width = f(b, "render_width_minus_1", 16) + 1;
        h->render_height = f(b, "render_height_minus_1", 16) + 1;
    } else {
        h->render_width = h->upscaled_width;
        h->render_height = h->height;
    }
}

static void size_with_refs(Bits *b) {
    Av1Frame *h = &b->p->frame;
    for (int i = 0; i < AV1_PER_FRAME; i++)
        if (f(b, "found_ref", 1)) {
            const Av1Ref *r = &b->p->ref[h->ref_index[i]];
            h->width = r->upscaled_width;
            h->height = r->height;
            h->render_width = r->render_width;
            h->render_height = r->render_height;
            superres_and_size(b);
            return;
        }
    frame_and_render_size(b);
}

// 7.8: the five references the stream does not name, picked by order hint
static void set_frame_refs(Av1 *p, int last, int gold) {
    Av1Frame *h = &p->frame;
    int used[AV1_REFS] = {0}, shifted[AV1_REFS], cur = 1 << (p->seq.order_hint_bits - 1);
    for (int i = 0; i < AV1_PER_FRAME; i++) h->ref_index[i] = -1;
    h->ref_index[0] = last;                                             // LAST
    h->ref_index[3] = gold;                                             // GOLDEN
    used[last] = used[gold] = 1;
    for (int i = 0; i < AV1_REFS; i++) shifted[i] = cur + relative_dist(&p->seq, p->ref[i].order_hint, h->order_hint);
    static const struct { int ref, backward, latest; } pick[] = {{6, 1, 1}, {4, 1, 0}, {5, 1, 0}};  // ALTREF, BWD, ALT2
    for (int k = 0; k < 3; k++) {
        int found = -1, best = 0;
        for (int i = 0; i < AV1_REFS; i++)
            if (!used[i] && shifted[i] >= cur &&
                (found < 0 || (pick[k].latest ? shifted[i] >= best : shifted[i] < best))) found = i, best = shifted[i];
        if (found >= 0) h->ref_index[pick[k].ref] = found, used[found] = 1;
    }
    static const int forward[] = {1, 2, 4, 5, 6};                       // LAST2, LAST3, BWD, ALT2, ALTREF
    for (int k = 0; k < 5; k++) {
        if (h->ref_index[forward[k]] >= 0) continue;
        int found = -1, best = 0;
        for (int i = 0; i < AV1_REFS; i++)
            if (!used[i] && shifted[i] < cur && (found < 0 || shifted[i] >= best)) found = i, best = shifted[i];
        if (found >= 0) h->ref_index[forward[k]] = found, used[found] = 1;
    }
    int found = -1, best = 0;
    for (int i = 0; i < AV1_REFS; i++)
        if (found < 0 || shifted[i] < best) found = i, best = shifted[i];
    for (int i = 0; i < AV1_PER_FRAME; i++)
        if (h->ref_index[i] < 0) h->ref_index[i] = found;
}

static int tile_log2(int block, int target) { int k = 0; while ((block << k) < target) k++; return k; }

// one dimension of tile_info(); returns the number of tiles, *widest in superblocks
static int tile_spans(Bits *b, int uniform, int *log2, int lo, int hi, int sbs, int shift, int mi, int limit,
                      int *start, int *widest, const char *inc, const char *explicit_) {
    int n = 0;
    if (uniform) {
        int k = lo, read = 0;
        while (k < hi) { read = 1; if (!raw(b, 1)) break; k++; }
        if (read) note(b, inc, k);
        *log2 = k;
        int size = (sbs + (1 << k) - 1) >> k;
        for (int at = 0; at < sbs && n < 64; at += size) start[n++] = at << shift;
    } else {
        *widest = 0;
        for (int at = 0; at < sbs && n < 64;) {
            start[n++] = at << shift;
            int size = ns(b, explicit_, min(sbs - at, limit)) + 1;
            *widest = max(*widest, size);
            at += size;
        }
        *log2 = tile_log2(1, n);
    }
    start[n] = mi;
    return n;
}

static void tile_info(Bits *b) {
    Av1Frame *h = &b->p->frame;
    int shift = b->p->seq.sb128 ? 5 : 4, size = shift + 2;
    int cols = (h->mi_cols + (1 << shift) - 1) >> shift, rows = (h->mi_rows + (1 << shift) - 1) >> shift;
    int max_width = 4096 >> size, max_area = (4096 * 2304) >> (2 * size);
    int min_cols = tile_log2(max_width, cols), max_cols = tile_log2(1, min(cols, 64)), max_rows = tile_log2(1, min(rows, 64));
    int min_tiles = max(min_cols, tile_log2(max_area, rows * cols)), widest = 1;
    int uniform = f(b, "uniform_tile_spacing_flag", 1);
    h->tile_cols = tile_spans(b, uniform, &h->tile_cols_log2, min_cols, max_cols, cols, shift, h->mi_cols, max_width,
                              h->col_start, &widest, "tile_cols_log2", "width_in_sbs_minus_1");
    int area = min_tiles > 0 ? (rows * cols) >> (min_tiles + 1) : rows * cols;
    h->tile_rows = tile_spans(b, uniform, &h->tile_rows_log2, max(min_tiles - h->tile_cols_log2, 0), max_rows, rows, shift,
                              h->mi_rows, max(area / max(widest, 1), 1), h->row_start, &widest,
                              "tile_rows_log2", "height_in_sbs_minus_1");
    h->context_tile = 0;
    h->tile_size_bytes = 4;
    if (h->tile_cols_log2 || h->tile_rows_log2) {
        h->context_tile = f(b, "context_update_tile_id", h->tile_rows_log2 + h->tile_cols_log2);
        h->tile_size_bytes = f(b, "tile_size_bytes_minus_1", 2) + 1;
    }
}

static int delta_q(Bits *b, const char *coded, const char *value) { return f(b, coded, 1) ? su(b, value, 7) : 0; }
#define DQ(x) delta_q(b, #x ".delta_coded", #x ".delta_q")

static void quantization_and_segmentation(Bits *b) {
    Av1Frame *h = &b->p->frame;
    const Av1Seq *s = &b->p->seq;
    h->base_q = f(b, "base_q_idx", 8);
    h->dq_y_dc = DQ(delta_q_y_dc);
    if (s->planes > 1) {
        int differ = s->separate_uv_q ? f(b, "diff_uv_delta", 1) : 0;
        h->dq_u_dc = DQ(delta_q_u_dc);
        h->dq_u_ac = DQ(delta_q_u_ac);
        h->dq_v_dc = differ ? DQ(delta_q_v_dc) : h->dq_u_dc;
        h->dq_v_ac = differ ? DQ(delta_q_v_ac) : h->dq_u_ac;
    }
    if ((h->qmatrix = f(b, "using_qmatrix", 1))) {
        h->qm_y = f(b, "qm_y", 4);
        h->qm_u = f(b, "qm_u", 4);
        h->qm_v = s->separate_uv_q ? f(b, "qm_v", 4) : h->qm_u;
    }

    static const int bits[8] = {8, 6, 6, 6, 6, 3, 0, 0}, limit[8] = {255, 63, 63, 63, 63, 7, 0, 0};
    if ((h->seg_enabled = f(b, "segmentation_enabled", 1))) {
        h->seg_update_map = h->seg_update_data = 1;
        if (h->primary_ref != 7) {
            h->seg_update_map = f(b, "segmentation_update_map", 1);
            if (h->seg_update_map) h->seg_temporal = f(b, "segmentation_temporal_update", 1);
            h->seg_update_data = f(b, "segmentation_update_data", 1);
        }
        if (h->seg_update_data)
            for (int i = 0; i < 8; i++)
                for (int j = 0; j < 8; j++) {
                    int value = 0;
                    h->s.feature_enabled[i][j] = f(b, "feature_enabled", 1);
                    if (h->s.feature_enabled[i][j] && bits[j])
                        value = j < 5 ? clip(su(b, "feature_value", bits[j] + 1), -limit[j], limit[j])
                                      : clip(f(b, "feature_value", bits[j]), 0, limit[j]);
                    h->s.feature_data[i][j] = value;
                }
    } else {
        memset(h->s.feature_enabled, 0, sizeof h->s.feature_enabled);
        memset(h->s.feature_data, 0, sizeof h->s.feature_data);
    }
    for (int i = 0; i < 8; i++)
        for (int j = 0; j < 8; j++)
            if (h->s.feature_enabled[i][j]) {
                h->seg_last_active = i;
                if (j >= 5) h->seg_preskip = 1;
            }

    if (h->base_q > 0) h->delta_q_present = f(b, "delta_q_present", 1);
    if (h->delta_q_present) {
        h->delta_q_res = f(b, "delta_q_res", 2);
        if (!h->intrabc) h->delta_lf_present = f(b, "delta_lf_present", 1);
        if (h->delta_lf_present) {
            h->delta_lf_res = f(b, "delta_lf_res", 2);
            h->delta_lf_multi = f(b, "delta_lf_multi", 1);
        }
    }

    h->coded_lossless = 1;
    for (int i = 0; i < 8; i++) {
        h->qindex[i] = h->seg_enabled && h->s.feature_enabled[i][0] ? clip(h->base_q + h->s.feature_data[i][0], 0, 255)
                                                                   : h->base_q;
        h->lossless[i] = !h->qindex[i] && !h->dq_y_dc && !h->dq_u_ac && !h->dq_u_dc && !h->dq_v_ac && !h->dq_v_dc;
        if (!h->lossless[i]) h->coded_lossless = 0;
    }
    h->all_lossless = h->coded_lossless && h->width == h->upscaled_width;
}

static void filters(Bits *b) {
    Av1Frame *h = &b->p->frame;
    const Av1Seq *s = &b->p->seq;
    if (h->coded_lossless || h->intrabc) {
        static const int deltas[8] = {1, 0, 0, 0, -1, 0, -1, -1};
        memcpy(h->s.ref_deltas, deltas, sizeof deltas);
        h->s.mode_deltas[0] = h->s.mode_deltas[1] = 0;
    } else {
        h->lf_level[0] = f(b, "loop_filter_level", 6);
        h->lf_level[1] = f(b, "loop_filter_level", 6);
        if (s->planes > 1 && (h->lf_level[0] || h->lf_level[1])) {
            h->lf_level[2] = f(b, "loop_filter_level", 6);
            h->lf_level[3] = f(b, "loop_filter_level", 6);
        }
        h->lf_sharpness = f(b, "loop_filter_sharpness", 3);
        if ((h->lf_delta_enabled = f(b, "loop_filter_delta_enabled", 1)) && f(b, "loop_filter_delta_update", 1)) {
            for (int i = 0; i < 8; i++)
                if (f(b, "update_ref_delta", 1)) h->s.ref_deltas[i] = su(b, "loop_filter_ref_deltas", 7);
            for (int i = 0; i < 2; i++)
                if (f(b, "update_mode_delta", 1)) h->s.mode_deltas[i] = su(b, "loop_filter_mode_deltas", 7);
        }
    }

    h->cdef_damping = 3;
    if (!h->coded_lossless && !h->intrabc && s->cdef) {
        h->cdef_damping = f(b, "cdef_damping_minus_3", 2) + 3;
        h->cdef_bits = f(b, "cdef_bits", 2);
        for (int i = 0; i < 1 << h->cdef_bits; i++) {
            h->cdef_y_pri[i] = f(b, "cdef_y_pri_strength", 4);
            h->cdef_y_sec[i] = f(b, "cdef_y_sec_strength", 2);
            if (s->planes > 1) {
                h->cdef_uv_pri[i] = f(b, "cdef_uv_pri_strength", 4);
                h->cdef_uv_sec[i] = f(b, "cdef_uv_sec_strength", 2);
            }
        }
    }

    if (!h->all_lossless && !h->intrabc && s->restoration) {
        int any = 0, chroma = 0;
        for (int i = 0; i < s->planes; i++)
            if ((h->lr_type[i] = f(b, "lr_type", 2))) any = 1, chroma |= i > 0;
        if (any) {
            int k = raw(b, 1);
            if (s->sb128) k++;
            else if (k) k += raw(b, 1);
            note(b, "lr_unit_shift", h->lr_unit_shift = k);
            if (s->sub_x && s->sub_y && chroma) h->lr_uv_shift = f(b, "lr_uv_shift", 1);
        }
    }
}

static void modes(Bits *b) {
    Av1Frame *h = &b->p->frame;
    const Av1Seq *s = &b->p->seq;
    if (!h->coded_lossless) {
        h->tx_mode = raw(b, 1) ? 2 : 1;
        note(b, "tx_mode", h->tx_mode);
    }
    if (!h->intra) h->reference_select = f(b, "reference_select", 1);
    if (!h->intra && h->reference_select && s->order_hint) {
        int fwd = -1, bwd = -1, fwd_hint = 0, bwd_hint = 0;
        for (int i = 0; i < AV1_PER_FRAME; i++) {
            int hint = b->p->ref[h->ref_index[i]].order_hint, d = relative_dist(s, hint, h->order_hint);
            if (d < 0 && (fwd < 0 || relative_dist(s, hint, fwd_hint) > 0)) fwd = i, fwd_hint = hint;
            else if (d > 0 && (bwd < 0 || relative_dist(s, hint, bwd_hint) < 0)) bwd = i, bwd_hint = hint;
        }
        int other = bwd;
        if (fwd >= 0 && bwd < 0) {
            int hint2 = 0;
            for (int i = 0; i < AV1_PER_FRAME; i++) {
                int hint = b->p->ref[h->ref_index[i]].order_hint;
                if (relative_dist(s, hint, fwd_hint) < 0 && (other < 0 || relative_dist(s, hint, hint2) > 0))
                    other = i, hint2 = hint;
            }
        }
        if (fwd >= 0 && other >= 0) {
            h->skip_mode_frame[0] = 1 + min(fwd, other);
            h->skip_mode_frame[1] = 1 + max(fwd, other);
            h->skip_mode_present = f(b, "skip_mode_present", 1);
        }
    }
    if (!h->intra && !h->error_resilient && s->warped) h->warped = f(b, "allow_warped_motion", 1);
    h->reduced_tx_set = f(b, "reduced_tx_set", 1);
}

static int subexp(Bits *b, int n) {
    for (int i = 0, mk = 0;; i++) {
        int bits = i ? 3 + i - 1 : 3, a = 1 << bits;
        if (n <= mk + 3 * a) return ns(b, "subexp_final_bits", n - mk) + mk;
        if (!f(b, "subexp_more_bits", 1)) return f(b, "subexp_bits", bits) + mk;
        mk += a;
    }
}
static int recenter(int r, int v) { return v > 2 * r ? v : v & 1 ? r - ((v + 1) >> 1) : r + (v >> 1); }

static void global_motion(Bits *b, const int32_t prev[8][6]) {
    Av1Frame *h = &b->p->frame;
    for (int r = 0; r < 8; r++)
        for (int i = 0; i < 6; i++) h->s.gm[r][i] = i % 3 == 2 ? 1 << 16 : 0;
    if (h->intra) return;
    for (int r = 1; r < 8; r++) {
        int type = 0;                                       // identity, translation, rotzoom, affine
        if (f(b, "is_global", 1)) type = f(b, "is_rot_zoom", 1) ? 2 : f(b, "is_translation", 1) ? 1 : 3;
        h->gm_type[r] = type;
        static const int order[6] = {2, 3, 4, 5, 0, 1};
        for (int k = 0; k < 6; k++) {
            int i = order[k];
            if (i >= 2 ? type < 2 || (i >= 4 && type != 3) : type < 1) {
                if (type == 2 && i == 4) h->s.gm[r][4] = -h->s.gm[r][3];
                if (type == 2 && i == 5) h->s.gm[r][5] = h->s.gm[r][2];
                continue;
            }
            int abs_bits = 12, prec = 15;
            if (i < 2) {
                abs_bits = type == 1 ? 9 - !h->high_precision_mv : 12;
                prec = type == 1 ? 3 - !h->high_precision_mv : 6;
            }
            int down = 16 - prec, one = i % 3 == 2, mx = 1 << abs_bits;
            int low = -mx, n = 2 * mx + 1, ref = (prev[r][i] >> down) - (one ? 1 << prec : 0) - low;
            int v = subexp(b, n);
            v = 2 * ref <= n ? recenter(ref, v) : n - 1 - recenter(n - 1 - ref, v);
            h->s.gm[r][i] = (v + low) * (1 << down) + (one ? 1 << 16 : 0);
        }
    }
}

static int frame_header(Bits *b, int temporal_id, int spatial_id) {
    Av1 *p = b->p;
    const Av1Seq *s = &p->seq;
    Av1Frame *h = &p->frame;
    memset(h, 0, sizeof *h);
    h->primary_ref = 7;
    if (s->reduced) {
        h->type = AV1_KEY;
        h->show = 1;
    } else {
        if ((h->show_existing = f(b, "show_existing_frame", 1))) {
            h->show_index = f(b, "frame_to_show_map_idx", 3);
            if (s->decoder_model && !s->equal_picture_interval) f(b, "frame_presentation_time", s->presentation_time_bits);
            if (s->frame_ids) f(b, "display_frame_id", s->id_len);
            const Av1Ref *r = &p->ref[h->show_index];
            if (!r->valid) return AV1_BAD;
            h->type = r->type;
            if (h->type == AV1_KEY) {                       // 7.21: the shown key frame becomes the current frame
                h->refresh = 0xff;
                h->frame_id = r->id;
                h->upscaled_width = r->upscaled_width;
                h->width = r->width;
                h->height = r->height;
                h->render_width = r->render_width;
                h->render_height = r->render_height;
                h->order_hint = r->order_hint;
                memcpy(h->order_hints, r->order_hints, sizeof h->order_hints);
                h->s = r->saved;
            }
            return AV1_SHOWN;
        }
        h->type = f(b, "frame_type", 2);
        h->show = f(b, "show_frame", 1);
        if (h->show && s->decoder_model && !s->equal_picture_interval)
            f(b, "frame_presentation_time", s->presentation_time_bits);
        h->showable = h->show ? h->type != AV1_KEY : f(b, "showable_frame", 1);
        h->error_resilient = h->type == AV1_SWITCH || (h->type == AV1_KEY && h->show) ? 1 : f(b, "error_resilient_mode", 1);
    }
    h->intra = h->type == AV1_KEY || h->type == AV1_INTRA_ONLY;
    if (h->type == AV1_KEY && h->show)
        for (int i = 0; i < AV1_REFS; i++) p->ref[i].valid = p->ref[i].order_hint = 0;
    h->disable_cdf_update = f(b, "disable_cdf_update", 1);
    h->screen_content = s->force_screen_content == 2 ? f(b, "allow_screen_content_tools", 1) : s->force_screen_content;
    if (h->screen_content)
        h->integer_mv = s->force_integer_mv == 2 ? f(b, "force_integer_mv", 1) : s->force_integer_mv;
    if (h->intra) h->integer_mv = 1;
    if (s->frame_ids) h->frame_id = f(b, "current_frame_id", s->id_len);
    h->size_override = h->type == AV1_SWITCH ? 1 : s->reduced ? 0 : f(b, "frame_size_override_flag", 1);
    h->order_hint = f(b, "order_hint", s->order_hint_bits);
    if (!h->intra && !h->error_resilient) h->primary_ref = f(b, "primary_ref_frame", 3);
    if (s->decoder_model && f(b, "buffer_removal_time_present_flag", 1))
        for (int i = 0; i < s->op_count; i++)
            if (s->op_model[i]) {
                int idc = s->op_idc[i];
                if (!idc || ((idc >> temporal_id & 1) && (idc >> (spatial_id + 8) & 1)))
                    f(b, "buffer_removal_time", s->removal_time_bits);
            }
    h->refresh = h->type == AV1_SWITCH || (h->type == AV1_KEY && h->show) ? 0xff : f(b, "refresh_frame_flags", 8);
    if ((!h->intra || h->refresh != 0xff) && h->error_resilient && s->order_hint)
        for (int i = 0; i < AV1_REFS; i++) {
            int hint = f(b, "ref_order_hint", s->order_hint_bits);
            if (hint != p->ref[i].order_hint) p->ref[i].valid = 0, p->ref[i].order_hint = hint;
        }

    if (h->intra) {
        frame_and_render_size(b);
        if (h->screen_content && h->upscaled_width == h->width) h->intrabc = f(b, "allow_intrabc", 1);
    } else {
        int shorthand = s->order_hint ? f(b, "frame_refs_short_signaling", 1) : 0;
        if (shorthand) {
            int last = f(b, "last_frame_idx", 3), gold = f(b, "golden_frame_idx", 3);
            set_frame_refs(p, last, gold);
        }
        for (int i = 0; i < AV1_PER_FRAME; i++) {
            if (!shorthand) h->ref_index[i] = f(b, "ref_frame_idx", 3);
            if (!p->ref[h->ref_index[i]].valid) return AV1_BAD;
            if (s->frame_ids) f(b, "delta_frame_id_minus1", s->delta_id_len);
        }
        if (h->size_override && !h->error_resilient) size_with_refs(b);
        else frame_and_render_size(b);
        if (!h->integer_mv) h->high_precision_mv = f(b, "allow_high_precision_mv", 1);
        h->interp_filter = f(b, "is_filter_switchable", 1) ? 4 : f(b, "interpolation_filter", 2);
        h->motion_switchable = f(b, "is_motion_mode_switchable", 1);
        if (!h->error_resilient && s->ref_mvs) h->ref_frame_mvs = f(b, "use_ref_frame_mvs", 1);
        for (int i = 0; i < AV1_PER_FRAME; i++) h->order_hints[1 + i] = p->ref[h->ref_index[i]].order_hint;
    }
    h->disable_frame_end_update_cdf = s->reduced || h->disable_cdf_update ? 1 : f(b, "disable_frame_end_update_cdf", 1);

    int32_t prev_gm[8][6];
    past_independence(&h->s);
    if (h->primary_ref != 7) h->s = p->ref[h->ref_index[h->primary_ref]].saved;
    memcpy(prev_gm, h->s.gm, sizeof prev_gm);

    if (!h->width || !h->height || h->width > 8192 || h->height > 8192) return AV1_BAD;
    tile_info(b);
    if (h->tile_cols * h->tile_rows > AV1_MAX_TILES) return AV1_UNSUPPORTED;
    quantization_and_segmentation(b);
    filters(b);
    modes(b);
    global_motion(b, (const int32_t (*)[6])prev_gm);
    if (s->film_grain && (h->show || h->showable) && f(b, "apply_grain", 1)) return AV1_UNSUPPORTED;
    return b->over ? AV1_BAD : AV1_OK;
}

static int tile_group(Bits *b, size_t base) {
    Av1 *p = b->p;
    const Av1Frame *h = &p->frame;
    int count = h->tile_cols * h->tile_rows, bits = h->tile_cols_log2 + h->tile_rows_log2, first = 0, last = count - 1;
    if (count > 1 && f(b, "tile_start_and_end_present_flag", 1)) {
        first = f(b, "tg_start", bits);
        last = f(b, "tg_end", bits);
    }
    if (b->over || first != p->tiles || last < first || last >= count) return AV1_BAD;
    size_t at = (b->at + 7) >> 3, end = b->bits >> 3;
    for (int n = first; n <= last; n++) {
        size_t size = end - at;
        if (n != last) {
            if (end - at < (size_t)h->tile_size_bytes) return AV1_BAD;
            uint64_t v = 0;
            for (int i = 0; i < h->tile_size_bytes; i++) v |= (uint64_t)b->d[at + i] << (8 * i);
            at += h->tile_size_bytes;
            if (v + 1 > end - at) return AV1_BAD;
            size = v + 1;
        }
        if (!size) return AV1_BAD;
        p->tile[p->tiles++] = (Av1Tile){(uint32_t)(base + at), (uint32_t)size, n};
        at += size;
    }
    return p->tiles == count ? AV1_FRAME : AV1_OK;
}

int av1_next(Av1 *p, const uint8_t *data, size_t size, size_t *pos) {
    while (*pos < size) {
        size_t at = *pos;
        int head = data[at++], type = head >> 3 & 15, temporal = 0, spatial = 0;
        if (head & 0x80) return AV1_BAD;
        if (head & 4) {
            if (at >= size) return AV1_BAD;
            temporal = data[at] >> 5;
            spatial = data[at++] >> 3 & 3;
        }
        uint64_t length = size - at;
        if (head & 2) {
            length = 0;
            for (int i = 0;; i++) {
                if (at >= size || i == 8) return AV1_BAD;
                int c = data[at++];
                length |= (uint64_t)(c & 0x7f) << (7 * i);
                if (!(c & 0x80)) break;
            }
        }
        if (length > size - at) return AV1_BAD;
        *pos = at + length;
        Bits b = {data + at, length * 8, 0, 0, p};
        int r = AV1_OK;
        if (type == 1) {                                                    // sequence header
            r = sequence_header(&b);
        } else if (type == 3 || type == 6) {                                // frame header, frame
            if (!p->have_seq) return AV1_BAD;
            if (p->in_frame) { if (type == 6) return AV1_BAD; continue; }   // a repeated frame header
            p->tiles = 0;
            r = frame_header(&b, temporal, spatial);
            if (r == AV1_SHOWN) return r;
            if (r) return r;
            p->in_frame = 1;
            if (type == 6) {
                size_t used = (b.at + 7) >> 3;
                Bits t = {data + at + used, (length - used) * 8, 0, 0, p};
                r = tile_group(&t, at + used);
            }
        } else if (type == 4) {                                             // tile group
            if (!p->in_frame) return AV1_BAD;
            r = tile_group(&b, at);
        }
        if (r) return r;
    }
    return AV1_OK;
}

void av1_done(Av1 *p) {
    const Av1Frame *h = &p->frame;
    for (int i = 0; i < AV1_REFS; i++)
        if (h->refresh >> i & 1) {
            Av1Ref *r = &p->ref[i];
            *r = (Av1Ref){1, h->frame_id, h->upscaled_width, h->width, h->height, h->render_width, h->render_height,
                          h->type, h->order_hint, {0}, h->s};
            memcpy(r->order_hints, h->order_hints, sizeof r->order_hints);
        }
    p->in_frame = 0;
}

#ifdef AV1HDR_MAIN
#include <stdio.h>
#include <stdlib.h>

static void print(const char *name, long long v) { printf("%s %lld\n", name, v); }

int main(int argc, char **argv) {
    FILE *in = argc > 1 ? fopen(argv[1], "rb") : 0;
    uint8_t head[32];
    if (!in || fread(head, 1, 32, in) != 32 || memcmp(head, "DKIF", 4)) { fprintf(stderr, "usage: av1hdr file.ivf\n"); return 2; }
    static Av1 p;
    p.trace = print;
    int frames = 0, shown = 0, tiles = 0, packets = 0;
    while (fread(head, 1, 12, in) == 12) {
        uint32_t n = head[0] | head[1] << 8 | head[2] << 16 | (uint32_t)head[3] << 24;
        uint8_t *d = n && n < 1u << 26 ? malloc(n) : 0;
        if (!d || fread(d, 1, n, in) != n) { fprintf(stderr, "packet %d: cut short\n", packets); return 1; }
        for (size_t pos = 0;;) {
            int r = av1_next(&p, d, n, &pos);
            if (r == AV1_OK) break;
            if (r < 0) { fprintf(stderr, "packet %d: error %d\n", packets, r); return 1; }
            if (r == AV1_FRAME) frames++, tiles += p.tiles;
            else shown++;
            av1_done(&p);
        }
        free(d);
        packets++;
    }
    fprintf(stderr, "%d packets, %d decoded frames, %d shown again, %d tiles, %dx%d %d bit\n", packets, frames, shown,
            tiles, p.seq.max_width, p.seq.max_height, p.seq.bit_depth);
    return 0;
}
#endif
