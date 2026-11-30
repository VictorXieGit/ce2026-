@ ntt_asm.S - compact forward NTT for ML-KEM on Cortex-M4 (ce2026 Part B)
@
@ void ntt_asm(int16_t r[256]);
@
@ Same transform as ref/ntt.c: in-place Cooley-Tukey NTT, 7 layers
@ (len = 128, 64, ..., 2), standard order in, bit-reversed order out,
@ zetas[1..127] used in increasing order. No reduction between layers
@ (coefficients grow by < q per layer, |c| < 8q < 2^15 at the end).
@
@ Design goal of this version: SMALLEST code size.
@   - one loop nest (layer / group / butterfly), nothing unrolled
@   - two butterflies per iteration: since len >= 2, r[j] and r[j+1] use
@     the same zeta, so one LDR loads the two "a" inputs and one LDR the
@     two "b" inputs (packed halfwords)
@   - Montgomery multiplication with 2 DSP instructions (see macros.i)
@   - SADD16 / SSUB16 do the two additions / subtractions at once
@ Constant time: all loop bounds and memory addresses are fixed, there is
@ no data-dependent branch or table lookup.
@ Twiddle factors: the C table `zetas` (ntt.c), not counted in code size.

    .syntax unified
    .thumb
    .text

#include "params.h"
#include "macros.i"

    .global ntt_asm
    .type   ntt_asm, %function
    .align  2
ntt_asm:
    push    {r4-r11, lr}
    movw    r11, #3329          @ qq bottom = q
    movt    r11, #3327          @ qq top    = -q^-1 mod 2^16
    ldr     r1, =KYBER_NAMESPACE(zetas)+2   @ &zetas[1]
    mov     r2, #256            @ len in bytes (128 coefficients)
    add     r12, r0, #512       @ end of polynomial

layer:
    mov     r3, r0              @ r3 = &r[start]
group:
    ldrh    r6, [r1], #2        @ zeta = zetas[k++] (bottom half used)
    add     r5, r3, r2          @ end of this group = &r[start+len]
butterfly:
    ldr     r8, [r3, r2]        @ B = (b1 | b0) = r[j+len+1], r[j+len]
    ldr     r7, [r3]            @ A = (a1 | a0) = r[j+1],     r[j]
    smulbb  r9, r6, r8          @ zeta * b0
    smulbt  r10, r6, r8         @ zeta * b1
    montgomery r11, r9, lr      @ t0 in top half of r9
    montgomery r11, r10, lr     @ t1 in top half of r10
    pkhtb   r9, r10, r9, asr #16  @ T = (t1 | t0)
    ssub16  r10, r7, r9         @ (a1 - t1 | a0 - t0)
    sadd16  r7, r7, r9          @ (a1 + t1 | a0 + t0)
    str     r10, [r3, r2]
    str     r7, [r3], #4        @ j += 2
    cmp     r3, r5
    bne     butterfly
    add     r3, r3, r2          @ start = j + len (skip upper half)
    cmp     r3, r12
    bne     group
    lsr     r2, r2, #1          @ len >>= 1
    cmp     r2, #4              @ last layer is len = 2 coeffs = 4 bytes
    bhs     layer

    pop     {r4-r11, pc}
    .ltorg
    .size   ntt_asm, .-ntt_asm
