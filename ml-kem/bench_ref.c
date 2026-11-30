/* bench_ref.c - the professor's C reference code, compiled into the
 * benchmark binary under different symbol names ("baseline_" prefix) so it
 * can be timed next to our assembly. Only used by bench.c, NOT by the KEM.
 *
 * The ref/ files are verbatim copies of the original ml-kem sources; the
 * renaming works because every public symbol goes through KYBER_NAMESPACE /
 * FIPS202_NAMESPACE, which we redefine before including them. */
#include <stdint.h>
#include "params.h"
#undef  KYBER_NAMESPACE
#define KYBER_NAMESPACE(s) baseline_##s
#include "fips202.h"
#undef  FIPS202_NAMESPACE
#define FIPS202_NAMESPACE(s) baseline_fips202_##s

#include "bench_ref.h"
/* The prototypes in fips202.h were expanded with the original namespace,
 * so the renamed fips202 functions have no previous prototype: silence
 * that warning for the verbatim reference code only. */
#pragma GCC diagnostic ignored "-Wmissing-prototypes"
#include "ref/reduce.c"
#include "ref/ntt.c"
#include "ref/fips202.c"

void baseline_ntt_ref(int16_t r[256]) { ntt(r); }
void baseline_invntt_ref(int16_t r[256]) { invntt(r); }
void baseline_keccakf1600_ref(uint64_t s[25]) { KeccakF1600_StatePermute(s); }

/* The poly-level loops below are copied verbatim from ref/poly.c (that file
 * cannot be included whole because it pulls in sampling/hash functions). */
void baseline_poly_basemul_ref(int16_t r[256], const int16_t a[256], const int16_t b[256])
{
  unsigned int i;
  for(i=0;i<KYBER_N/4;i++) {
    basemul(&r[4*i], &a[4*i], &b[4*i], zetas[64+i]);
    basemul(&r[4*i+2], &a[4*i+2], &b[4*i+2], -zetas[64+i]);
  }
}

void baseline_poly_tomont_ref(int16_t r[256])
{
  unsigned int i;
  const int16_t f = (1ULL << 32) % KYBER_Q;
  for(i=0;i<KYBER_N;i++)
    r[i] = montgomery_reduce((int32_t)r[i]*f);
}

void baseline_poly_reduce_ref(int16_t r[256])
{
  unsigned int i;
  for(i=0;i<KYBER_N;i++)
    r[i] = barrett_reduce(r[i]);
}

void baseline_poly_add_ref(int16_t r[256], const int16_t a[256], const int16_t b[256])
{
  unsigned int i;
  for(i=0;i<KYBER_N;i++)
    r[i] = a[i] + b[i];
}

void baseline_poly_sub_ref(int16_t r[256], const int16_t a[256], const int16_t b[256])
{
  unsigned int i;
  for(i=0;i<KYBER_N;i++)
    r[i] = a[i] - b[i];
}
