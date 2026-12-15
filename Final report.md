# Project Report — Cryptographic Engineering 2026

This report covers **Part A** (SHAKE256 / Keccak-f[1600], Sections 1–6) and **Part B** (ML-KEM-768, Sections 7–13). Each optimization is given with its pseudocode where it is used, and **Part C** (Section 14) maps every trick to the research paper it comes from. These papers were the starting point for optimizing the C code.

## Part A: Optimization of SHAKE256 on Arm Cortex-M4

### 1. Introduction and AI Usage

For Part A (Classical Cryptography), I chose to optimize the **SHAKE256** extendable-output function (FIPS 202) on the **STM32F407VG** microcontroller (Arm Cortex-M4). The goal is to rewrite the **Keccak-$f[1600]$** permutation in Armv7E-M assembly as fast as possible while meeting the project constraints:

* **Code size:** the permutation must not exceed **4,096 bytes** (no round unrolling). All my versions keep the loop structure of the C reference, which runs the 24 rounds as 12 iterations of 2 rounds (`round += 2`, alternating between two state copies); no further rounds are unrolled.
* **Constant time:** no secret-dependent branches or memory accesses.
* **Correctness:** all test vectors pass on QEMU and on the STM32F407 board.

#### AI Tools Usage Statement
In accordance with the course AI policy, I used an AI assistant (Claude, by Anthropic). I first implemented the algorithms of Parts A and B myself from the C reference code and the pseudocode of the papers listed in Part C, and the AI was used to correct and debug these implementations. For Version 3 of the Keccak permutation (Section 5), the AI generated the assembly from the lazy-rotation and early-parity techniques of [BK22, HAZ+24, BDPVV12]. The AI also helped write this report. I reviewed and tested all code on the board, and I can explain every part of it.

### 2. Optimization Plan

1. **Version 1 (direct translation of the C code):** each 64-bit lane in a pair of 32-bit registers, two state buffers, `BIC` for $\chi$.
2. **Version 2 (techniques of the lectures):** bit-interleaving, rotations folded into the barrel shifter, plane-per-plane processing with `BIC`.
3. **Version 3 (techniques of the literature, on top of Version 2):** lazy rotation, early parity for $\theta$, and memory access pipelining.
4. **Evaluation:** cycles against the C baseline and the state of the art, code size and stack.

### 3. Version 1: Direct Translation from C

Version 1 translates the C reference, which already uses the plane-per-plane structure of the Keccak team [BDPVV12, Sec. 2.4] with two rounds per loop iteration, directly into assembly:

* each 64-bit lane is a `(lo, hi)` register pair, loaded and stored with `LDRD`/`STRD`;
* two 200-byte state buffers on the stack alternate as input and output of the rounds;
* $\chi$ uses the native `BIC` (and-not) instruction, so the lane complementing transform of [BDPVV12, Sec. 2.2] is not needed.

It runs in **18,466 cycles** (−6.4% vs. C) with **3,776 bytes** of code. The speedup is limited by the `(lo, hi)` layout: every 64-bit rotation of $\rho$ still needs **5 instructions** (`LSL`, `LSR`, `ORR` across the two halves).

### 4. Version 2: Bit-Interleaving and Course Techniques

To overcome the 64-bit rotation bottleneck, I applied the 32-bit techniques of the lectures, which come from the Keccak implementation overview [BDPVV12] and *Hacker's Delight* [War12].

#### 4.1 Techniques Applied from Class
1. **Bit-interleaving (Slides 37–40, [BDPVV12, Sec. 2.1]):** each 64-bit lane is split into a word of its even bits and a word of its odd bits, with the *Hacker's Delight* delta swaps of Slide 40 [War12] (masks `0x22222222`, `0x0C0C0C0C`, `0x00F000F0`, `0x0000FF00`); the conversion is reversed after the 24 rounds. A 64-bit rotation then becomes two independent 32-bit rotations:

```
function DELTA_SWAP(x, m, s):          # swap bits selected by m with the bits s higher
    t = (x ⊕ (x >> s)) ∧ m             # eor t, x, x, lsr #s ; and t, t, m
    return x ⊕ t ⊕ (t << s)            # eor x, x, t ; eor x, x, t, lsl #s

function INTERLEAVE(lo, hi):           # lane = hi:lo  ->  (even bits, odd bits)
    for (m, s) in [(0x22222222,1), (0x0C0C0C0C,2), (0x00F000F0,4), (0x0000FF00,8)]:
        lo = DELTA_SWAP(lo, m, s); hi = DELTA_SWAP(hi, m, s)  # [odd | even] per word
    even = (hi << 16) | (lo ∧ 0xFFFF)
    odd  = (hi ∧ 0xFFFF0000) | (lo >> 16)
    return (even, odd)

function ROL64_BI(even, odd, r):       # 64-bit rotation = two 32-bit rotations
    if r = 2k:     return (ROL(even, k),   ROL(odd, k))
    if r = 2k+1:   return (ROL(odd, k+1),  ROL(even, k))     # halves swap roles
```

2. **Rotations in the barrel shifter (Slides 38–39, 48):** the Cortex-M4 can rotate the second operand of an ALU instruction for free, so in $\theta$ the 1-bit rotation of $D[x] = C[x-1] \oplus \text{ROL}(C[x+1], 1)$ costs nothing:

```
for x in 0..4:
    D[x].even = C[x-1].even ⊕ ROR(C[x+1].odd, 31)    # one eor with ror #31
    D[x].odd  = C[x-1].odd  ⊕ C[x+1].even
```

3. **Plane-per-plane processing and `BIC` (Slides 43, 48, [BDPVV12, Sec. 2.4]):** each round runs the three phases of Slide 43 (column parities, $D$, then one output plane at a time), and $\chi$ uses the native `BIC` instead of the lane complementing transform:

```
for y in 0..4:                                       # output plane
    for x in 0..4:
        (x', y') = source lane of B[x, y] under π
        B[x] = ROL64_BI(A[x', y'] ⊕ D[x'], r[x', y']) # θ + ρ + π
    for x in 0..4:
        E[x, y] = B[x] ⊕ (¬B[x+1] ∧ B[x+2])          # bic t, B2, B1 ; eor e, t, B0
    if y = 0: E[0, 0] = E[0, 0] ⊕ RC[i]               # ι
```

#### 4.2 Measured Results
* **`KeccakF1600`:** **17,659 cycles** (−10.5% vs. C); **SHAKE256:** **273,294 cycles** (−10.2% vs. C).
* **Code size:** **3,536 bytes** (240 bytes less than Version 1); **stack:** 492 bytes for the permutation (1,100 bytes for SHAKE256).

### 5. Version 3: Lazy Rotation and Early Theta Parity

Version 2 still spends much of its time on two things that the literature shows how to remove: the explicit $\rho$ rotations (about 64 rotate or move instructions per round) and the $\theta$ parity pass that reloads all 25 lanes at the start of every round. Version 3 keeps **every technique of Version 2** and adds the three techniques below. Because the rotation bookkeeping of lazy rotation is done at build time and is error-prone by hand, the assembly of Version 3 is produced by a small generator script; Version 2 is kept unchanged.

#### 5.1 Lazy rotation [BK22, HAZ+24]
Becker and Kannwischer [BK22] remove the explicit rotations of Keccak on AArch64 by folding them into the barrel shifter of later instructions, and Huang, Adomnicăi et al. [HAZ+24] adapt this to ARMv7-M. In Version 3 every 32-bit word of the state carries a **pending rotation** $o$ known at assembly time: its real value is $\text{ROR}(W, o)$. The rotation is never executed; it is folded into the **shifted second operand** of the next instruction that reads the word:

```
# θ + ρ for one 32-bit half: B = ROR(V_real ⊕ D, rho), with V_real = ROR(V, oV)
option 1:  T = V ⊕ ROR(D, -oV)        # eor T, V, D, ror #(32-oV)   → o(T) = oV + rho
option 2:  T = D ⊕ ROR(V, oV)         # eor T, D, V, ror #oV        → o(T) = rho
                                      # rho itself is never executed

# χ: E = B0 ⊕ (¬B1 ∧ B2) with Bk = ROR(Tk, sk) (pending rotations s0, s1, s2)
u = T2 ∧ ¬ROR(T1, s1 - s2)            # bic u, T2, T1, ror #(s1-s2)  → o(u) = s2
variant A:  E = u ⊕ ROR(T0, s0 - s2)  # eor e, u, T0, ror #(s0-s2)   → o(E) = s2
variant B:  E = T0 ⊕ ROR(u, s2 - s0)  # eor e, T0, u, ror #(s2-s0)   → o(E) = s0

# ι: round constants pre-rotated at build time
E00 = E00 ⊕ ROL(RC[i], o(E00))

# the loop body covers 2 rounds, so rotations must be zero again at its end
in round 2: if o(E) ≠ 0: E = ROR(E, o(E))     # explicit ror
```

Odd rotations, which swap the even and odd words, become a renaming of registers (no `MOV`). The generator enumerates the free choices (option 1/2 for each word, variant A/B for each $\chi$ output) so that only **37 explicit `ROR` per 2 rounds** remain, instead of about 128 rotate/move instructions in Version 2.

#### 5.2 Early parity for $\theta$ [BDPVV12, Sec. 2.4.1]
The Keccak implementation overview describes how the column parities of round $i+1$ can be **accumulated while $\chi$ of round $i$ produces its outputs** (its Algorithm 2). The pending rotation of each output word is again applied for free (`eor C[x], C[x], e, ror #o`), and the 25-lane parity pass (25 `LDRD` per round) disappears:

```
C = column_parities(A)                       # only once, before round 0
for i in 0..23:
    D = THETA_D(C)
    C_next = 0
    for y in 0..4:
        for x in 0..4:
            E[x, y] = CHI_IOTA(...)          # as in Version 2
            C_next[x] = C_next[x] ⊕ E[x, y]  # next round's parity, E in a register
    C = C_next                               # no 25-lane reload in round i+1
```

#### 5.3 Half-wise processing and memory access pipelining [HAZ+24]
To keep the 5 parity words in registers, each round is done in two passes (even words, then odd words), which is possible because the two halves are independent in $\theta$, $\chi$ and $\iota$. One pass needs 5 parity registers, 5 $B$ registers and 4 temporaries, which fits in `r0`–`r12` + `lr`. Following the "memory access pipelining" of [HAZ+24], loads and stores are grouped: on the Cortex-M4 consecutive single `LDR`/`STR` pipeline at about 1 cycle each, while an `LDRD` costs 3 cycles [ARM-TRM].

```
for h in {even, odd}:                    # 2 passes: only 5 parity registers needed
    for y in 0..4:
        T[0..4]  = LDR ×5 (source words) # consecutive LDRs pipeline (~1 cycle each)
        Dw[0..3] = LDR ×4 (D words)
        θ/ρ and χ (5.1), parity (5.2)
        STR ×5 (E words)                 # followed directly by the next plane's LDRs
    if h = even: park C_even on the stack
D = THETA_D(C_even, C_odd)
```

Two small savings complete Version 3: plane 0 writes its $\chi$ outputs directly into the parity registers (no `MOV`), and the DSP pack instructions `PKHBT`/`PKHTB` replace 5 instructions of the (de)interleaving per lane and direction by 2.

#### 5.4 Results

| Metric | Version 2 | Version 3 (lazy rotation + early parity) |
| :--- | :---: | :---: |
| **Cycles `KeccakF1600` (STM32F407)** | 17,659 | **14,915** (−15.5%) |
| **Cycles `SHAKE256` (STM32F407)** | 273,294 | **232,167** (−15.0%) |
| Code size (incl. round constants) | 3,536 bytes | **3,368 bytes** (< 4,096) |
| Stack (`KeccakF1600` / `SHAKE256`) | 492 / 1,100 bytes | 508 / 1,116 bytes |
| Executed instructions per permutation | 11,075 | 11,487 |
| Explicit rotate/move instructions per permutation | 1,542 | 446 |
| `LDRD` / `STRD` per permutation | 1,874 / 770 | 75 / 175 (only in setup and $D$) |
| Single `LDR` / `STR` per permutation | 61 / – | 2,629 / 1,346 (grouped, pipelined) |

Version 3 executes slightly **more** instructions than Version 2, because each 64-bit `LDRD`/`STRD` becomes two single `LDR`/`STR`, and because the 50 parity `EOR` per round are still needed (they are only moved into $\chi$). The gain is in **cycles**: about 1,100 rotate/move instructions disappear, the 25-lane parity reload disappears, and most memory accesses now pipeline at about 1 cycle each instead of 3 cycles per `LDRD`. On the board this gives **14,915 cycles instead of 17,659** (−15.5%).

### 6. Summary and Comparison with the State of the Art (Part A)

#### 6.1 Performance Comparison on STM32F407VG

| Version | `KeccakF1600` (cycles) | `SHAKE256` (cycles) | Stack (`KeccakF1600`) | Code size | Speedup (`KeccakF1600`) |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **C reference** | 19,730 | 304,294 | 292 bytes | 5,316 bytes | Reference |
| Version 1 (C translation) | 18,466 | 285,399 | 492 bytes | 3,776 bytes | −6.4% |
| Version 2 (bit-interleaving) | 17,659 | 273,294 | 492 bytes | 3,536 bytes | −10.5% |
| **Version 3 (v2 + lazy rotation + early parity)** | **14,915** | **232,167** | 508 bytes | **3,368 bytes** | **−24.4%** |

#### 6.2 Comparison with the State of the Art
Highly optimized Cortex-M4 implementations reach 11,749 cycles (XKCP, as measured in [HAZ+24]) and 9,242 cycles ([HAZ+24], lazy rotation and memory access pipelining). Version 3 applies the same two ideas on top of Version 2, which reduces the cost of explicit rotations, the parity pass and non-pipelined `LDRD`. At 14,915 cycles it closes about 46% of the gap between Version 2 and XKCP, and about 33% of the gap to [HAZ+24]; it still takes 1.27× the cycles of XKCP and 1.61× those of [HAZ+24]. The remaining difference comes mainly from:

1. My permutation converts to and from the bit-interleaved representation on every call (roughly 1,900 executed instructions) to keep the standard 64-bit state interface used by the SHAKE256 code and the provided tests, whereas state-of-the-art libraries keep the state interleaved during the whole absorb and squeeze phases (as the pqm4 Keccak used in Part B does).
2. 37 explicit rotations per two rounds remain, because the loop body covers only two rounds to stay below 4,096 bytes; [HAZ+24] unroll more rounds to make the lazy rotations periodic, and tune the instruction scheduling further.

## Part B: Optimization of ML-KEM-768 on Arm Cortex-M4

### 7. Introduction and Choice of Topic

For Part B (Post-Quantum Cryptography), I chose **ML-KEM-768** (FIPS 203, formerly Kyber768), starting from the reference C implementation provided with the course. The course requirements for ML-KEM are:

* **NTT in assembly**, with a code size limit of **1,024 bytes** (twiddle factors excluded). The NTT is graded on **code size first**, then speed.
* **At least two other polynomial functions in assembly**, each **faster** than the C reference.
* Constant-time code, all tests passing on QEMU and on the STM32F407 board, and the provided tests left unmodified.
* A fast Keccak from the literature may be used (no code size constraint).

### 8. Profiling and Optimization Plan

An earlier profiling run of the reference implementation gave the following approximate breakdown of the run time:

| Component | Share of ML-KEM-768 run time (reference C) |
| :--- | :---: |
| Keccak (SHAKE128 / SHAKE256 / SHA3) | ~54% |
| NTT + inverse NTT | ~12% |
| Modular reductions (Barrett / Montgomery) | ~12% |
| Base multiplication in the NTT domain | ~7% |

The plan follows this profile:

1. **Keccak:** replace the C permutation by a state-of-the-art Cortex-M4 assembly implementation.
2. **NTT:** write the smallest possible looped NTT in assembly.
3. **Other polynomial functions:** inverse NTT, base multiplication, Barrett reduction, conversion to Montgomery form, addition and subtraction.
4. **Measure** every function against the C reference and the whole KEM against the course baseline.

In the C code, the replaced functions became thin wrappers that call the assembly, so the rest of the KEM is unchanged.

### 9. Keccak: State-of-the-Art Implementation from pqm4

* **Source:** the Keccak-f[1600] permutation of **pqm4** [KRSS19], the reference benchmarking framework for post-quantum cryptography on the Cortex-M4.
* **Authors:** the Keccak team (G. Bertoni, J. Daemen, M. Peeters, G. Van Assche, R. Van Keer) through the XKCP package, with further optimizations by A. Adomnicăi [HAZ+24]; released under CC0 (public domain).
* **Why:** Keccak takes more than half of the run time, the assignment allows a published implementation, and this one is among the fastest ARMv7-M Keccak implementations and the one used by all ML-KEM implementations in pqm4, so our results are directly comparable with the literature. It keeps the state bit-interleaved between calls, so the hash functions were adapted to read and write the state only through its byte conversion functions.

### 10. NTT in Assembly

The NTT is graded mainly on code size, so it is written to be as small as possible. The method follows the Cortex-M4 Kyber implementation of Botros, Kannwischer and Schwabe [BKS19] (packed halfwords and 2-instruction Montgomery multiplication with the DSP instructions) and the reduction analysis of Alkim et al. [ABCG20], without their layer merging, which would cost code size.

**Packed halfwords [BKS19].** One 32-bit register holds two 16-bit coefficients, so one `LDR` loads two coefficients and the DSP instructions process both:

```
w = (c1 << 16) | (c0 ∧ 0xFFFF)             # one LDR loads two coefficients
SADD16 r, a, b  → (a1+b1 | a0+b0)
SSUB16 r, a, b  → (a1-b1 | a0-b0)
```

**Montgomery multiplication in 2 instructions [Mon85, Sei18, BKS19].** With `qq` holding $q = 3329$ in its bottom half and $-q^{-1} \bmod 2^{16} = 3327$ in its top half:

```
function MONT(p):                          # p = a·b → p·2⁻¹⁶ mod q in the top half
    t = low16(p) · 3327                    # smulbt t, p, qq
    p = p + low16(t) · 3329                # smlabb p, qq, t, p
    return p >> 16                         # PKHTB packs two results into one word
```

**Cooley–Tukey NTT, two butterflies per iteration.** Since every layer has `len ≥ 2`, `r[j]` and `r[j+1]` share the same twiddle, so each iteration does two butterflies with one load and one store per operand. There is one loop nest (layer, group, butterfly) with nothing unrolled, the loop ends are pointer comparisons (no counter registers), and the existing twiddle table is reused. As in the C code and following [ABCG20], no reduction is done between layers:

```
k = 1
for len in 128, 64, ..., 2:                # 7 layers
    for start in 0, 2·len, ...:
        ζ = zetas[k++]
        for j in start .. start+len-1 step 2:
            A = (r[j+1] | r[j]);  B = (r[j+len+1] | r[j+len])  # 2 LDR
            T = (MONT(ζ·b1) | MONT(ζ·b0))               # smulbb/smulbt, 2×MONT, pkhtb
            (r[j+len+1] | r[j+len]) = A - T             # ssub16
            (r[j+1] | r[j])         = A + T             # sadd16
# |c| grows by < q per layer: after 7 layers |c| < 8q < 2¹⁵; one Barrett at the end
```

**Result:** the NTT is **108 bytes** (including a 4-byte literal pool), against 196 bytes for the C code at `-O3`, i.e. 10.5% of the 1,024-byte limit.

### 11. Other Polynomial Functions in Assembly

All functions use packed halfwords and the DSP instructions.

**Inverse NTT (196 bytes): Gentleman–Sande butterflies [BKS19].** Two butterflies per iteration. The sum is Barrett-reduced, the difference is multiplied by the twiddle with Montgomery. To save registers, the twiddle and the Barrett constant $v = 20159$ share one register (built with one `PKHBT` per group), so the rounding constant $2^{25}$ can stay in a register. A last loop multiplies by $f = 1441$ (mont²/128), as in the C code.

```
for each butterfly (a, b) with twiddle ζ:
    a' = BARRETT(a + b)
    b' = MONT(ζ · (b - a))
ZV = (ζ << 16) | v                         # ζ and Barrett constant share one register
finally: r[i] = MONT(r[i] · 1441)
```

**Base multiplication (152 bytes) with `SMUADX` and lazy reduction [BKS19, AHKS22].** For each pair $(a_0 + a_1X)(b_0 + b_1X) \bmod (X^2 - \zeta)$, the C code uses 5 Montgomery reductions; the assembly uses **3**. The cross term is one `SMUADX` (dual multiply with exchanged halves), and $a_0 b_0$ is added before reducing (lazy reduction):

```
x  = MONT(a1·b1)                           # smultt + MONT
r0 = MONT(x·ζ + a0·b0)                     # smultb; smlabb adds a0·b0 before reducing
r1 = MONT(a0·b1 + a1·b0)                   # one smuadx, then one MONT
# |x·ζ + a0·b0| < q²/2 + q² < 2¹⁵·q, inside the input range of MONT
```

**Barrett reduction (98 bytes) [Bar86].** Same constant and rounding as the C code, so the result is **bit-exact** (important because it is serialized afterwards); verified on all 65,536 possible `int16` inputs:

```
v = round(2²⁶ / q) = 20159
function BARRETT(a):
    t = (v·a + 2²⁵) >> 26                  # smlabb t, a, v, 2^25 ; asr t, t, #26
    return a - t·q                         # smulbb; pkhbt; ssub16 (two coefficients)
```

**To Montgomery form (58 bytes):** multiplication by $2^{32} \bmod q = 1353$ followed by `MONT`, two coefficients per word.

**Addition / subtraction (40 bytes each):** memory-bound, so `LDM`/`STM` move 4 words (8 coefficients) per instruction at $1 + n$ cycles [ARM-TRM], and `SADD16`/`SSUB16` process two coefficients per instruction (bit-exact, same 16-bit wrap-around as C):

```
repeat 32 times:                           # 256 coefficients
    LDM a!, {4 words}; LDM b!, {4 words}
    4 × SADD16 (or SSUB16)
    STM r!, {4 words}
```

**Constant time.** No assembly function has a data-dependent branch or memory address: loop bounds depend only on the fixed polynomial size, twiddles are read sequentially, and the DSP multiplies have a fixed latency on the Cortex-M4. Because the code reads two coefficients per word and `LDM`/`STM` need word-aligned addresses, the polynomial type was declared 4-byte aligned.

### 12. Per-Function Comparison and Code Size

#### 12.1 Per-function comparison (executed instructions)

| Function | C reference | Assembly | Speedup |
| :--- | :---: | :---: | :---: |
| `ntt` | 17,871 | **7,392** | **2.42×** |
| `invntt` | 26,221 | **12,524** | **2.09×** |
| `poly_basemul_montgomery` | 6,409 | **2,058** | **3.11×** |
| `poly_reduce` | 2,568 | **1,416** | **1.81×** |
| `poly_tomont` | 3,334 | **1,416** | **2.35×** |
| `poly_add` | 1,546 | **295** | **5.24×** |
| `poly_sub` | 1,546 | **295** | **5.24×** |
| `KeccakF1600` (C vs pqm4) | 15,628 | **9,164** | **1.71×** |

#### 12.2 Code size

| Function | Size |
| :--- | :---: |
| `ntt` | **108 bytes** |
| `invntt` | 196 bytes |
| `poly_basemul`, `poly_reduce`, `poly_tomont`, `poly_add`, `poly_sub` | 392 bytes in total |
| `KeccakF1600` (pqm4) | 8,096 bytes |

### 13. Board Results and Comparison with the State of the Art

#### 13.1 Whole KEM on the STM32F407 (cycles, provided tests)

| Operation | Baseline C | Version 1 (asm) | Speedup |
| :--- | :---: | :---: | :---: |
| `poly_ntt` (NTT + reduce) | 31,909 | **11,011** | **2.90×** (−65.5%) |
| Key generation | 1,312,021 | **656,485** | **2.00×** (−50.0%) |
| Encapsulation | 1,478,597 | **716,483** | **2.06×** (−51.5%) |
| Decapsulation | 1,723,701 | **799,822** | **2.16×** (−53.6%) |

| Stack usage | Baseline C | Version 1 |
| :--- | :---: | :---: |
| Key generation | 10,468 bytes | 10,256 bytes |
| Encapsulation | 13,604 bytes | 13,392 bytes |
| Decapsulation | 14,668 bytes | 14,456 bytes |

#### 13.2 Per-function comparison on the STM32F407 (cycles)
The measured `hal_get_time()` overhead (44 cycles, empty benchmark) is subtracted.

| Function | C reference | Assembly | Speedup |
| :--- | :---: | :---: | :---: |
| `ntt` | 21,508 | **9,335** | **2.30×** |
| `invntt` | 31,748 | **14,715** | **2.16×** |
| `poly_basemul_montgomery` | 7,768 | **2,592** | **3.00×** |
| `poly_reduce` | 3,089 | **1,623** | **1.90×** |
| `poly_tomont` | 4,360 | **1,683** | **2.59×** |
| `poly_add` | 2,089 | **763** | **2.74×** |
| `poly_sub` | 2,088 | **763** | **2.74×** |
| `KeccakF1600` (C vs pqm4) | 18,424 | **9,394** | **1.96×** |

Every assembly function is faster than the C reference on the real hardware. For most functions the cycle speedups are close to the instruction-count speedups of Section 12.1. The exception is `poly_add`/`poly_sub` (5.24× in instructions, 2.74× in cycles): one `LDM`/`STM` counts as a single instruction but costs $1 + n$ cycles, so instruction counts overestimate the gain of memory-bound code. The NTT also gains slightly less in cycles than in instructions (2.30× vs. 2.42×) because its loop is dominated by loads, stores and branches.

#### 13.3 Comparison with the State of the Art (pqm4)

pqm4 reports for ML-KEM-768 (Cortex-M4, Nucleo-L4R5ZI board, cycles):

| Implementation | Key generation | Encapsulation | Decapsulation |
| :--- | :---: | :---: | :---: |
| Course baseline (our board) | 1,312,021 | 1,478,597 | 1,723,701 |
| **Our version 1 (our board)** | **656,485** | **716,483** | **799,822** |
| pqm4 `m4fspeed` (hand-optimized) | 642,096 | 658,754 | 707,827 |
| Gap of v1 to `m4fspeed` | +2.2% | +8.8% | +13.0% |

The numbers come from two different Cortex-M4 boards, so they should be compared with care; both setups use a low benchmark clock to avoid flash wait states. Our first version is only 2 to 13% slower than `m4fspeed`, while our NTT is only 108 bytes.

**Memory.** Our version keeps the structure of the reference C code (the whole public matrix is generated and stored), so its stack usage (10,256 / 13,392 / 14,456 bytes) is about twice that of `m4fspeed` (5,396 / 6,468 / 6,452 bytes). Our version is therefore close to the state of the art in **speed**, but not in **memory**.

The remaining gap comes from techniques not used in this first version: merged NTT layers [ABCG20] (fewer loads and stores, at the cost of code size), lazy reductions across functions [AHKS22], the merged matrix-vector multiplication with on-the-fly generation of the matrix (as in pqm4), and assembly compression/decompression. Decapsulation has the largest gap because it re-encrypts, so it runs the most of these non-optimized parts.

## Part C: Research Papers Used

### 14. The Literature as Starting Point

Before writing any assembly, the C reference code of both parts was compared with the published Cortex-M4 work below. These papers showed *which* parts of the C code were worth replacing (Keccak, NTT, modular reductions) and *how* to map them onto the Cortex-M4 (barrel shifter, DSP halfword instructions, load/store pipelining). The pseudocode of each trick is given in the section where it is used. Every reference was checked against its official page (IACR ePrint, TCHES, keccak.team or the publisher).

#### 14.1 Tricks and their sources

| Trick | Used in | Source |
| :--- | :--- | :--- |
| Plane-per-plane processing, `BIC` instead of lane complementing | Part A, Versions 1–3 (Sections 3, 4) | [BDPVV12, Sec. 2.2, 2.4] |
| Bit-interleaving with delta swaps | Part A, Versions 2–3 (Section 4) | [BDPVV12, Sec. 2.1], [War12] |
| Rotations folded into the barrel shifter ($\theta$) | Part A, Versions 2–3 (Section 4) | Lecture slides, [BDPVV12] |
| Lazy rotation | Part A, Version 3 (Section 5.1) | [BK22], [HAZ+24] |
| Early parity for $\theta$ | Part A, Version 3 (Section 5.2) | [BDPVV12, Sec. 2.4.1, Alg. 2] |
| Memory access pipelining (grouped `LDR`/`STR`) | Part A, Version 3 (Section 5.3) | [HAZ+24], [ARM-TRM] |
| Keccak state kept bit-interleaved between calls | Part B, Keccak (Section 9) | [BDPVV12], [KRSS19], [HAZ+24] |
| Packed halfwords (SIMD within a register) | Part B (Sections 10, 11) | [BKS19] |
| Montgomery multiplication in 2 DSP instructions | Part B (Sections 10, 11) | [Mon85], [Sei18], [BKS19] |
| No reduction between NTT layers | Part B, NTT (Section 10) | [ABCG20] |
| Gentleman–Sande inverse NTT | Part B (Section 11) | [BKS19] |
| `SMUADX` base multiplication, lazy reduction | Part B (Section 11) | [BKS19], [AHKS22] |
| Barrett reduction, bit-exact with C | Part B (Section 11) | [Bar86] |
| `LDM`/`STM` bulk memory access | Part B (Section 11) | [ARM-TRM] |

#### 14.2 References

* **[BDPVV12]** G. Bertoni, J. Daemen, M. Peeters, G. Van Assche, R. Van Keer. *Keccak implementation overview*, version 3.2, May 2012. https://keccak.team/files/Keccak-implementation-3.2.pdf
* **[War12]** H. S. Warren. *Hacker's Delight*, 2nd edition. Addison-Wesley, 2012.
* **[BK22]** H. Becker, M. J. Kannwischer. *Hybrid scalar/vector implementations of Keccak and SPHINCS+ on AArch64*. INDOCRYPT 2022, pp. 272–293. https://eprint.iacr.org/2022/1243
* **[HAZ+24]** J. Huang, A. Adomnicăi, J. Zhang, W. Dai, Y. Liu, R. C. C. Cheung, Ç. K. Koç, D. Chen. *Revisiting Keccak and Dilithium Implementations on ARMv7-M*. IACR TCHES 2024(2), pp. 1–24, doi:10.46586/tches.v2024.i2.1-24. Earlier note: A. Adomnicăi, *An update on Keccak performance on ARMv7-M*, https://eprint.iacr.org/2023/773
* **[KRSS19]** M. J. Kannwischer, J. Rijneveld, P. Schwabe, K. Stoffelen. *pqm4: Testing and Benchmarking NIST PQC on ARM Cortex-M4*. 2nd NIST PQC Standardization Conference, 2019. https://eprint.iacr.org/2019/844, code: https://github.com/mupq/pqm4
* **[BKS19]** L. Botros, M. J. Kannwischer, P. Schwabe. *Memory-Efficient High-Speed Implementation of Kyber on Cortex-M4*. AFRICACRYPT 2019. https://eprint.iacr.org/2019/489
* **[ABCG20]** E. Alkim, Y. A. Bilgin, M. Cenk, F. Gérard. *Cortex-M4 Optimizations for {R,M}LWE Schemes*. IACR TCHES 2020(3). https://eprint.iacr.org/2020/012
* **[AHKS22]** A. Abdulrahman, V. Hwang, M. J. Kannwischer, A. Sprenkels. *Faster Kyber and Dilithium on the Cortex-M4*. ACNS 2022. https://eprint.iacr.org/2022/112
* **[Sei18]** G. Seiler. *Faster AVX2 optimized NTT multiplication for Ring-LWE lattice cryptography*. IACR ePrint 2018/039. https://eprint.iacr.org/2018/039
* **[Mon85]** P. L. Montgomery. *Modular multiplication without trial division*. Mathematics of Computation 44(170), 1985.
* **[Bar86]** P. Barrett. *Implementing the Rivest Shamir and Adleman public key encryption algorithm on a standard digital signal processor*. CRYPTO '86.
* **[ARM-TRM]** Arm. *Cortex-M4 Processor Technical Reference Manual* (instruction timings).
* **[FIPS202]**, **[FIPS203]** NIST. *SHA-3 Standard* (FIPS 202, 2015); *Module-Lattice-Based Key-Encapsulation Mechanism Standard* (FIPS 203, 2024).
