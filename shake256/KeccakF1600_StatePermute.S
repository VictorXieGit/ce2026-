.syntax unified
.cpu cortex-m4
.thumb

/* Extraction des 16 bits pairs d'un mot 32 bits vers les bits 0..15 */
.macro EXTRACT_EVEN32 reg, mask55, mask33, mask0f, mask00ff
    and \reg, \reg, \mask55
    orr \reg, \reg, \reg, lsr #1
    and \reg, \reg, \mask33
    orr \reg, \reg, \reg, lsr #2
    and \reg, \reg, \mask0f
    orr \reg, \reg, \reg, lsr #4
    and \reg, \reg, \mask00ff
    orr \reg, \reg, \reg, lsr #8
    uxth \reg, \reg
.endm

/* Entrelacement 64 bits (lo, hi) -> (even, odd) */
.macro INTERLEAVE64 lo, hi, even, odd, t0, t1, mask55, mask33, mask0f, mask00ff
    mov \t0, \lo
    EXTRACT_EVEN32 \t0, \mask55, \mask33, \mask0f, \mask00ff
    mov \t1, \hi
    EXTRACT_EVEN32 \t1, \mask55, \mask33, \mask0f, \mask00ff
    orr \even, \t0, \t1, lsl #16

    lsr \t0, \lo, #1
    EXTRACT_EVEN32 \t0, \mask55, \mask33, \mask0f, \mask00ff
    lsr \t1, \hi, #1
    EXTRACT_EVEN32 \t1, \mask55, \mask33, \mask0f, \mask00ff
    orr \odd, \t0, \t1, lsl #16
.endm

/* Dispersion de 16 bits (bits 0..15) vers les positions paires 0,2,4..30 */
.macro SPREAD16 reg, mask00ff, mask0f, mask33, mask55
    uxth \reg, \reg
    orr \reg, \reg, \reg, lsl #8
    and \reg, \reg, \mask00ff
    orr \reg, \reg, \reg, lsl #4
    and \reg, \reg, \mask0f
    orr \reg, \reg, \reg, lsl #2
    and \reg, \reg, \mask33
    orr \reg, \reg, \reg, lsl #1
    and \reg, \reg, \mask55
.endm

/* Désentrelacement (even, odd) -> (lo, hi) */
.macro DEINTERLEAVE64 even, odd, lo, hi, t0, t1, mask00ff, mask0f, mask33, mask55
    mov \t0, \even
    SPREAD16 \t0, \mask00ff, \mask0f, \mask33, \mask55
    mov \t1, \odd
    SPREAD16 \t1, \mask00ff, \mask0f, \mask33, \mask55
    orr \lo, \t0, \t1, lsl #1

    lsr \t0, \even, #16
    SPREAD16 \t0, \mask00ff, \mask0f, \mask33, \mask55
    lsr \t1, \odd, #16
    SPREAD16 \t1, \mask00ff, \mask0f, \mask33, \mask55
    orr \hi, \t0, \t1, lsl #1
.endm

/* Rotation gauche 64 bits en représentation entrelacée (e_reg, o_reg) */
.macro ROL64_BI e_reg, o_reg, n, tmp
.if \n == 0
    /* Aucune rotation requise */
.elseif (\n % 2) == 0
    ror \e_reg, \e_reg, #(32 - (\n / 2))
    ror \o_reg, \o_reg, #(32 - (\n / 2))
.elseif \n == 1
    mov \tmp, \e_reg
    ror \e_reg, \o_reg, #31
    mov \o_reg, \tmp
.else
    mov \tmp, \e_reg
    ror \e_reg, \o_reg, #(31 - (\n / 2))
    ror \o_reg, \tmp, #(32 - (\n / 2))
.endif
.endm

/* Parités de colonnes BCa..BCu dans r2..r11 */
.macro PREPARE_THETA src_base
    ldrd r2, r3,   [sp, #(\src_base + 0*8)]
    ldrd r4, r5,   [sp, #(\src_base + 1*8)]
    ldrd r6, r7,   [sp, #(\src_base + 2*8)]
    ldrd r8, r9,   [sp, #(\src_base + 3*8)]
    ldrd r10, r11, [sp, #(\src_base + 4*8)]

    .irp row_off, 40, 80, 120, 160
        ldrd r0, r1, [sp, #(\src_base + \row_off + 0)]
        eor r2, r2, r0
        eor r3, r3, r1
        ldrd r0, r1, [sp, #(\src_base + \row_off + 8)]
        eor r4, r4, r0
        eor r5, r5, r1
        ldrd r0, r1, [sp, #(\src_base + \row_off + 16)]
        eor r6, r6, r0
        eor r7, r7, r1
        ldrd r0, r1, [sp, #(\src_base + \row_off + 24)]
        eor r8, r8, r0
        eor r9, r9, r1
        ldrd r0, r1, [sp, #(\src_base + \row_off + 32)]
        eor r10, r10, r0
        eor r11, r11, r1
    .endr
.endm

/* Calcul de Da..Du en entrelacé (10 instructions au lieu de 30 !) */
.macro COMPUTE_D
    /* Da = BCu ^ ROL64(BCe, 1) */
    eor r0, r10, r5, ror #31
    eor r1, r11, r4
    strd r0, r1, [sp, #408]

    /* De = BCa ^ ROL64(BCi, 1) */
    eor r0, r2, r7, ror #31
    eor r1, r3, r6
    strd r0, r1, [sp, #416]

    /* Di = BCe ^ ROL64(BCo, 1) */
    eor r0, r4, r9, ror #31
    eor r1, r5, r8
    strd r0, r1, [sp, #424]

    /* Do = BCi ^ ROL64(BCu, 1) */
    eor r0, r6, r11, ror #31
    eor r1, r7, r10
    strd r0, r1, [sp, #432]

    /* Du = BCo ^ ROL64(BCa, 1) */
    eor r0, r8, r3, ror #31
    eor r1, r9, r2
    strd r0, r1, [sp, #440]
.endm

/* Ligne complète : Theta + Rho_BI + Pi + Chi (+ Iota_BI) */
.macro PROCESS_ROW src_base, dst_base, row_off, i0, d0, rot0, i1, d1, rot1, i2, d2, rot2, i3, d3, rot3, i4, d4, rot4, use_iota
    ldrd r2, r3, [sp, #(\src_base + \i0*8)]
    ldrd r12, lr, [sp, #\d0]
    eor r2, r2, r12
    eor r3, r3, lr
    ROL64_BI r2, r3, \rot0, r12

    ldrd r4, r5, [sp, #(\src_base + \i1*8)]
    ldrd r12, lr, [sp, #\d1]
    eor r4, r4, r12
    eor r5, r5, lr
    ROL64_BI r4, r5, \rot1, r12

    ldrd r6, r7, [sp, #(\src_base + \i2*8)]
    ldrd r12, lr, [sp, #\d2]
    eor r6, r6, r12
    eor r7, r7, lr
    ROL64_BI r6, r7, \rot2, r12

    ldrd r8, r9, [sp, #(\src_base + \i3*8)]
    ldrd r12, lr, [sp, #\d3]
    eor r8, r8, r12
    eor r9, r9, lr
    ROL64_BI r8, r9, \rot3, r12

    ldrd r10, r11, [sp, #(\src_base + \i4*8)]
    ldrd r12, lr, [sp, #\d4]
    eor r10, r10, r12
    eor r11, r11, lr
    ROL64_BI r10, r11, \rot4, r12

    /* Chi + Iota_BI */
    bic r0, r6, r4
    bic r1, r7, r5
    eor r0, r0, r2
    eor r1, r1, r3
.if \use_iota == 1
    ldr r12, [sp, #452]
    ldrd r12, lr, [r12]
    eor r0, r0, r12
    eor r1, r1, lr
    ldr r12, [sp, #452]
    add r12, r12, #8
    str r12, [sp, #452]
.endif
    strd r0, r1, [sp, #(\dst_base + \row_off + 0)]

    bic r0, r8, r6
    bic r1, r9, r7
    eor r0, r0, r4
    eor r1, r1, r5
    strd r0, r1, [sp, #(\dst_base + \row_off + 8)]

    bic r0, r10, r8
    bic r1, r11, r9
    eor r0, r0, r6
    eor r1, r1, r7
    strd r0, r1, [sp, #(\dst_base + \row_off + 16)]

    bic r0, r2, r10
    bic r1, r3, r11
    eor r0, r0, r8
    eor r1, r1, r9
    strd r0, r1, [sp, #(\dst_base + \row_off + 24)]

    bic r0, r4, r2
    bic r1, r5, r3
    eor r0, r0, r10
    eor r1, r1, r11
    strd r0, r1, [sp, #(\dst_base + \row_off + 32)]
.endm

.global KeccakF1600_StatePermute
.type KeccakF1600_StatePermute, %function
.align 2
KeccakF1600_StatePermute:
    push {r4-r11, lr}
    sub sp, sp, #456

    str r0, [sp, #448]
    adr r1, KeccakF_RoundConstants_BI
    str r1, [sp, #452]

    /* Chargement des masques SWAR dans r8..r11 pour l'entrelacement */
    movw r8, #0x5555
    movt r8, #0x5555
    movw r9, #0x3333
    movt r9, #0x3333
    movw r10, #0x0f0f
    movt r10, #0x0f0f
    movw r11, #0x00ff
    movt r11, #0x00ff

    mov r1, sp
    movs r12, #25
interleave_in_loop:
    ldrd r2, r3, [r0], #8
    INTERLEAVE64 r2, r3, r4, r5, r6, r7, r8, r9, r10, r11
    strd r4, r5, [r1], #8
    subs r12, r12, #1
    bne interleave_in_loop

round_loop:
    /* --- Tour pair (A -> E) --- */
    PREPARE_THETA 0
    COMPUTE_D
    PROCESS_ROW 0, 200,   0,  0,408, 0,  6,416,44, 12,424,43, 18,432,21, 24,440,14, 1
    PROCESS_ROW 0, 200,  40,  3,432,28,  9,440,20, 10,408, 3, 16,416,45, 22,424,61, 0
    PROCESS_ROW 0, 200,  80,  1,416, 1,  7,424, 6, 13,432,25, 19,440, 8, 20,408,18, 0
    PROCESS_ROW 0, 200, 120,  4,440,27,  5,408,36, 11,416,10, 17,424,15, 23,432,56, 0
    PROCESS_ROW 0, 200, 160,  2,424,62,  8,432,55, 14,440,39, 15,408,41, 21,416, 2, 0

    /* --- Tour impair (E -> A) --- */
    PREPARE_THETA 200
    COMPUTE_D
    PROCESS_ROW 200, 0,   0,  0,408, 0,  6,416,44, 12,424,43, 18,432,21, 24,440,14, 1
    PROCESS_ROW 200, 0,  40,  3,432,28,  9,440,20, 10,408, 3, 16,416,45, 22,424,61, 0
    PROCESS_ROW 200, 0,  80,  1,416, 1,  7,424, 6, 13,432,25, 19,440, 8, 20,408,18, 0
    PROCESS_ROW 200, 0, 120,  4,440,27,  5,408,36, 11,416,10, 17,424,15, 23,432,56, 0
    PROCESS_ROW 200, 0, 160,  2,424,62,  8,432,55, 14,440,39, 15,408,41, 21,416, 2, 0

    ldr r0, [sp, #452]
    adr r1, KeccakF_RoundConstants_BI_end
    cmp r0, r1
    bne round_loop

    /* Désentrelacement de [sp, #0..199] vers state[0..24] */
    movw r8, #0x5555
    movt r8, #0x5555
    movw r9, #0x3333
    movt r9, #0x3333
    movw r10, #0x0f0f
    movt r10, #0x0f0f
    movw r11, #0x00ff
    movt r11, #0x00ff

    ldr r0, [sp, #448]
    mov r1, sp
    movs r12, #25
deinterleave_out_loop:
    ldrd r2, r3, [r1], #8
    DEINTERLEAVE64 r2, r3, r4, r5, r6, r7, r11, r10, r9, r8
    strd r4, r5, [r0], #8
    subs r12, r12, #1
    bne deinterleave_out_loop

    add sp, sp, #456
    pop {r4-r11, pc}

.align 3
KeccakF_RoundConstants_BI:
    .word 0x00000001, 0x00000000
    .word 0x00000000, 0x00000089
    .word 0x00000000, 0x8000008b
    .word 0x00000000, 0x80008080
    .word 0x00000001, 0x0000008b
    .word 0x00000001, 0x00008000
    .word 0x00000001, 0x80008088
    .word 0x00000001, 0x80000082
    .word 0x00000000, 0x0000000b
    .word 0x00000000, 0x0000000a
    .word 0x00000001, 0x00008082
    .word 0x00000000, 0x00008003
    .word 0x00000001, 0x0000808b
    .word 0x00000001, 0x8000000b
    .word 0x00000001, 0x8000008a
    .word 0x00000001, 0x80000081
    .word 0x00000000, 0x80000081
    .word 0x00000000, 0x80000008
    .word 0x00000000, 0x00000083
    .word 0x00000000, 0x80008003
    .word 0x00000001, 0x80008088
    .word 0x00000000, 0x80000088
    .word 0x00000001, 0x00008000
    .word 0x00000000, 0x80008082
KeccakF_RoundConstants_BI_end:

.size KeccakF1600_StatePermute, .-KeccakF1600_StatePermute