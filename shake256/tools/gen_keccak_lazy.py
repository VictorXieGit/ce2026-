#!/usr/bin/env python3
"""
Generator for KeccakF1600_StatePermute_LazyRot.S (Part A, version 3).

Builds on top of the bit-interleaved version (KeccakF1600_StatePermute.S):
  * bit-interleaving (even/odd 32-bit words per 64-bit lane),
  * Arm barrel shifter folded into EOR/BIC,
  * plane-per-plane processing with BIC for chi,
  * ping-pong buffers A <-> E, 2 rounds per loop iteration,
and adds:
  * LAZY ROTATION: rho is never executed as a separate ROR. Every stored
    32-bit word W carries a compile-time "pending rotation" o such that the
    real value is ROR(W, o). The rotation is folded into the shifted second
    operand of the next EOR/BIC that consumes the word. Only at the end of
    every second round are the remaining non-zero offsets normalised so the
    2-round loop body is periodic.
  * EARLY THETA PARITY: the column parities C[x] of round i+1 are
    accumulated in registers while chi of round i produces its outputs, so
    the separate "load 25 lanes and XOR" pass of theta disappears.

The offsets of the first round of the loop body are chosen by a small local
search so that the second round needs as few normalisation RORs as possible.

Usage: python3 gen_keccak_lazy.py > ../KeccakF1600_StatePermute_LazyRot.S
"""
import random
import sys

FUNC = "KeccakF1600_StatePermute_LazyRot"

# (source lane index, D column, rho rotation) for every output (x) of every
# plane y.  Identical to the PHASE3_PLANE invocations of the v2 code.
PLANES = [
    [(0, 0, 0), (6, 1, 44), (12, 2, 43), (18, 3, 21), (24, 4, 14)],
    [(3, 3, 28), (9, 4, 20), (10, 0, 3), (16, 1, 45), (22, 2, 61)],
    [(1, 1, 1), (7, 2, 6), (13, 3, 25), (19, 4, 8), (20, 0, 18)],
    [(4, 4, 27), (5, 0, 36), (11, 1, 10), (17, 2, 15), (23, 3, 56)],
    [(2, 2, 62), (8, 3, 55), (14, 4, 39), (15, 0, 41), (21, 1, 2)],
]

RC64 = [
    0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000,
    0x000000000000808B, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
    0x000000000000008A, 0x0000000000000088, 0x0000000080008009, 0x000000008000000A,
    0x000000008000808B, 0x800000000000008B, 0x8000000000008089, 0x8000000000008003,
    0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
    0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
]

# Stack layout (bytes from sp)
BUF = [0, 200]           # ping-pong state buffers (bit-interleaved)
D_OFF = 400              # D[0..4], 8 bytes each (even word, odd word)
CE_OFF = 440             # C_even[0..4] of the next round (4 bytes each)
STATE_PTR = 460          # saved r0
RC_PTR = 464             # pointer into the round-constant table
FRAME = 472              # multiple of 8

# Registers used inside the rounds
T = ["r0", "r1", "r2", "r3", "r4"]      # B lanes (one half) of the plane
OUTR = ["r5", "r6", "r7", "lr"]         # D words, then chi outputs
DT = ["r5", "r6"]                       # scratch for the D computation
C = ["r8", "r9", "r10", "r11", "r12"]   # parity accumulators of next round
RCP = "lr"                              # round-constant pointer (scratch)


def ror(x, n):
    n %= 32
    return ((x >> n) | (x << (32 - n))) & 0xFFFFFFFF if n else x


def interleave(v):
    e = o = 0
    for i in range(32):
        e |= ((v >> (2 * i)) & 1) << i
        o |= ((v >> (2 * i + 1)) & 1) << i
    return e, o


def rho_src(h, r):
    """For output half h and 64-bit rotation r, return (source half, ROR amount)."""
    if r % 2 == 0:
        return h, (32 - r // 2) % 32
    k = r // 2
    if h == 0:
        return 1, (32 - (k + 1)) % 32
    return 0, (32 - k) % 32


def shifted(reg, n):
    n %= 32
    return f"{reg}, ror #{n}" if n else reg


# --------------------------------------------------------------------------
# Offset bookkeeping / choice search
# --------------------------------------------------------------------------
def plane_half_offsets(offs_in, y, h, topt):
    """Offsets s[x] of the five B words given T options (bit=1: option 2)."""
    s = []
    for x in range(5):
        lane, _, r = PLANES[y][x]
        src, rr = rho_src(h, r)
        o_v = offs_in[lane][src]
        s.append(rr if (topt >> x) & 1 else (o_v + rr) % 32)
    return s


def chi_out(s, x, var):
    """var 0: output offset s[x+2]; var 1: output offset s[x]."""
    return s[(x + 2) % 5] if var == 0 else s[x]


def best_round2(offs_in):
    """For the normalising round: choose T options/chi variants minimising RORs."""
    choice, total = {}, 0
    for y in range(5):
        for h in range(2):
            best = None
            for topt in range(32):
                s = plane_half_offsets(offs_in, y, h, topt)
                cost, vars_ = 0, []
                for x in range(5):
                    if chi_out(s, x, 0) == 0:
                        vars_.append(0)
                    elif chi_out(s, x, 1) == 0:
                        vars_.append(1)
                    else:
                        vars_.append(0)
                        cost += 1
                if best is None or cost < best[0]:
                    best = (cost, topt, vars_)
            choice[(y, h)] = (best[1], best[2])
            total += best[0]
    return total, choice


def round1_outputs(choice1):
    zero = [[0, 0] for _ in range(25)]
    out = [[0, 0] for _ in range(25)]
    for y in range(5):
        for h in range(2):
            topt, vars_ = choice1[(y, h)]
            s = plane_half_offsets(zero, y, h, topt)
            for x in range(5):
                o = chi_out(s, x, vars_[x])
                out[5 * y + x][h] = 0 if y == 0 else o
    return out


def round1_cost(choice1):
    zero = [[0, 0] for _ in range(25)]
    c = 0
    for h in range(2):
        topt, vars_ = choice1[(0, h)]
        s = plane_half_offsets(zero, 0, h, topt)
        c += sum(1 for x in range(5) if chi_out(s, x, vars_[x]) != 0)
    return c


def total_cost(choice1):
    return round1_cost(choice1) + best_round2(round1_outputs(choice1))[0]


def search(seed=1, iters=4000):
    rnd = random.Random(seed)
    keys = [(y, h) for y in range(5) for h in range(2)]
    best_c = {k: (0, [0] * 5) for k in keys}
    best_cost = total_cost(best_c)
    for restart in range(30):
        cur = {k: (rnd.randrange(32), [rnd.randrange(2) for _ in range(5)]) for k in keys}
        cur_cost = total_cost(cur)
        for _ in range(iters // 10):
            k = rnd.choice(keys)
            topt, vars_ = cur[k]
            if rnd.random() < 0.5:
                topt ^= 1 << rnd.randrange(5)
            else:
                vars_ = list(vars_)
                vars_[rnd.randrange(5)] ^= 1
            cand = dict(cur)
            cand[k] = (topt, vars_)
            c = total_cost(cand)
            if c <= cur_cost:
                cur, cur_cost = cand, c
        if cur_cost < best_cost:
            best_c, best_cost = cur, cur_cost
    return best_c, best_cost


# --------------------------------------------------------------------------
# Code emission
# --------------------------------------------------------------------------
out = []


def emit(s=""):
    out.append(s)


def emit_d_calc(ce, co):
    """D[x].e = Ce[x-1] ^ ROL(Co[x+1],1);  D[x].o = Co[x-1] ^ Ce[x+1]."""
    emit("    /* theta: D[x] = C[x-1] ^ ROL64(C[x+1], 1) (bit-interleaved) */")
    for x in range(5):
        emit(f"    eor  {DT[0]}, {ce[(x - 1) % 5]}, {co[(x + 1) % 5]}, ror #31")
        emit(f"    eor  {DT[1]}, {co[(x - 1) % 5]}, {ce[(x + 1) % 5]}")
        emit(f"    strd {DT[0]}, {DT[1]}, [sp, #{D_OFF + 8 * x}]")


def emit_round(rnd_idx, src, dst, offs_in, choice, normalise):
    """Emit one full round. Returns output offsets and iota offsets."""
    offs_out = [[0, 0] for _ in range(25)]
    rc_offsets = [0, 0]
    emit(f"    /* ===== round {rnd_idx} of loop body: buffer {src} -> {dst} "
         f"({'normalising' if normalise else 'lazy'}) ===== */")
    for h in range(2):
        emit(f"    /* ---- {'even' if h == 0 else 'odd'} words ---- */")
        for y in range(5):
            topt, vars_ = choice[(y, h)]
            s = plane_half_offsets(offs_in, y, h, topt)
            emit(f"    /* plane y={y}, half={h}: pending B rotations {s} */")
            # Grouped loads: five source words, then D words (pipelined LDRs)
            srcs = []
            for x in range(5):
                lane, dcol, r = PLANES[y][x]
                sh, _ = rho_src(h, r)
                srcs.append((lane, dcol, sh))
                emit(f"    ldr  {T[x]}, [sp, #{BUF[src] + 8 * lane + 4 * sh}]")
            dregs = OUTR[:4] + [OUTR[0]]
            for x in range(4):
                lane, dcol, sh = srcs[x]
                emit(f"    ldr  {dregs[x]}, [sp, #{D_OFF + 8 * dcol + 4 * sh}]")
            for x in range(5):
                lane, dcol, sh = srcs[x]
                if x == 4:
                    emit(f"    ldr  {dregs[x]}, [sp, #{D_OFF + 8 * dcol + 4 * sh}]")
                o_v = offs_in[lane][sh]
                d = dregs[x]
                # theta + lazy rho: no ROR instruction, rotation stays pending
                if (topt >> x) & 1:   # option 2: T = D ^ ROR(V, oV)
                    emit(f"    eor  {T[x]}, {d}, {shifted(T[x], o_v)}")
                else:                 # option 1: T = V ^ ROR(D, -oV)
                    emit(f"    eor  {T[x]}, {T[x]}, {shifted(d, -o_v)}")
            # chi (+ iota) + early parity of the next round
            ereg = [C[x] for x in range(5)] if y == 0 else OUTR[:4] + [T[2]]
            for x in range(5):
                x1, x2 = (x + 1) % 5, (x + 2) % 5
                e = ereg[x]
                emit(f"    bic  {e}, {T[x2]}, {shifted(T[x1], s[x1] - s[x2])}")
                if vars_[x] == 0:
                    emit(f"    eor  {e}, {e}, {shifted(T[x], s[x] - s[x2])}")
                    o = s[x2]
                else:
                    emit(f"    eor  {e}, {T[x]}, {shifted(e, s[x2] - s[x])}")
                    o = s[x]
                if (normalise or y == 0) and o != 0:
                    # plane 0 doubles as parity init: parity needs offset 0
                    emit(f"    ror  {e}, {e}, #{o}")
                    o = 0
                if y == 0 and x == 0:
                    rc_offsets[h] = o
                    emit(f"    ldr  {RCP}, [sp, #{RC_PTR}]")
                    emit(f"    ldr  {OUTR[0]}, [{RCP}, #{4 * h}]")
                    emit(f"    eor  {e}, {e}, {OUTR[0]}")
                    if h == 1:
                        emit(f"    add  {RCP}, {RCP}, #8")
                        emit(f"    str  {RCP}, [sp, #{RC_PTR}]")
                offs_out[5 * y + x][h] = o
                if y != 0:
                    emit(f"    eor  {C[x]}, {C[x]}, {shifted(e, o)}")
            for x in range(5):
                emit(f"    str  {ereg[x]}, [sp, #{BUF[dst] + 8 * (5 * y + x) + 4 * h}]")
        if h == 0:
            emit("    /* park C_even of the next round */")
            for x in range(5):
                emit(f"    str  {C[x]}, [sp, #{CE_OFF + 4 * x}]")
    # D for the next round: C_odd in C regs, C_even reloaded into T regs
    for x in range(5):
        emit(f"    ldr  {T[x]}, [sp, #{CE_OFF + 4 * x}]")
    emit_d_calc(T, C)
    return offs_out, rc_offsets


def main():
    choice1, cost = search()
    zero = [[0, 0] for _ in range(25)]
    offs1 = round1_outputs(choice1)
    _, choice2 = best_round2(offs1)

    with open(__file__.replace("gen_keccak_lazy.py", "../KeccakF1600_StatePermute.S")) as f:
        v2 = f.read()
    # Re-use the interleaving macros of the v2 code verbatim
    start = v2.index(".macro SPLIT_BITS32")
    end = v2.index("/*\n * 64-bit left rotation")
    macros = v2[start:end]
    # v3: final half-word packing with the DSP PKHBT/PKHTB instructions
    # (2 instructions instead of 5 per lane and direction)
    macros = macros.replace(
        "    uxth \\even, \\lo\n    orr  \\even, \\even, \\hi, lsl #16\n\n"
        "    lsr  \\odd, \\lo, #16\n    lsr  \\hi,  \\hi, #16\n"
        "    orr  \\odd, \\odd, \\hi, lsl #16\n",
        "    pkhbt \\even, \\lo, \\hi, lsl #16\n    pkhtb \\odd, \\hi, \\lo, asr #16\n")
    macros = macros.replace(
        "    uxth \\lo, \\even\n    orr  \\lo, \\lo, \\odd, lsl #16\n\n"
        "    lsr  \\hi,  \\even, #16\n    lsr  \\odd, \\odd,  #16\n"
        "    orr  \\hi,  \\hi, \\odd, lsl #16\n",
        "    pkhbt \\lo, \\even, \\odd, lsl #16\n    pkhtb \\hi, \\odd, \\even, asr #16\n")
    assert macros.count("pkh") == 4, "PKH substitution failed"

    emit(".syntax unified")
    emit(".cpu cortex-m4")
    emit(".thumb")
    emit("")
    emit("/*")
    emit(f" * {FUNC}  (Part A, version 3: lazy rotation + early theta parity)")
    emit(" *")
    emit(" * GENERATED by tools/gen_keccak_lazy.py -- do not edit by hand.")
    emit(" *")
    emit(" * Built on top of the bit-interleaved v2 (KeccakF1600_StatePermute.S):")
    emit(" * bit-interleaving, barrel-shifter EOR/BIC, plane-per-plane chi with BIC,")
    emit(" * ping-pong buffers, 2 rounds per loop iteration. New in v3:")
    emit(" *  - lazy rotation: rho is folded into the shifted operand of the next")
    emit(" *    EOR/BIC; stored words carry a compile-time pending rotation.")
    emit(f" *    Only {cost} explicit RORs remain per 2 rounds.")
    emit(" *  - early theta parity: C[x] of round i+1 accumulated during chi of")
    emit(" *    round i; no separate 25-lane parity pass.")
    emit(" *  - each plane is processed as two independent 32-bit halves so the")
    emit(" *    10 parity words fit in registers (5 per half).")
    emit(" */")
    emit("")
    emit(macros.rstrip())
    emit("")
    emit(f".global {FUNC}")
    emit(f".type {FUNC}, %function")
    emit(".align 2")
    emit(f"{FUNC}:")
    emit("    push {r4-r11, lr}")
    emit(f"    sub  sp, sp, #{FRAME}")
    emit(f"    str  r0, [sp, #{STATE_PTR}]")
    emit(f"    adr  r1, {FUNC}_RC")
    emit(f"    str  r1, [sp, #{RC_PTR}]")
    emit("    movw r8,  #0x2222")
    emit("    movt r8,  #0x2222")
    emit("    movw r9,  #0x0c0c")
    emit("    movt r9,  #0x0c0c")
    emit("    movw r10, #0x00f0")
    emit("    movt r10, #0x00f0")
    emit("    movw r11, #0xff00")
    emit("    mov  r1, sp")
    emit("    movs r12, #25")
    emit("1:")
    emit("    ldrd r2, r3, [r0], #8")
    emit("    INTERLEAVE64 r2, r3, r4, r5, r6, r8, r9, r10, r11")
    emit("    strd r4, r5, [r1], #8")
    emit("    subs r12, r12, #1")
    emit("    bne  1b")
    emit("")
    emit("    /* Initial theta parity (only once per call): Ce in r3-r7, Co in r8-r12 */")
    ce0 = ["r3", "r4", "r5", "r6", "r7"]
    co0 = ["r8", "r9", "r10", "r11", "r12"]
    for x in range(5):
        emit(f"    ldrd {ce0[x]}, {co0[x]}, [sp, #{8 * x}]")
    emit("    add  r2, sp, #40")
    emit("    add  lr, sp, #200")
    emit("2:")
    for x in range(5):
        emit(f"    ldrd r0, r1, [r2, #{8 * x}]")
        emit(f"    eor  {ce0[x]}, {ce0[x]}, r0")
        emit(f"    eor  {co0[x]}, {co0[x]}, r1")
    emit("    adds r2, r2, #40")
    emit("    cmp  r2, lr")
    emit("    bne  2b")
    # D calc uses DT = r5, r6 as temps, which collide with ce0; use r0, r1
    emit("    /* theta: D[x] = C[x-1] ^ ROL64(C[x+1], 1) (bit-interleaved) */")
    for x in range(5):
        emit(f"    eor  r0, {ce0[(x - 1) % 5]}, {co0[(x + 1) % 5]}, ror #31")
        emit(f"    eor  r1, {co0[(x - 1) % 5]}, {ce0[(x + 1) % 5]}")
        emit(f"    strd r0, r1, [sp, #{D_OFF + 8 * x}]")
    emit("")
    emit(f"{FUNC}_loop:")
    _, rc_off1 = emit_round(0, 0, 1, zero, choice1, normalise=False)
    offs_end, rc_off2 = emit_round(1, 1, 0, offs1, choice2, normalise=True)
    assert all(o == [0, 0] for o in offs_end)
    emit(f"    ldr  r0, [sp, #{RC_PTR}]")
    emit(f"    adr  r1, {FUNC}_RC_end")
    emit("    cmp  r0, r1")
    emit(f"    bne.w {FUNC}_loop")
    emit("")
    emit("    /* De-interleave buffer A back into the caller's state */")
    emit("    movw r8,  #0x2222")
    emit("    movt r8,  #0x2222")
    emit("    movw r9,  #0x0c0c")
    emit("    movt r9,  #0x0c0c")
    emit("    movw r10, #0x00f0")
    emit("    movt r10, #0x00f0")
    emit("    movw r11, #0xff00")
    emit(f"    ldr  r0, [sp, #{STATE_PTR}]")
    emit("    mov  r1, sp")
    emit("    movs r12, #25")
    emit("3:")
    emit("    ldrd r2, r3, [r1], #8")
    emit("    DEINTERLEAVE64 r2, r3, r4, r5, r6, r8, r9, r10, r11")
    emit("    strd r4, r5, [r0], #8")
    emit("    subs r12, r12, #1")
    emit("    bne  3b")
    emit(f"    add  sp, sp, #{FRAME}")
    emit("    pop  {r4-r11, pc}")
    emit("")
    emit("/* Bit-interleaved round constants (even, odd), pre-rotated by the")
    emit(" * pending lazy-rotation offset of lane (0,0) in that round. */")
    emit(".align 3")
    emit(f"{FUNC}_RC:")
    for i, rc in enumerate(RC64):
        e, o = interleave(rc)
        offs = rc_off1 if i % 2 == 0 else rc_off2
        emit(f"    .word 0x{ror(e, -offs[0]):08x}, 0x{ror(o, -offs[1]):08x}"
             f"    /* round {i:2d} */")
    emit(f"{FUNC}_RC_end:")
    emit("")
    emit(f".size {FUNC}, .-{FUNC}")
    sys.stdout.write("\n".join(out) + "\n")
    sys.stderr.write(f"explicit RORs per 2 rounds: {cost}\n")


if __name__ == "__main__":
    main()
