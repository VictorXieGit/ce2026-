.syntax unified
.cpu cortex-m4
.thumb

/* Extraction rapide des 16 bits pairs d'un mot 32 bits vers les bits 0..15 */
.macro EXTRACT_EVEN32 reg, mask55, mask33, mask0f, mask00ff
    and \reg, \reg, \mask55
    orr \reg, \reg, \reg, lsr #1
    and \reg, \reg, \mask33
    orr \reg, \reg, \reg, lsr #2
    and \reg, \reg, \mask0f
    orr \reg, \reg, \reg, lsr #4
    and \reg, \reg, \mask00ff
    orr \reg, \reg, \reg, lsr #8
.endm

/* Entrelacement 64 bits (lo, hi) -> (even, odd) avec BFI (1 cycle) */
.macro INTERLEAVE64 lo, hi, even, odd, t0, t1, mask55, mask33, mask0f, mask00ff
    mov \t0, \lo
    EXTRACT_EVEN32 \t0, \mask55, \mask33, \mask0f, \mask00ff
    mov \t1, \hi
    EXTRACT_EVEN32 \t1, \mask55, \mask33, \mask0f, \mask00ff
    bfi \t0, \t1, #16, #16
    mov \even, \t0

    lsr \t0, \lo, #1
    EXTRACT_EVEN32 \t0, \mask55, \mask33, \mask0f, \mask00ff
    lsr \t1, \hi, #1
    EXTRACT_EVEN32 \t1, \mask55, \mask33, \mask0f, \mask00ff
    bfi \t0, \t1, #16, #16
    mov \odd, \t0
.endm

/* Dispersion de 16 bits (bits 0..15) vers les positions paires 0,2,4..30 */
.macro SPREAD16 reg, mask00ff, mask0f, mask33, mask55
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
    uxth \t0, \even
    SPREAD16 \t0, \mask00ff, \mask0f, \mask33, \mask55
    uxth \t1, \odd
    SPREAD16 \t1, \mask00ff, \mask0f, \mask33, \mask55
    orr \lo, \t0, \t1, lsl #1

    lsr \t0, \even, #16
    SPREAD16 \t0, \mask00ff, \mask0f, \mask33, \mask55
    lsr \t1, \odd, #16
    SPREAD16 \t1, \mask00ff, \mask0f, \mask33, \mask55
    orr \hi, \t0, \t1, lsl #1
.endm

/*
 * Carte mémoire (Traitement In-Place : 244 octets sur la pile au lieu de 456 !) :
 * r0              : Pointeur state (25 mots even à +0..96, 25 mots odd à +100..196)
 * [sp, #0..199]   : Tampon intermédiaire unique (25 mots even à +0..96, 25 mots odd à +100..196)
 * [sp, #200..219] : Da_even..Du_even (5 mots)
 * [sp, #220..239] : Da_odd..Du_odd   (5 mots)
 * [sp, #240]      : Pointeur KeccakF_RoundConstants_BI
 */

/* Calcul groupé des parités de colonnes d'une moitié (5 LDR consécutifs = 6 cycles) */
.macro COLUMN_PARITY_HALF src_reg, half_off, rA, rE, rI, rO, rU
    ldr \rA, [\src_reg, #(\half_off + 0)]
    ldr \rE, [\src_reg, #(\half_off + 4)]
    ldr \rI, [\src_reg, #(\half_off + 8)]
    ldr \rO, [\src_reg, #(\half_off + 12)]
    ldr \rU, [\src_reg, #(\half_off + 16)]

    .irp row_off, 20, 40, 60, 80
        ldr r1,  [\src_reg, #(\half_off + \row_off + 0)]
        ldr r12, [\src_reg, #(\half_off + \row_off + 4)]
        ldr lr,  [\src_reg, #(\half_off + \row_off + 8)]
        eor \rA, \rA, r1
        eor \rE, \rE, r12
        eor \rI, \rI, lr
        ldr r1,  [\src_reg, #(\half_off + \row_off + 12)]
        ldr r12, [\src_reg, #(\half_off + \row_off + 16)]
        eor \rO, \rO, r1
        eor \rU, \rU, r12
    .endr
.endm

/* Étape Theta complète avec LDR groupés et fusion EOR + ROR #31 */
.macro PREPARE_THETA_GROUPED src_reg
    /* 1. Parités BC_even dans r2..r6, sauvegardées temporairement en [sp, #200..216] */
    COLUMN_PARITY_HALF \src_reg, 0, r2, r3, r4, r5, r6
    str r2, [sp, #200]
    str r3, [sp, #204]
    str r4, [sp, #208]
    str r5, [sp, #212]
    str r6, [sp, #216]

    /* 2. Parités BC_odd dans r7..r11 */
    COLUMN_PARITY_HALF \src_reg, 100, r7, r8, r9, r10, r11

    /* 3. Rechargement groupé de BC_even dans r2..r6 (5 LDR consécutifs = 6 cycles) */
    ldr r2, [sp, #200]
    ldr r3, [sp, #204]
    ldr r4, [sp, #208]
    ldr r5, [sp, #212]
    ldr r6, [sp, #216]

    /* 4. Calcul et stockage de Da..Du (even en [sp, #200..216], odd en [sp, #220..236]) */
    eor r1,  r6,  r8, ror #31
    eor r12, r11, r3
    str r1,  [sp, #200]
    str r12, [sp, #220]

    eor r1,  r2, r9, ror #31
    eor r12, r7, r4
    str r1,  [sp, #204]
    str r12, [sp, #224]

    eor r1,  r3, r10, ror #31
    eor r12, r8, r5
    str r1,  [sp, #208]
    str r12, [sp, #228]

    eor r1,  r4, r11, ror #31
    eor r12, r9, r6
    str r1,  [sp, #212]
    str r12, [sp, #232]

    eor r1,  r5,  r7, ror #31
    eor r12, r10, r2
    str r1,  [sp, #216]
    str r12, [sp, #236]
.endm

/* Rotation 32 bits d'une moitié selon la parité de rotation */
.macro ROR_HALF reg, rot, is_odd
.if (\rot % 2) == 0
    .if \rot != 0
        ror \reg, \reg, #(32 - (\rot / 2))
    .endif
.else
    .if \is_odd == 0
        ror \reg, \reg, #(31 - (\rot / 2))
    .else
        .if \rot != 1
            ror \reg, \reg, #(32 - (\rot / 2))
        .endif
    .endif
.endif
.endm

/* Ligne complète (5 mots) avec 10 LDR groupés (11 cycles) + Chi + Iota */
.macro PROCESS_ROW_GROUPED src_reg, dst_reg, row_off, is_odd, i0, d0, rot0, i1, d1, rot1, i2, d2, rot2, i3, d3, rot3, i4, d4, rot4, use_iota
    .set h0, (\is_odd ^ (\rot0 & 1))
    .set h1, (\is_odd ^ (\rot1 & 1))
    .set h2, (\is_odd ^ (\rot2 & 1))
    .set h3, (\is_odd ^ (\rot3 & 1))
    .set h4, (\is_odd ^ (\rot4 & 1))

    /* Paquet de 10 LDR consécutifs (masque la latence mémoire du Cortex-M4) */
    ldr r2,  [\src_reg, #(h0*100 + \i0*4)]
    ldr r3,  [\src_reg, #(h1*100 + \i1*4)]
    ldr r4,  [\src_reg, #(h2*100 + \i2*4)]
    ldr r5,  [\src_reg, #(h3*100 + \i3*4)]
    ldr r6,  [\src_reg, #(h4*100 + \i4*4)]
    ldr r7,  [sp, #(200 + h0*20 + \d0*4)]
    ldr r8,  [sp, #(200 + h1*20 + \d1*4)]
    ldr r9,  [sp, #(200 + h2*20 + \d2*4)]
    ldr r10, [sp, #(200 + h3*20 + \d3*4)]
    ldr r11, [sp, #(200 + h4*20 + \d4*4)]

    /* Application de Theta en registres */
    eor r2, r2, r7
    eor r3, r3, r8
    eor r4, r4, r9
    eor r5, r5, r10
    eor r6, r6, r11

    /* Rotations Rho_BI en 1 cycle */
    ROR_HALF r2, \rot0, \is_odd
    ROR_HALF r3, \rot1, \is_odd
    ROR_HALF r4, \rot2, \is_odd
    ROR_HALF r5, \rot3, \is_odd
    ROR_HALF r6, \rot4, \is_odd

    /* Chi avec instruction matérielle BIC */
    bic r7,  r4, r3
    bic r8,  r5, r4
    bic r9,  r6, r5
    bic r10, r2, r6
    bic r11, r3, r2
    eor r7,  r7,  r2
    eor r8,  r8,  r3
    eor r9,  r9,  r4
    eor r10, r10, r5
    eor r11, r11, r6

.if \use_iota == 1
    ldr r12, [sp, #240]
    ldr r12, [r12, #(\is_odd * 4)]
    eor r7, r7, r12
.endif

    /* Stockage de la ligne vers dst_reg */
    str r7,  [\dst_reg, #(\is_odd*100 + \row_off + 0)]
    str r8,  [\dst_reg, #(\is_odd*100 + \row_off + 4)]
    str r9,  [\dst_reg, #(\is_odd*100 + \row_off + 8)]
    str r10, [\dst_reg, #(\is_odd*100 + \row_off + 12)]
    str r11, [\dst_reg, #(\is_odd*100 + \row_off + 16)]
.endm

/* Un tour complet de src_reg vers dst_reg */
.macro DO_ROUND_INPLACE src_reg, dst_reg
    PREPARE_THETA_GROUPED \src_reg

    /* Moitié paire (even) */
    PROCESS_ROW_GROUPED \src_reg, \dst_reg,  0, 0,  0,0, 0,  6,1,44, 12,2,43, 18,3,21, 24,4,14, 1
    PROCESS_ROW_GROUPED \src_reg, \dst_reg, 20, 0,  3,3,28,  9,4,20, 10,0, 3, 16,1,45, 22,2,61, 0
    PROCESS_ROW_GROUPED \src_reg, \dst_reg, 40, 0,  1,1, 1,  7,2, 6, 13,3,25, 19,4, 8, 20,0,18, 0
    PROCESS_ROW_GROUPED \src_reg, \dst_reg, 60, 0,  4,4,27,  5,0,36, 11,1,10, 17,2,15, 23,3,56, 0
    PROCESS_ROW_GROUPED \src_reg, \dst_reg, 80, 0,  2,2,62,  8,3,55, 14,4,39, 15,0,41, 21,1, 2, 0

    /* Moitié impaire (odd) */
    PROCESS_ROW_GROUPED \src_reg, \dst_reg,  0, 1,  0,0, 0,  6,1,44, 12,2,43, 18,3,21, 24,4,14, 1
    PROCESS_ROW_GROUPED \src_reg, \dst_reg, 20, 1,  3,3,28,  9,4,20, 10,0, 3, 16,1,45, 22,2,61, 0
    PROCESS_ROW_GROUPED \src_reg, \dst_reg, 40, 1,  1,1, 1,  7,2, 6, 13,3,25, 19,4, 8, 20,0,18, 0
    PROCESS_ROW_GROUPED \src_reg, \dst_reg, 60, 1,  4,4,27,  5,0,36, 11,1,10, 17,2,15, 23,3,56, 0
    PROCESS_ROW_GROUPED \src_reg, \dst_reg, 80, 1,  2,2,62,  8,3,55, 14,4,39, 15,0,41, 21,1, 2, 0

    ldr r1, [sp, #240]
    add r1, r1, #8
    str r1, [sp, #240]
.endm

.global KeccakF1600_StatePermute
.type KeccakF1600_StatePermute, %function
.align 2
KeccakF1600_StatePermute:
    push {r4-r11, lr}
    sub sp, sp, #244

    adr r1, KeccakF_RoundConstants_BI
    str r1, [sp, #240]

    /* Masques SWAR dans r8..r11 */
    movw r8, #0x5555
    movt r8, #0x5555
    movw r9, #0x3333
    movt r9, #0x3333
    movw r10, #0x0f0f
    movt r10, #0x0f0f
    movw r11, #0x00ff
    movt r11, #0x00ff

    /*
     * Entrelacement IN-PLACE :
     * Lit state[0..24] depuis r0, écrit les 25 mots pairs en [sp, #0..96]
     * et les 25 mots impairs en [sp, #100..196].
     */
    mov r1, sp
    movs r12, #25
interleave_in_loop:
    ldrd r2, r3, [r0], #8
    INTERLEAVE64 r2, r3, r4, r5, r6, r7, r8, r9, r10, r11
    str r4, [r1]
    str r5, [r1, #100]
    add r1, r1, #4
    subs r12, r12, #1
    bne interleave_in_loop

    /* Restaure r0 = pointeur début de state */
    sub r0, r0, #200

round_loop:
    /* Tour pair : [sp, #0..199] -> state (r0) */
    DO_ROUND_INPLACE sp, r0
    /* Tour impair : state (r0) -> [sp, #0..199] */
    DO_ROUND_INPLACE r0, sp

    ldr r1, [sp, #240]
    adr r2, KeccakF_RoundConstants_BI_end
    cmp r1, r2
    bne round_loop

    /* Désentrelacement final depuis [sp, #0..199] vers state (r0) */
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
deinterleave_out_loop:
    ldr r2, [r1]
    ldr r3, [r1, #100]
    add r1, r1, #4
    DEINTERLEAVE64 r2, r3, r4, r5, r6, r7, r11, r10, r9, r8
    strd r4, r5, [r0], #8
    subs r12, r12, #1
    bne deinterleave_out_loop

    add sp, sp, #244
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