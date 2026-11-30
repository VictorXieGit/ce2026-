#ifndef POLY_ASM_H
#define POLY_ASM_H

#include <stdint.h>

/* Assembly implementations (ce2026 Part B). See ntt_asm.S, invntt_asm.S,
 * poly_asm.S. The original C versions are kept in ref/. */
void ntt_asm(int16_t r[256]);
void invntt_asm(int16_t r[256]);
void poly_basemul_asm(int16_t r[256], const int16_t a[256], const int16_t b[256]);
void poly_reduce_asm(int16_t r[256]);
void poly_tomont_asm(int16_t r[256]);
void poly_add_asm(int16_t r[256], const int16_t a[256], const int16_t b[256]);
void poly_sub_asm(int16_t r[256], const int16_t a[256], const int16_t b[256]);

#endif
