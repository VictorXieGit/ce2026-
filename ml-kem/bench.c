/* bench.c - our own benchmark/test program (ce2026 Part B).
 * test.c is NOT modified; this is a separate firmware image:
 *     make bench PLATFORM=qemu   /   make bench PLATFORM=stm32
 *
 * 1. Checks every assembly function against the original C reference
 *    (bench_ref.c) on random inputs (equal mod q, or bit-exact where the
 *    output must be canonical).
 * 2. Times C reference vs assembly for each function.
 *    On the STM32F407 the numbers printed are SysTick cycles (hal_get_time).
 *    In QEMU cycle counts are meaningless, so run tools/bench-qemu.sh, which
 *    counts executed instructions between the hal_get_time() calls. */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include "hal.h"
#include "randombytes.h"
#include "params.h"
#include "poly_asm.h"
#include "bench_ref.h"
#include "fips202.h"
#include "keccakf1600.h"

void baseline_fips202_sha3_512(uint8_t h[64], const uint8_t *in, size_t inlen);
void baseline_fips202_shake128(uint8_t *out, size_t outlen, const uint8_t *in, size_t inlen);

#define N 256
#define Q KYBER_Q

static int16_t a[N] __attribute__((aligned(4)));
static int16_t b[N] __attribute__((aligned(4)));
static int16_t r1[N] __attribute__((aligned(4)));
static int16_t r2[N] __attribute__((aligned(4)));
static int errors = 0;

static int modq(int x) { x %= Q; return x < 0 ? x + Q : x; }

static void rand_poly(int16_t *p, int bound) /* |p[i]| < bound */
{
  uint16_t buf[N];
  int i;
  randombytes((uint8_t *)buf, sizeof buf);
  for (i = 0; i < N; i++)
    p[i] = (int16_t)((int)(buf[i] % (2 * bound - 1)) - (bound - 1));
}

static void check(const char *name, int ok)
{
  char s[96];
  sprintf(s, "%s %s", ok ? "[OK]  " : "[FAIL]", name);
  hal_send_str(s);
  if (!ok) errors++;
}

static int same_modq(void)
{
  int i;
  for (i = 0; i < N; i++)
    if (modq(r1[i]) != modq(r2[i])) return 0;
  return 1;
}

static int same_exact(void)
{
  return memcmp(r1, r2, sizeof r1) == 0;
}

static int in_range(const int16_t *p, int bound) /* all |p[i]| < bound */
{
  int i;
  for (i = 0; i < N; i++)
    if (p[i] >= bound || p[i] <= -bound) return 0;
  return 1;
}

static void run_checks(void)
{
  int it;
  uint8_t in[200], h1[200], h2[200];
  hal_send_str("\n=== Correctness: assembly vs C reference ===\n");
  for (it = 0; it < 10; it++) {
    int ok = 1;
    /* NTT */
    rand_poly(a, Q); memcpy(r1, a, sizeof a); memcpy(r2, a, sizeof a);
    baseline_ntt_ref(r1); ntt_asm(r2);
    ok &= same_modq() && in_range(r2, 8 * Q);
    if (it == 9) check("ntt_asm", ok);
  }
  {
    int ok = 1;
    for (it = 0; it < 10; it++) {
      rand_poly(a, Q); memcpy(r1, a, sizeof a); memcpy(r2, a, sizeof a);
      baseline_invntt_ref(r1); invntt_asm(r2);
      ok &= same_modq() && in_range(r2, Q);
    }
    check("invntt_asm", ok);
  }
  {
    int ok = 1;
    for (it = 0; it < 10; it++) {
      rand_poly(a, Q / 2 + 1); rand_poly(b, Q);  /* a reduced, b in (-q,q) */
      baseline_poly_basemul_ref(r1, a, b); poly_basemul_asm(r2, a, b);
      ok &= same_modq() && in_range(r2, Q);
    }
    check("poly_basemul_asm", ok);
  }
  {
    int ok = 1;
    for (it = 0; it < 10; it++) {
      rand_poly(a, 32768); memcpy(r1, a, sizeof a); memcpy(r2, a, sizeof a);
      baseline_poly_reduce_ref(r1); poly_reduce_asm(r2);
      ok &= same_exact();
    }
    /* all 65536 int16 values */
    for (it = 0; it < 65536 / N; it++) {
      int i;
      for (i = 0; i < N; i++) a[i] = (int16_t)(it * N + i);
      memcpy(r1, a, sizeof a); memcpy(r2, a, sizeof a);
      baseline_poly_reduce_ref(r1); poly_reduce_asm(r2);
      ok &= same_exact();
    }
    check("poly_reduce_asm (bit-exact, all int16 inputs)", ok);
  }
  {
    int ok = 1;
    for (it = 0; it < 10; it++) {
      rand_poly(a, 32768); memcpy(r1, a, sizeof a); memcpy(r2, a, sizeof a);
      baseline_poly_tomont_ref(r1); poly_tomont_asm(r2);
      ok &= same_modq() && in_range(r2, Q);
    }
    check("poly_tomont_asm", ok);
  }
  {
    int ok = 1;
    for (it = 0; it < 10; it++) {
      rand_poly(a, 32768); rand_poly(b, 32768);
      baseline_poly_add_ref(r1, a, b); poly_add_asm(r2, a, b); ok &= same_exact();
      baseline_poly_sub_ref(r1, a, b); poly_sub_asm(r2, a, b); ok &= same_exact();
    }
    check("poly_add_asm / poly_sub_asm (bit-exact)", ok);
  }
  {
    int ok = 1, len;
    for (len = 0; len < 200; len += 13) {
      randombytes(in, len);
      sha3_512(h1, in, len); baseline_fips202_sha3_512(h2, in, len);
      ok &= memcmp(h1, h2, 64) == 0;
      shake128(h1, 200, in, len); baseline_fips202_shake128(h2, 200, in, len);
      ok &= memcmp(h1, h2, 200) == 0;
    }
    check("pqm4 Keccak (SHA3-512 / SHAKE128 vs C fips202)", ok);
  }
}

static void report(const char *name, uint64_t t)
{
  char s[96];
#ifdef MPS2_AN386
  (void)t;
  sprintf(s, "BENCH %s", name);
#else
  sprintf(s, "BENCH %s: %llu", name, (unsigned long long)t);
#endif
  hal_send_str(s);
}

#define BENCH(name, call) do {          \
    uint64_t t0_ = hal_get_time();      \
    call;                               \
    uint64_t t1_ = hal_get_time();      \
    report(name, t1_ - t0_);            \
  } while (0)

static void run_bench(void)
{
  static uint64_t st[25];
  hal_send_str("\n=== Benchmarks (C reference vs assembly) ===\n");
  BENCH("overhead", (void)0);
  rand_poly(a, Q); rand_poly(b, Q);
  BENCH("ntt C", baseline_ntt_ref(a));
  rand_poly(a, Q);
  BENCH("ntt asm", ntt_asm(a));
  rand_poly(a, Q);
  BENCH("invntt C", baseline_invntt_ref(a));
  rand_poly(a, Q);
  BENCH("invntt asm", invntt_asm(a));
  rand_poly(a, Q / 2 + 1);
  BENCH("basemul C", baseline_poly_basemul_ref(r1, a, b));
  BENCH("basemul asm", poly_basemul_asm(r1, a, b));
  rand_poly(a, 32768);
  BENCH("reduce C", baseline_poly_reduce_ref(a));
  rand_poly(a, 32768);
  BENCH("reduce asm", poly_reduce_asm(a));
  BENCH("tomont C", baseline_poly_tomont_ref(a));
  BENCH("tomont asm", poly_tomont_asm(a));
  BENCH("add C", baseline_poly_add_ref(r1, a, b));
  BENCH("add asm", poly_add_asm(r1, a, b));
  BENCH("sub C", baseline_poly_sub_ref(r1, a, b));
  BENCH("sub asm", poly_sub_asm(r1, a, b));
  BENCH("keccakf1600 C", baseline_keccakf1600_ref(st));
  BENCH("keccakf1600 pqm4 asm", KeccakF1600_StatePermute(st));
  hal_send_str("Benchmarks completed!\n");
}

int main(void)
{
  hal_setup(CLOCK_BENCHMARK);
  run_checks();
  run_bench();
  hal_send_str(errors ? "\n*** BENCH CHECKS FAILED ***\n" : "\n*** BENCH ALL GOOD ***\n");
  return 0;
}
