@ poly_asm.S - polynomial arithmetic for ML-KEM on Cortex-M4 (ce2026 Part B)
@
@ All functions work on packed halfwords (two int16 coefficients per 32-bit
@ word) and use the Cortex-M4 DSP (SIMD) instructions. All of them are
@ constant time: fixed loop counts, fixed addresses, no data-dependent branch.

    .syntax unified
    .thumb
    .text

#include "params.h"
#include "macros.i"

@ ---------------------------------------------------------------------------
@ void poly_basemul_asm(int16_t r[256], const int16_t a[256], const int16_t b[256]);
@
@ Multiplication in the NTT domain: 128 products in Z_q[X]/(X^2 - zeta).
@ For one pair (a0 + a1 X)(b0 + b1 X) mod (X^2 - zeta):
@   r0 = a1*b1*zeta + a0*b0
@   r1 = a0*b1 + a1*b0
@ Compared with the C code (5 fqmul = 5 Montgomery reductions per pair):
@   - a0*b1 + a1*b0 is ONE instruction (SMUADX: dual multiply, exchanged)
@     and ONE Montgomery reduction (lazy reduction of the sum)
@   - a0*b0 is accumulated into (a1b1 R^-1) * zeta with SMLABB before the
@     reduction, so r0 needs 2 reductions instead of 3
@ => 3 reductions per pair instead of 5. Outputs are congruent mod q to the
@ C outputs and lie in (-q, q).
.macro basemul_pair zeta
    ldr     r5, [r1], #4        @ A = (a1 | a0)
    ldr     r6, [r2], #4        @ B = (b1 | b0)
    smultt  r7, r5, r6          @ a1*b1
    montgomery r11, r7, lr      @ x = a1*b1*R^-1 (top half)
    smultb  r7, r7, \zeta       @ x * zeta
    smlabb  r7, r5, r6, r7      @   + a0*b0
    montgomery r11, r7, lr      @ r0 (top half)
    smuadx  r8, r5, r6          @ a0*b1 + a1*b0
    montgomery r11, r8, lr      @ r1 (top half)
    pkhtb   r7, r8, r7, asr #16 @ (r1 | r0)
    str     r7, [r0], #4
.endm

    .global poly_basemul_asm
    .type   poly_basemul_asm, %function
    .align  2
poly_basemul_asm:
    push    {r4-r11, lr}
    movw    r11, #3329
    movt    r11, #3327
    ldr     r3, =KYBER_NAMESPACE(zetas)+128   @ &zetas[64]
    add     r12, r0, #512
1:
    ldrh    r4, [r3], #2        @ zeta = zetas[64+i]
    basemul_pair r4             @ coefficients 4i, 4i+1 with +zeta
    neg     r4, r4
    basemul_pair r4             @ coefficients 4i+2, 4i+3 with -zeta
    cmp     r0, r12
    bne     1b
    pop     {r4-r11, pc}
    .ltorg
    .size   poly_basemul_asm, .-poly_basemul_asm

@ ---------------------------------------------------------------------------
@ void poly_reduce_asm(int16_t r[256]);
@ Barrett reduction of every coefficient to {-(q-1)/2, ..., (q-1)/2}.
@ Bit-exact with the C barrett_reduce (same constant and rounding), which
@ matters because the result is serialized afterwards.
@ 4 coefficients (2 words) per iteration.
    .global poly_reduce_asm
    .type   poly_reduce_asm, %function
    .align  2
poly_reduce_asm:
    push    {r4-r7, lr}
    movw    r1, #20159          @ v = round(2^26/q)
    mov     r2, #0x2000000      @ 2^25
    movw    r3, #3329           @ q
    add     r12, r0, #512
1:
    ldr     r4, [r0]
    ldr     r5, [r0, #4]
    barrett2 r4, r1, r2, r3, r6, r7
    barrett2 r5, r1, r2, r3, r6, r7
    str     r5, [r0, #4]
    str     r4, [r0], #8
    cmp     r0, r12
    bne     1b
    pop     {r4-r7, pc}
    .size   poly_reduce_asm, .-poly_reduce_asm

@ ---------------------------------------------------------------------------
@ void poly_tomont_asm(int16_t r[256]);
@ r[i] = montgomery(r[i] * (2^32 mod q)), i.e. multiply by R = 2^16 mod q.
    .global poly_tomont_asm
    .type   poly_tomont_asm, %function
    .align  2
poly_tomont_asm:
    push    {r4-r5, lr}
    movw    r1, #1353           @ f = 2^32 mod q
    movw    r2, #3329
    movt    r2, #3327
    add     r12, r0, #512
1:
    ldr     r3, [r0]
    smulbb  r4, r1, r3
    smulbt  r5, r1, r3
    montgomery r2, r4, lr
    montgomery r2, r5, lr
    pkhtb   r3, r5, r4, asr #16
    str     r3, [r0], #4
    cmp     r0, r12
    bne     1b
    pop     {r4-r5, pc}
    .size   poly_tomont_asm, .-poly_tomont_asm

@ ---------------------------------------------------------------------------
@ void poly_add_asm(int16_t r[256], const int16_t a[256], const int16_t b[256]);
@ void poly_sub_asm(int16_t r[256], const int16_t a[256], const int16_t b[256]);
@ r = a +/- b without reduction (same as the C code: int16 wrap-around).
@ LDM/STM move 4 words = 8 coefficients per instruction, SADD16/SSUB16
@ handle 2 coefficients per instruction.
.macro addsub_body op
    push    {r4-r10, lr}
    add     r12, r0, #512
1:
    ldm     r1!, {r3-r6}
    ldm     r2!, {r7-r10}
    \op     r3, r3, r7
    \op     r4, r4, r8
    \op     r5, r5, r9
    \op     r6, r6, r10
    stm     r0!, {r3-r6}
    cmp     r0, r12
    bne     1b
    pop     {r4-r10, pc}
.endm

    .global poly_add_asm
    .type   poly_add_asm, %function
    .align  2
poly_add_asm:
    addsub_body sadd16
    .size   poly_add_asm, .-poly_add_asm

    .global poly_sub_asm
    .type   poly_sub_asm, %function
    .align  2
poly_sub_asm:
    addsub_body ssub16
    .size   poly_sub_asm, .-poly_sub_asm
