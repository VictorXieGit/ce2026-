@ macros.i - shared macros for the ML-KEM assembly (ce2026 Part B)
@
@ Packed representation: one 32-bit register holds two int16 coefficients,
@   reg = (c1 << 16) | (c0 & 0xffff)      (c0 = "bottom" half, c1 = "top" half)
@ so one LDR/STR moves two coefficients and the DSP instructions
@ (SMULxy, SMLAxy, SADD16, SSUB16, PKHxx) work on each half.
@
@ Constants register "qq" (built with movw/movt):
@   bottom half = q       = 3329
@   top half    = -q^-1 mod 2^16 = 3327
@
@ montgomery qq, a, tmp
@   in : a   = 32-bit product, |a| < 2^15 * q
@   out: top half of a = a * 2^-16 mod q, in (-q, q)   (bottom half = 0)
@   t   = lo16(a) * (-q^-1)   (only the low 16 bits matter)
@   a   = a + lo16(t) * q     (now divisible by 2^16)
.macro montgomery qq, a, tmp
    smulbt  \tmp, \a, \qq
    smlabb  \a, \qq, \tmp, \a
.endm

@ barrett2 a, v, rnd, qq, t0, t1
@   Reduce both halves of a to the centered representative in
@   {-(q-1)/2, ..., (q-1)/2}  (bit-exact with the C barrett_reduce).
@   v   = 20159 = round(2^26 / q)   (bottom half used)
@   rnd = 2^25 (rounding constant)
@   t = (v*a + 2^25) >> 26 ;  a = a - t*q
.macro barrett2 a, v, rnd, qq, t0, t1
    smlabb  \t0, \a, \v, \rnd
    smlatb  \t1, \a, \v, \rnd
    asr     \t0, \t0, #26
    asr     \t1, \t1, #26
    smulbb  \t0, \t0, \qq
    smulbb  \t1, \t1, \qq
    pkhbt   \t0, \t0, \t1, lsl #16
    ssub16  \a, \a, \t0
.endm
