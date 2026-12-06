// Writes the four sets of default CDF tables the AVP reads, in its cacheline layout, from Mesa's av1_tables.h (MIT).
//   clang -I <folder with av1_tables.h> cdfgen.c -o cdfgen && ./cdfgen cdf.bin
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "av1_tables.h"
enum { BYTES = 15104 };
static void put(const struct syntax_element_cdf_table_layout *e, int n, uint8_t *dst) {
    for (; n--; e++)
        for (unsigned left = e->entry_count_total, i = 0; left; i++) {
            unsigned k = left < e->entry_count_per_cl ? left : e->entry_count_per_cl;
            size_t at = (e->start_cl + i) * 64;
            if (at + 2 * k > BYTES) { fprintf(stderr, "table past the end\n"); exit(1); }
            memcpy(dst + at, e->init_data + i * e->entry_count_per_cl, 2 * k);
            left -= k;
        }
}
#define T(x) put(x, sizeof x / sizeof *x, set)
int main(int argc, char **argv) {
    if (argc != 2) return 2;
    FILE *f = fopen(argv[1], "wb");
    if (!f) return 1;
    for (int i = 0; i < 4; i++) {
        static uint8_t set[BYTES];
        memset(set, 0, BYTES);
        T(av1_cdf_intra_part1);
        if (i == 0) T(av1_cdf_intra_coeffs_0);
        if (i == 1) T(av1_cdf_intra_coeffs_1);
        if (i == 2) T(av1_cdf_intra_coeffs_2);
        if (i == 3) T(av1_cdf_intra_coeffs_3);
        T(av1_cdf_intra_part2);
        T(av1_cdf_inter);
        if (fwrite(set, 1, BYTES, f) != BYTES) return 1;
    }
    return fclose(f) != 0;
}
