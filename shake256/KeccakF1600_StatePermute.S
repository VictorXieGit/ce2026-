.syntax unified
.cpu cortex-m4
.thumb

/* Macro de rotation gauche 64 bits (0 <= n <= 63) sur la paire (lo, hi) */
.macro ROL64 lo, hi, n, t0, t1
.if \n == 0
    /* Rien à faire */
.elseif \n < 32
    lsl \t0, \lo, #\n
    orr \t0, \t0, \hi, lsr #(32 - \n)
    lsl \t1, \hi, #\n
    orr \hi, \t1, \lo, lsr #(32 - \n)
    mov \lo, \t0
.elseif \n == 32
    mov \t0, \lo
    mov \lo, \hi
    mov \hi, \t0
.else
    lsl \t0, \hi, #(\n - 32)
    orr \t0, \t0, \lo, lsr #(64 - \n)
    lsl \t1, \lo, #(\n - 32)
    orr \hi, \t1, \hi, lsr #(64 - \n)
    mov \lo, \t0
.endif
.endm

/* Calcul des parités de colonnes BCa..BCu dans r2..r11 depuis src_base */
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

/* Calcul de Da..Du sur la pile à [sp, #408..440] depuis BCa..BCu (r2..r11) */
.macro COMPUTE_D
    /* Da = BCu ^ ROL(BCe, 1) */
    lsl r0, r4, #1
    orr r0, r0, r5, lsr #31
    lsl r1, r5, #1
    orr r1, r1, r4, lsr #31
    eor r0, r0, r10
    eor r1, r1, r11
    strd r0, r1, [sp, #408]

    /* De = BCa ^ ROL(BCi, 1) */
    lsl r0, r6, #1
    orr r0, r0, r7, lsr #31
    lsl r1, r7, #1
    orr r1, r1, r6, lsr #31
    eor r0, r0, r2
    eor r1, r1, r3
    strd r0, r1, [sp, #416]

    /* Di = BCe ^ ROL(BCo, 1) */
    lsl r0, r8, #1
    orr r0, r0, r9, lsr #31
    lsl r1, r9, #1
    orr r1, r1, r8, lsr #31
    eor r0, r0, r4
    eor r1, r1, r5
    strd r0, r1, [sp, #424]

    /* Do = BCi ^ ROL(BCu, 1) */
    lsl r0, r10, #1
    orr r0, r0, r11, lsr #31
    lsl r1, r11, #1
    orr r1, r1, r10, lsr #31
    eor r0, r0, r6
    eor r1, r1, r7
    strd r0, r1, [sp, #432]

    /* Du = BCo ^ ROL(BCa, 1) */
    lsl r0, r2, #1
    orr r0, r0, r3, lsr #31
    lsl r1, r3, #1
    orr r1, r1, r2, lsr #31
    eor r0, r0, r8
    eor r1, r1, r9
    strd r0, r1, [sp, #440]
.endm

/* Étapes Theta (application) + Rho + Pi + Chi (+ Iota) pour une ligne de 5 voies */
.macro PROCESS_ROW src_base, dst_base, row_off, i0, d0, rot0, i1, d1, rot1, i2, d2, rot2, i3, d3, rot3, i4, d4, rot4, use_iota
    /* Voie 0 -> BCa (r2, r3) */
    ldrd r2, r3, [sp, #(\src_base + \i0*8)]
    ldrd r12, lr, [sp, #\d0]
    eor r2, r2, r12
    eor r3, r3, lr
    ROL64 r2, r3, \rot0, r12, lr

    /* Voie 1 -> BCe (r4, r5) */
    ldrd r4, r5, [sp, #(\src_base + \i1*8)]
    ldrd r12, lr, [sp, #\d1]
    eor r4, r4, r12
    eor r5, r5, lr
    ROL64 r4, r5, \rot1, r12, lr

    /* Voie 2 -> BCi (r6, r7) */
    ldrd r6, r7, [sp, #(\src_base + \i2*8)]
    ldrd r12, lr, [sp, #\d2]
    eor r6, r6, r12
    eor r7, r7, lr
    ROL64 r6, r7, \rot2, r12, lr

    /* Voie 3 -> BCo (r8, r9) */
    ldrd r8, r9, [sp, #(\src_base + \i3*8)]
    ldrd r12, lr, [sp, #\d3]
    eor r8, r8, r12
    eor r9, r9, lr
    ROL64 r8, r9, \rot3, r12, lr

    /* Voie 4 -> BCu (r10, r11) */
    ldrd r10, r11, [sp, #(\src_base + \i4*8)]
    ldrd r12, lr, [sp, #\d4]
    eor r10, r10, r12
    eor r11, r11, lr
    ROL64 r10, r11, \rot4, r12, lr

    /* Chi + Iota optionnel */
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

    /* Sauvegarde du pointeur state (r0) et initialisation du pointeur de constantes */
    str r0, [sp, #448]
    adr r1, KeccakF_RoundConstants
    str r1, [sp, #452]

    /* Copie de state[0..24] vers le tampon A sur la pile [sp, #0..199] */
    mov r2, sp
    movs r3, #25
copy_in_loop:
    ldrd r4, r5, [r0], #8
    strd r4, r5, [r2], #8
    subs r3, r3, #1
    bne copy_in_loop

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

    /* Vérification fin des 24 tours */
    ldr r0, [sp, #452]
    adr r1, KeccakF_RoundConstants_end
    cmp r0, r1
    bne round_loop

    /* Copie du tampon A [sp, #0..199] vers state[0..24] */
    ldr r0, [sp, #448]
    mov r2, sp
    movs r3, #25
copy_out_loop:
    ldrd r4, r5, [r2], #8
    strd r4, r5, [r0], #8
    subs r3, r3, #1
    bne copy_out_loop

    add sp, sp, #456
    pop {r4-r11, pc}

.align 3
KeccakF_RoundConstants:
    .word 0x00000001, 0x00000000
    .word 0x00008082, 0x00000000
    .word 0x0000808a, 0x80000000
    .word 0x80008000, 0x80000000
    .word 0x0000808b, 0x00000000
    .word 0x80000001, 0x00000000
    .word 0x80008081, 0x80000000
    .word 0x00008009, 0x80000000
    .word 0x0000008a, 0x00000000
    .word 0x00000088, 0x00000000
    .word 0x80008009, 0x00000000
    .word 0x8000000a, 0x00000000
    .word 0x8000808b, 0x00000000
    .word 0x0000008b, 0x80000000
    .word 0x00008089, 0x80000000
    .word 0x00008003, 0x80000000
    .word 0x00008002, 0x80000000
    .word 0x00000080, 0x80000000
    .word 0x0000800a, 0x00000000
    .word 0x8000000a, 0x80000000
    .word 0x80008081, 0x80000000
    .word 0x00008080, 0x80000000
    .word 0x80000001, 0x00000000
    .word 0x80008008, 0x80000000
KeccakF_RoundConstants_end:

.size KeccakF1600_StatePermute, .-KeccakF1600_StatePermute