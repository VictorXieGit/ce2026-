# Part B: Optimization Techniques Explained (ML-KEM-768 on Cortex-M4)

This file explains, with small examples, every idea used in the ML-KEM part of the project. It is meant as study material for the presentation and as background for the report. The code lives in `ml-kem/`.

Notation: `q = 3329` (the ML-KEM modulus), a polynomial has `256` coefficients stored as `int16_t`.

---

## 1. Keccak: Which Implementation and Why

**Choice:** the Keccak-f[1600] permutation from **pqm4**, file `common/keccakf1600.S`
(https://github.com/mupq/pqm4/blob/master/common/keccakf1600.S), with the header `keccakf1600.h` from mupq (https://github.com/mupq/mupq/blob/master/common/keccakf1600.h).

* Written by the Keccak team for **XKCP** (https://github.com/XKCP/XKCP) and further optimized by **Alexandre Adomnicăi**. License: **CC0** (public domain), so it may be copied with attribution.
* It is the Keccak used by all ML-KEM implementations in pqm4, the standard benchmarking framework for post-quantum crypto on Cortex-M4. Using it makes our results directly comparable with the literature.
* The project description explicitly allows a fast Keccak from the literature, without code size limit.

**Why it is faster than my Part A code:** both use *bit interleaving*, but pqm4 **keeps the state interleaved all the time**. The conversion only happens when message bytes are XORed into the state (`KeccakF1600_StateXORBytes`) or output bytes are read (`KeccakF1600_StateExtractBytes`). My Part A permutation converted in and out at every call.

### Bit interleaving in one example
A 64-bit rotation on a 32-bit CPU normally needs about 5 instructions (shift both halves, combine). With interleaving, a lane is stored as two words: one with the **even** bits, one with the **odd** bits. A rotation by `2k` becomes a rotation by `k` of each word, and the Cortex-M4 does a 32-bit rotation for free inside another instruction (barrel shifter).

Small 8-bit example, lane `b7..b0 = 1011 0010`:

| | lane | even bits (b6 b4 b2 b0) | odd bits (b7 b5 b3 b1) |
|---|---|---|---|
| before | `1011 0010` | `0100` | `1101` |
| rotate lane left by 2 | `1100 1010` | `1000` = rotl(`0100`, 1) | `1011` = rotl(`1101`, 1) |

An odd rotation (2k+1) swaps the roles of the two words and rotates one of them by k+1, the other by k.

### What we had to change
Because the state is interleaved, `fips202.c` must never read or write `s[i]` directly any more. Every `s[i/8] ^= byte << ...` became `KeccakF1600_StateXORBytes(s, in, pos, len)`, and every byte read became `KeccakF1600_StateExtractBytes(s, out, pos, len)`. The API in `fips202.h` stayed the same.

---

## 2. Packed Halfwords ("SIMD within a register")

The Cortex-M4 has DSP instructions that treat a 32-bit register as **two 16-bit lanes**. Since ML-KEM coefficients are 16-bit, one `LDR` loads two coefficients and one instruction can process both.

```
register = (c1 << 16) | (c0 & 0xffff)     top half = c1, bottom half = c0
```

Example with `SADD16` (two independent 16-bit additions):

```
A = 0x0003_FFFE   -> (3 | -2)
B = 0x0001_0005   -> (1 |  5)
SADD16 R, A, B    -> (4 |  3) = 0x0004_0003
```

Useful instructions:

| Instruction | Effect |
|---|---|
| `SADD16 / SSUB16` | two 16-bit additions / subtractions |
| `SMULBB, SMULBT, SMULTB, SMULTT` | 16×16→32 multiply of chosen halves (B = bottom, T = top) |
| `SMLABB, SMLATB …` | same plus a 32-bit accumulate |
| `SMUADX` | `bottom(a)·top(b) + top(a)·bottom(b)` in **one** instruction |
| `PKHBT / PKHTB` | pack two halves from two registers into one |

Compared with C, which loads and stores every coefficient separately (`LDRSH` / `STRH`), this halves the memory traffic.

---

## 3. Montgomery Multiplication (2 instructions)

**Problem:** after `a·b` the product is 32 bits, and we need it back modulo `q` without a division.

**Idea:** with `R = 2^16`, compute `a·b·R⁻¹ mod q` instead. Division by `R` is a free shift.
1. `t = (a·b) · (−q⁻¹) mod 2^16`  (only the low 16 bits)
2. `a·b + t·q` is now divisible by `2^16`, so `(a·b + t·q) >> 16 ≡ a·b·R⁻¹ (mod q)`.

**Worked example** (`−q⁻¹ mod 2^16 = 3327`, because `3329·3327 ≡ −1 mod 2^16`):

```
a·b = 1000 · 2000 = 2,000,000
low 16 bits (signed)  = -31,616
t = -31,616 · 3327 mod 2^16 (signed) = -1,152
a·b + t·q = 2,000,000 - 1,152·3329 = -1,835,008 = -28 · 65536
result = -28   and indeed 1000·2000·2^-16 ≡ -28 ≡ 3301 (mod 3329)
```

**On the Cortex-M4:** keep `qq = (3327 << 16) | 3329` in one register:

```
SMULBT t, a, qq       @ t = low16(a) · 3327          (step 1)
SMLABB a, qq, t, a    @ a = 3329 · low16(t) + a      (step 2)
                      @ result is in the TOP half of a
```

The result being in the top half is convenient: `PKHTB` then packs two results into one word for free.

---

## 4. Barrett Reduction (bit-exact with C)

Barrett reduces any `int16` to the centered range `{−1664 … 1664}` by approximating the division with a multiplication:

```
v = round(2^26 / q) = 20159
t = (v·a + 2^25) >> 26        @ ≈ round(a / q)
result = a − t·q
```

Examples: `a = 10000 → t = 3 → 10000 − 9987 = 13`; `a = −7000 → t = −2 → −7000 + 6658 = −342`.

In assembly (`barrett2` macro in `macros.i`), for two coefficients: `SMLABB/SMLATB` compute `v·a + 2^25` in one instruction each (the multiply-accumulate adds the rounding constant), `ASR #26`, `SMULBB` by `q`, `PKHBT` to pack, `SSUB16` to subtract. We use **exactly** the same constant and rounding as the C code, because the output of `poly_reduce` is later serialized: it must be identical. `bench.c` checks all 65,536 possible inputs.

---

## 5. The NTT and Its Butterflies

The NTT turns a polynomial multiplication (256² operations) into pointwise products. It is computed in 7 *layers*. Each layer does 128 **butterflies** (Cooley–Tukey):

```
t      = ζ · b      (Montgomery multiplication)
a_new  = a + t
b_new  = a − t
```

Example with `q = 3329`, `a = 100`, `b = 200`, `ζ = 17` (ignoring the Montgomery factor): `t = 3400 mod q = 71`, so `a_new = 171`, `b_new = 29`.

In layer `len`, `a = r[j]` and `b = r[j + len]`, and all `j` inside one *group* use the same `ζ`.

### Two butterflies per iteration
Since `len ≥ 2` in every layer, `r[j]` and `r[j+1]` are in the same group, so they share `ζ`. One iteration of `ntt_asm` does:

```
LDR   B, [j+len]          @ (b1 | b0)
LDR   A, [j]              @ (a1 | a0)
SMULBB t0, ζ, B           @ ζ·b0
SMULBT t1, ζ, B           @ ζ·b1
montgomery t0 ; montgomery t1
PKHTB T, t1, t0, ASR #16  @ (t1 | t0)
SSUB16 B', A, T           @ (a1−t1 | a0−t0)
SADD16 A', A, T           @ (a1+t1 | a0+t0)
STR B' ; STR A'
```

### Why the NTT is only 108 bytes
* **No unrolling at all**: three nested loops (layer, group, butterfly).
* **Pointers as loop counters**: the end of a group and the end of the polynomial are addresses, so the loops end with `CMP ptr, end` without extra counters.
* **Post-indexed addressing**: `LDRH ζ, [r1], #2` and `STR A', [r3], #4` load/store *and* advance the pointer in one instruction.
* **No reductions between layers**: each layer grows coefficients by less than `q`, and `8q < 2^15`, so 7 layers fit in `int16`. Only one Barrett reduction at the end (in `poly_ntt`).
* **Twiddles are not code**: the existing `zetas` table is reused.

**Trade-off (for later versions):** speed would improve by *merging layers* (doing 2–3 layers on 4–8 coefficients kept in registers, so they are loaded and stored once instead of 2–3 times) or by unrolling, but each of those costs code size. Version 1 is the "smallest" point of this trade-off.

---

## 6. Inverse NTT (Gentleman–Sande)

The inverse uses the opposite butterfly:

```
a_new = a + b              (then Barrett, to stop the growth)
b_new = ζ · (b − a)        (Montgomery)
```

At the end every coefficient is multiplied by `f = 1441`, which undoes the factor `128` of the transform and puts the result in Montgomery form.

**Register-sharing trick:** this butterfly needs `q`, `−q⁻¹`, `ζ`, the Barrett constant `v = 20159` and the rounding constant `2^25`. The ARM has only 14 usable registers. Since `ζ` and `v` are 16-bit, they are stored in **one** register: `r6 = (ζ << 16) | v`, rebuilt once per group with `PKHBT r6, r6, ζ, LSL #16`. Then `SMULTB` uses the top half (ζ) and `SMLABB` the bottom half (v).

---

## 7. Base Multiplication and Lazy Reduction

After the NTT, multiplying two polynomials means 128 small products in `Z_q[X]/(X² − ζ)`:

```
(a0 + a1·X)(b0 + b1·X) mod (X² − ζ):
r0 = a1·b1·ζ + a0·b0
r1 = a0·b1 + a1·b0
```

The C code calls `fqmul` 5 times (5 Montgomery reductions). The assembly uses 3:

* **`r1` in one instruction:** `SMUADX r, A, B` computes `a0·b1 + a1·b0` directly from the packed registers, then **one** reduction for the sum.
* **Lazy reduction for `r0`:** first `x = mont(a1·b1)`, then `SMULTB` computes `x·ζ` and `SMLABB` *adds* `a0·b0` **before** reducing: `r0 = mont(x·ζ + a0·b0)`.

Lazy reduction = add several products first, reduce once. It is valid as long as the sum stays below the input bound of Montgomery (`|a| < 2^15·q ≈ 1.09·10^8`). Here `|x·ζ + a0·b0| < q·q/2 + q² ≈ 1.7·10^7`, which is safe.

The second product of each group uses `−ζ`, obtained with one `NEG` instead of loading it.

---

## 8. Bulk Memory Access (LDM / STM)

`poly_add` and `poly_sub` have almost no arithmetic, so they are limited by memory traffic. `LDM r1!, {r3-r6}` loads 4 words (8 coefficients) in one instruction, and on the Cortex-M4 it costs `1 + n` cycles instead of `2n` for separate loads. With `SADD16` doing two additions at once, 8 coefficients cost: 2 `LDM`, 4 `SADD16`, 1 `STM`.

`LDM/STM` require word-aligned addresses, so `poly` is declared `__attribute__((aligned(4)))`.

---

## 9. Constant-Time Rules Followed

A side-channel attacker can measure time or watch memory access patterns. All the assembly respects:

* **No branch depending on secret data**: the only branches are loop ends on fixed addresses.
* **No memory address depending on secret data**: twiddles are read sequentially, coefficients by fixed offsets.
* **Fixed-latency instructions**: the Cortex-M4 DSP multiplies (`SMULxy`, `SMLAxy`, `SMUADX`) take one cycle regardless of the operands (unlike division, which is avoided entirely thanks to Montgomery and Barrett).

---

## 10. How We Measure Without a Cycle Counter

QEMU does not emulate CPU timing, so `hal_get_time()` is meaningless there. Our method:

1. Run QEMU with `-accel tcg,one-insn-per-tb=on -d exec,nochain`: it logs **one line per executed instruction**.
2. `ml-kem/tools/icount.c` counts the lines between two calls to `hal_get_time()`. Since `test.c` and `bench.c` already wrap every benchmark in `hal_get_time()` calls, no test code had to change.
3. `tools/bench-qemu.sh` subtracts the cost of an empty benchmark (`overhead`) and prints a table.

Instruction counts are a good indicator, not exact cycles: on the real Cortex-M4 loads cost 2 cycles (1 when pipelined), taken branches 2–4, multiplies 1. The final numbers come from the STM32F407 board with the same firmware (`make flash-bench-stm32 PLATFORM=stm32`).

---

## 11. References

* M. J. Kannwischer, J. Rijneveld, P. Schwabe, K. Stoffelen, *"pqm4: Testing and Benchmarking NIST PQC on ARM Cortex-M4"*, https://eprint.iacr.org/2019/844, code: https://github.com/mupq/pqm4
* XKCP, the eXtended Keccak Code Package: https://github.com/XKCP/XKCP
* L. Botros, M. J. Kannwischer, P. Schwabe, *"Memory-Efficient High-Speed Implementation of Kyber on Cortex-M4"*, AFRICACRYPT 2019, https://eprint.iacr.org/2019/489 (packed Montgomery with `SMULBT`/`SMLABB`, `SMUADX` in base multiplication)
* E. Alkim, Y. A. Bilgin, M. Cenk, F. Gérard, *"Cortex-M4 Optimizations for {R,M}LWE Schemes"*, TCHES 2020, https://eprint.iacr.org/2020/012 (layer merging, lazy reduction)
* FIPS 203, *Module-Lattice-Based Key-Encapsulation Mechanism Standard*, NIST 2024
* H. S. Warren, *Hacker's Delight* (bit interleaving)
