@ invntt_asm.S - inverse NTT for ML-KEM on Cortex-M4 (ce2026 Part B)
@
@ void invntt_asm(int16_t r[256]);
@
@ Same computation as invntt() in ref/ntt.c (Gentleman-Sande butterflies,
@ len = 2 .. 128, zetas[127..1] in decreasing order, then multiplication
@ by f = mont^2/128 = 1441):
@     t = r[j]; r[j] = barrett(t + r[j+len]);
@     r[j+len] = fqmul(zeta, r[j+len] - t);
@ Two butterflies per iteration (packed halfwords, same zeta for j, j+1).
@ Register trick: r6 = (zeta << 16) | 20159 holds the twiddle in the top
@ half and the Barrett constant in the bottom half, so both fit in the
@ register file together with the rounding constant 2^25.
@ Constant time: fixed loop bounds and addresses, no secret-dependent branch.

    .syntax unified
    .thumb
    .text

#include "params.h"
#include "macros.i"

    .global invntt_asm
    .type   invntt_asm, %function
    .align  2
invntt_asm:
    push    {r4-r11, lr}
    movw    r11, #3329          @ qq = (-q^-1 mod 2^16 | q)
    movt    r11, #3327
    ldr     r1, =KYBER_NAMESPACE(zetas)+254   @ &zetas[127]
    mov     r2, #4              @ len in bytes (2 coefficients)
    add     r12, r0, #512       @ end of polynomial
    movw    r6, #20159          @ bottom half: Barrett constant v
    mov     r4, #0x2000000      @ Barrett rounding constant 2^25

layer:
    mov     r3, r0
group:
    ldrh    lr, [r1], #-2       @ zeta = zetas[k--]
    pkhbt   r6, r6, lr, lsl #16 @ r6 = (zeta | v)
    add     r5, r3, r2          @ end of group
butterfly:
    ldr     r7, [r3]            @ A = (a1 | a0)
    ldr     r8, [r3, r2]        @ B = (b1 | b0)
    sadd16  r9, r7, r8          @ S = A + B
    ssub16  r8, r8, r7          @ D = B - A
    barrett2 r9, r6, r4, r11, r7, r10
    smultb  r7, r6, r8          @ zeta * d0
    smultt  r10, r6, r8         @ zeta * d1
    montgomery r11, r7, lr
    montgomery r11, r10, lr
    pkhtb   r7, r10, r7, asr #16
    str     r7, [r3, r2]        @ r[j+len], r[j+len+1]
    str     r9, [r3], #4        @ r[j], r[j+1]; j += 2
    cmp     r3, r5
    bne     butterfly
    add     r3, r3, r2
    cmp     r3, r12
    bne     group
    lsl     r2, r2, #1          @ len <<= 1
    cmp     r2, #256
    bls     layer

    @ r[j] = fqmul(r[j], 1441) for all j
    movw    r6, #1441
    mov     r3, r0
scale:
    ldr     r7, [r3]
    smulbb  r8, r6, r7
    smulbt  r9, r6, r7
    montgomery r11, r8, lr
    montgomery r11, r9, lr
    pkhtb   r7, r9, r8, asr #16
    str     r7, [r3], #4
    cmp     r3, r12
    bne     scale

    pop     {r4-r11, pc}
    .ltorg
    .size   invntt_asm, .-invntt_asm
