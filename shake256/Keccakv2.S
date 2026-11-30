.syntax unified
.cpu cortex-m4
.thumb

/*
 * Bit-interleaving helper (Hacker's Delight, Lecture Slide 40).
 * Separates a 32-bit word into:
 *   bits [15:0]  = 16 even bits
 *   bits [31:16] = 16 odd bits
 */
.macro SPLIT_BITS32 reg, tmp, m1, m2, m4, m8
    eor \tmp, \reg, \reg, lsr #1
    and \tmp, \tmp, \m1
    eor \reg, \reg, \tmp
    eor \reg, \reg, \tmp, lsl #1

    eor \tmp, \reg, \reg, lsr #2
    and \tmp, \tmp, \m2
    eor \reg, \reg, \tmp
    eor \reg, \reg, \tmp, lsl #2

    eor \tmp, \reg, \reg, lsr #4
    and \tmp, \tmp, \m4
    eor \reg, \reg, \tmp
    eor \reg, \reg, \tmp, lsl #4

    eor \tmp, \reg, \reg, lsr #8
    and \tmp, \tmp, \m8
    eor \reg, \reg, \tmp
    eor \reg, \reg, \tmp, lsl #8
.endm

/* Inverse of SPLIT_BITS32: restores original 32-bit word */
.macro MERGE_BITS32 reg, tmp, m8, m4, m2, m1
    eor \tmp, \reg, \reg, lsr #8
    and \tmp, \tmp, \m8
    eor \reg, \reg, \tmp
    eor \reg, \reg, \tmp, lsl #8

    eor \tmp, \reg, \reg, lsr #4
    and \tmp, \tmp, \m4
    eor \reg, \reg, \tmp
    eor \reg, \reg, \tmp, lsl #4

    eor \tmp, \reg, \reg, lsr #2
    and \tmp, \tmp, \m2
    eor \reg, \reg, \tmp
    eor \reg, \reg, \tmp, lsl #2

    eor \tmp, \reg, \reg, lsr #1
    and \tmp, \tmp, \m1
    eor \reg, \reg, \tmp
    eor \reg, \reg, \tmp, lsl #1
.endm

/* Convert 64-bit lane (lo, hi) -> bit-interleaved (even, odd) */
.macro INTERLEAVE64 lo, hi, even, odd, tmp, m1, m2, m4, m8
    SPLIT_BITS32 \lo, \tmp, \m1, \m2, \m4, \m8
    SPLIT_BITS32 \hi, \tmp, \m1, \m2, \m4, \m8

    uxth \even, \lo
    orr  \even, \even, \hi, lsl #16

    lsr  \odd, \lo, #16
    lsr  \hi,  \hi, #16
    orr  \odd, \odd, \hi, lsl #16
.endm

/* Convert bit-interleaved (even, odd) -> standard 64-bit lane (lo, hi) */
.macro DEINTERLEAVE64 even, odd, lo, hi, tmp, m1, m2, m4, m8
    uxth \lo, \even
    orr  \lo, \lo, \odd, lsl #16

    lsr  \hi,  \even, #16
    lsr  \odd, \odd,  #16
    orr  \hi,  \hi, \odd, lsl #16

    MERGE_BITS32 \lo, \tmp, \m8, \m4, \m2, \m1
    MERGE_BITS32 \hi, \tmp, \m8, \m4, \m2, \m1
.endm

/*
 * 64-bit left rotation in bit-interleaved representation (Lecture Slides 38-39):
 *   - Even r = 2k   : R'_even = R_even <<< k,     R'_odd = R_odd  <<< k
 *   - Odd  r = 2k+1 : R'_even = R_odd  <<< (k+1), R'_odd = R_even <<< k
 */
.macro ROL64_BI even, odd, n, tmp
.if \n == 0
    /* No rotation */
.elseif (\n % 2) == 0
    ror \even, \even, #(32 - (\n / 2))
    ror \odd,  \odd,  #(32 - (\n / 2))
.elseif \n == 1
    mov \tmp,  \even
    ror \even, \odd, #31
    mov \odd,  \tmp
.else
    mov \tmp,  \even
    ror \even, \odd, #(31 - (\n / 2))
    ror \odd,  \tmp, #(32 - (\n / 2))
.endif
.endm

/*
 * Phase 1 (Lecture Slide 43): Compute column parities C[0..4]
 * Result: C[0]=(r2,r3), C[1]=(r4,r5), C[2]=(r6,r7), C[3]=(r8,r9), C[4]=(r10,r11)
 */
.macro PHASE1_THETA_PARITY src_base
    /* Row y = 0 */
    ldrd r2,  r3,  [sp, #(\src_base + 0)]
    ldrd r4,  r5,  [sp, #(\src_base + 8)]
    ldrd r6,  r7,  [sp, #(\src_base + 16)]
    ldrd r8,  r9,  [sp, #(\src_base + 24)]
    ldrd r10, r11, [sp, #(\src_base + 32)]

    /* Row y = 1 */
    ldrd r0, r1, [sp, #(\src_base + 40)]
    eor  r2, r2, r0
    eor  r3, r3, r1
    ldrd r0, r1, [sp, #(\src_base + 48)]
    eor  r4, r4, r0
    eor  r5, r5, r1
    ldrd r0, r1, [sp, #(\src_base + 56)]
    eor  r6, r6, r0
    eor  r7, r7, r1
    ldrd r0, r1, [sp, #(\src_base + 64)]
    eor  r8, r8, r0
    eor  r9, r9, r1
    ldrd r0, r1, [sp, #(\src_base + 72)]
    eor  r10, r10, r0
    eor  r11, r11, r1

    /* Row y = 2 */
    ldrd r0, r1, [sp, #(\src_base + 80)]
    eor  r2, r2, r0
    eor  r3, r3, r1
    ldrd r0, r1, [sp, #(\src_base + 88)]
    eor  r4, r4, r0
    eor  r5, r5, r1
    ldrd r0, r1, [sp, #(\src_base + 96)]
    eor  r6, r6, r0
    eor  r7, r7, r1
    ldrd r0, r1, [sp, #(\src_base + 104)]
    eor  r8, r8, r0
    eor  r9, r9, r1
    ldrd r0, r1, [sp, #(\src_base + 112)]
    eor  r10, r10, r0
    eor  r11, r11, r1

    /* Row y = 3 */
    ldrd r0, r1, [sp, #(\src_base + 120)]
    eor  r2, r2, r0
    eor  r3, r3, r1
    ldrd r0, r1, [sp, #(\src_base + 128)]
    eor  r4, r4, r0
    eor  r5, r5, r1
    ldrd r0, r1, [sp, #(\src_base + 136)]
    eor  r6, r6, r0
    eor  r7, r7, r1
    ldrd r0, r1, [sp, #(\src_base + 144)]
    eor  r8, r8, r0
    eor  r9, r9, r1
    ldrd r0, r1, [sp, #(\src_base + 152)]
    eor  r10, r10, r0
    eor  r11, r11, r1

    /* Row y = 4 */
    ldrd r0, r1, [sp, #(\src_base + 160)]
    eor  r2, r2, r0
    eor  r3, r3, r1
    ldrd r0, r1, [sp, #(\src_base + 168)]
    eor  r4, r4, r0
    eor  r5, r5, r1
    ldrd r0, r1, [sp, #(\src_base + 176)]
    eor  r6, r6, r0
    eor  r7, r7, r1
    ldrd r0, r1, [sp, #(\src_base + 184)]
    eor  r8, r8, r0
    eor  r9, r9, r1
    ldrd r0, r1, [sp, #(\src_base + 192)]
    eor  r10, r10, r0
    eor  r11, r11, r1
.endm

/*
 * Phase 2 (Lecture Slide 43): Compute Theta differences D[x] = C[x-1] ^ ROL(C[x+1], 1)
 * Stored at [sp, #408..440]. Barrel shifter combines rotate + XOR in one instruction.
 */
.macro PHASE2_THETA_DIFF
    /* D[0] = C[4] ^ ROL(C[1], 1) */
    eor  r0, r10, r5, ror #31
    eor  r1, r11, r4
    strd r0, r1, [sp, #408]

    /* D[1] = C[0] ^ ROL(C[2], 1) */
    eor  r0, r2, r7, ror #31
    eor  r1, r3, r6
    strd r0, r1, [sp, #416]

    /* D[2] = C[1] ^ ROL(C[3], 1) */
    eor  r0, r4, r9, ror #31
    eor  r1, r5, r8
    strd r0, r1, [sp, #424]

    /* D[3] = C[2] ^ ROL(C[4], 1) */
    eor  r0, r6, r11, ror #31
    eor  r1, r7, r10
    strd r0, r1, [sp, #432]

    /* D[4] = C[3] ^ ROL(C[0], 1) */
    eor  r0, r8, r3, ror #31
    eor  r1, r9, r2
    strd r0, r1, [sp, #440]
.endm

/*
 * Phase 3 (Lecture Slide 43): Process one output plane (Theta + Rho + Pi + Chi + Iota)
 * Uses Arm BIC (AND-NOT) for Chi instead of lane complementing (Slide 48).
 */
.macro PHASE3_PLANE src_base, dst_base, row_off, i0, d0, rot0, i1, d1, rot1, i2, d2, rot2, i3, d3, rot3, i4, d4, rot4, use_iota
    /* B[0] = ROL(A[i0] ^ D[d0], rot0) */
    ldrd r2,  r3, [sp, #(\src_base + \i0*8)]
    ldrd r12, lr, [sp, #\d0]
    eor  r2, r2, r12
    eor  r3, r3, lr
    ROL64_BI r2, r3, \rot0, r12

    /* B[1] = ROL(A[i1] ^ D[d1], rot1) */
    ldrd r4,  r5, [sp, #(\src_base + \i1*8)]
    ldrd r12, lr, [sp, #\d1]
    eor  r4, r4, r12
    eor  r5, r5, lr
    ROL64_BI r4, r5, \rot1, r12

    /* B[2] = ROL(A[i2] ^ D[d2], rot2) */
    ldrd r6,  r7, [sp, #(\src_base + \i2*8)]
    ldrd r12, lr, [sp, #\d2]
    eor  r6, r6, r12
    eor  r7, r7, lr
    ROL64_BI r6, r7, \rot2, r12

    /* B[3] = ROL(A[i3] ^ D[d3], rot3) */
    ldrd r8,  r9, [sp, #(\src_base + \i3*8)]
    ldrd r12, lr, [sp, #\d3]
    eor  r8, r8, r12
    eor  r9, r9, lr
    ROL64_BI r8, r9, \rot3, r12

    /* B[4] = ROL(A[i4] ^ D[d4], rot4) */
    ldrd r10, r11, [sp, #(\src_base + \i4*8)]
    ldrd r12, lr,  [sp, #\d4]
    eor  r10, r10, r12
    eor  r11, r11, lr
    ROL64_BI r10, r11, \rot4, r12

    /* Chi: E[0, y] = B[0] ^ (~B[1] & B[2]) (+ Iota on plane y=0) */
    bic  r0, r6, r4
    bic  r1, r7, r5
    eor  r0, r0, r2
    eor  r1, r1, r3
.if \use_iota == 1
    ldr  r12, [sp, #452]
    ldrd r12, lr, [r12]
    eor  r0, r0, r12
    eor  r1, r1, lr
    ldr  r12, [sp, #452]
    add  r12, r12, #8
    str  r12, [sp, #452]
.endif
    strd r0, r1, [sp, #(\dst_base + \row_off + 0)]

    /* Chi: E[1, y] = B[1] ^ (~B[2] & B[3]) */
    bic  r0, r8, r6
    bic  r1, r9, r7
    eor  r0, r0, r4
    eor  r1, r1, r5
    strd r0, r1, [sp, #(\dst_base + \row_off + 8)]

    /* Chi: E[2, y] = B[2] ^ (~B[3] & B[4]) */
    bic  r0, r10, r8
    bic  r1, r11, r9
    eor  r0, r0, r6
    eor  r1, r1, r7
    strd r0, r1, [sp, #(\dst_base + \row_off + 16)]

    /* Chi: E[3, y] = B[3] ^ (~B[4] & B[0]) */
    bic  r0, r2, r10
    bic  r1, r3, r11
    eor  r0, r0, r8
    eor  r1, r1, r9
    strd r0, r1, [sp, #(\dst_base + \row_off + 24)]

    /* Chi: E[4, y] = B[4] ^ (~B[0] & B[1]) */
    bic  r0, r4, r2
    bic  r1, r5, r3
    eor  r0, r0, r10
    eor  r1, r1, r11
    strd r0, r1, [sp, #(\dst_base + \row_off + 32)]
.endm

/*
 * Stack layout (456 bytes):
 *   [sp, #0..199]   : Buffer A (25 lanes x 8 bytes, bit-interleaved)
 *   [sp, #200..399] : Buffer E (25 lanes x 8 bytes, bit-interleaved)
 *   [sp, #408..447] : Theta differences D[0..4] (5 lanes x 8 bytes)
 *   [sp, #448]      : Saved state pointer (r0)
 *   [sp, #452]      : Pointer to current round constant
 */
.global KeccakF1600_StatePermute
.type KeccakF1600_StatePermute, %function
.align 2
KeccakF1600_StatePermute:
    push {r4-r11, lr}
    sub  sp, sp, #456

    str  r0, [sp, #448]
    adr  r1, KeccakF_RoundConstants_BI
    str  r1, [sp, #452]

    /* Load Hacker's Delight bit-interleaving masks (Slide 40) */
    movw r8,  #0x2222
    movt r8,  #0x2222
    movw r9,  #0x0c0c
    movt r9,  #0x0c0c
    movw r10, #0x00f0
    movt r10, #0x00f0
    movw r11, #0xff00

    /* Convert input state[0..24] -> bit-interleaved buffer A at [sp, #0..199] */
    mov  r1, sp
    movs r12, #25
interleave_in_loop:
    ldrd r2, r3, [r0], #8
    INTERLEAVE64 r2, r3, r4, r5, r6, r8, r9, r10, r11
    strd r4, r5, [r1], #8
    subs r12, r12, #1
    bne  interleave_in_loop

    /* 24 rounds (unrolled by 2: even round A -> E, odd round E -> A) */
round_loop:
    /* Even round: A -> E */
    PHASE1_THETA_PARITY 0
    PHASE2_THETA_DIFF
    PHASE3_PLANE 0, 200,   0,  0,408, 0,  6,416,44, 12,424,43, 18,432,21, 24,440,14, 1
    PHASE3_PLANE 0, 200,  40,  3,432,28,  9,440,20, 10,408, 3, 16,416,45, 22,424,61, 0
    PHASE3_PLANE 0, 200,  80,  1,416, 1,  7,424, 6, 13,432,25, 19,440, 8, 20,408,18, 0
    PHASE3_PLANE 0, 200, 120,  4,440,27,  5,408,36, 11,416,10, 17,424,15, 23,432,56, 0
    PHASE3_PLANE 0, 200, 160,  2,424,62,  8,432,55, 14,440,39, 15,408,41, 21,416, 2, 0

    /* Odd round: E -> A */
    PHASE1_THETA_PARITY 200
    PHASE2_THETA_DIFF
    PHASE3_PLANE 200, 0,   0,  0,408, 0,  6,416,44, 12,424,43, 18,432,21, 24,440,14, 1
    PHASE3_PLANE 200, 0,  40,  3,432,28,  9,440,20, 10,408, 3, 16,416,45, 22,424,61, 0
    PHASE3_PLANE 200, 0,  80,  1,416, 1,  7,424, 6, 13,432,25, 19,440, 8, 20,408,18, 0
    PHASE3_PLANE 200, 0, 120,  4,440,27,  5,408,36, 11,416,10, 17,424,15, 23,432,56, 0
    PHASE3_PLANE 200, 0, 160,  2,424,62,  8,432,55, 14,440,39, 15,408,41, 21,416, 2, 0

    ldr  r0, [sp, #452]
    adr  r1, KeccakF_RoundConstants_BI_end
    cmp  r0, r1
    bne  round_loop

    /* Convert bit-interleaved buffer A -> standard 64-bit state[0..24] */
    movw r8,  #0x2222
    movt r8,  #0x2222
    movw r9,  #0x0c0c
    movt r9,  #0x0c0c
    movw r10, #0x00f0
    movt r10, #0x00f0
    movw r11, #0xff00

    ldr  r0, [sp, #448]
    mov  r1, sp
    movs r12, #25
deinterleave_out_loop:
    ldrd r2, r3, [r1], #8
    DEINTERLEAVE64 r2, r3, r4, r5, r6, r8, r9, r10, r11
    strd r4, r5, [r0], #8
    subs r12, r12, #1
    bne  deinterleave_out_loop

    add  sp, sp, #456
    pop  {r4-r11, pc}

/* Pre-interleaved round constants (even word, odd word) */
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