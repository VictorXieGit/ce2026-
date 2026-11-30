#ifndef BENCH_REF_H
#define BENCH_REF_H

#include <stdint.h>

/* Unmodified C reference functions (compiled from the ref/ files under the
 * "baseline_" prefix) so bench.c can compare C and assembly in one binary. */
void baseline_ntt_ref(int16_t r[256]);
void baseline_invntt_ref(int16_t r[256]);
void baseline_poly_basemul_ref(int16_t r[256], const int16_t a[256], const int16_t b[256]);
void baseline_poly_reduce_ref(int16_t r[256]);
void baseline_poly_tomont_ref(int16_t r[256]);
void baseline_poly_add_ref(int16_t r[256], const int16_t a[256], const int16_t b[256]);
void baseline_poly_sub_ref(int16_t r[256], const int16_t a[256], const int16_t b[256]);
void baseline_keccakf1600_ref(uint64_t s[25]);

#endif
