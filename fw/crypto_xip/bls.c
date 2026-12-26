// SPDX-License-Identifier: Apache-2.0
// Portable, verification-only subset of blst 0.3.16. Build with prepare_blst.py.
#include "xip.h"
#define __BLST_NO_ASM__
#define __BLST_NO_CPUID__
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wgnu-statement-expression-from-macro-expansion"
#pragma clang diagnostic ignored "-Wunused-function"
#include "build/blst/vect.h"
#include "build/blst/bytes.h"
#define expand_message_xmd xip_xmd
#include "build/blst/hash_to_field.c"
#include "build/blst/e1.c"
#include "build/blst/map_to_g1.c"
#include "build/blst/e2.c"
#include "build/blst/map_to_g2.c"
#include "build/blst/fp12_tower.c"
#include "build/blst/pairing.c"
#include "build/blst/exp.c"
#include "build/blst/sqrt.c"
#include "build/blst/recip.c"
#include "build/blst/consts.c"
#include "build/blst/vect.c"
#pragma clang diagnostic pop

static void put_bytes(const byte *p, size_t n)
{
    for (size_t i = 0; i < n; ++i) sha_put(p[i]);
}

// RFC 9380 expand_message_xmd. The caller rejects DSTs over 255 bytes.
// blst only requests full digest blocks (128 bytes for G1, 256 for G2).
void xip_xmd(byte *out, size_t n, const byte *aug, size_t alen,
             const byte *msg, size_t mlen, const byte *dst, size_t dlen)
{
    byte b0[32], prev[32] = {0};
    sha_init(64 + alen + mlen + 3 + dlen + 1);
    for (unsigned i = 0; i < 64; ++i) sha_put(0);
    put_bytes(aug, alen);
    put_bytes(msg, mlen);
    sha_put(n >> 8);
    sha_put((byte)n);
    sha_put(0);
    put_bytes(dst, dlen);
    sha_put(dlen);
    for (unsigned i = 0; i < 32; ++i) b0[i] = sha_get();
    for (unsigned j = 1; j <= n / 32; ++j) {
        sha_init(32 + 1 + dlen + 1);
        for (unsigned i = 0; i < 32; ++i) sha_put(b0[i] ^ prev[i]);
        sha_put(j);
        put_bytes(dst, dlen);
        sha_put(dlen);
        for (unsigned i = 0; i < 32; ++i) *out++ = prev[i] = sha_get();
    }
}

typedef struct {
    const byte *a, *b;
    unsigned na, nb;
} args;

static int g1_decode(POINTonE1_affine *p, const byte *a, unsigned n)
{
    return n == 48 && blst_p1_uncompress(p, a) == BLST_SUCCESS &&
           blst_p1_affine_in_g1(p);
}

static int g2_decode(POINTonE2_affine *p, const byte *a, unsigned n)
{
    return n == 96 && blst_p2_uncompress(p, a) == BLST_SUCCESS &&
           blst_p2_affine_in_g2(p);
}

// Convert signed, little-endian scalars to a magnitude without signed overflow.
static unsigned magnitude(byte s[32], const byte *a)
{
    unsigned neg = a[31] >> 7, carry = neg;
    for (unsigned i = 0; i < 32; ++i) {
        carry += a[i] ^ (neg ? 255 : 0);
        s[i] = (byte)carry;
        carry >>= 8;
    }
    return neg;
}

static __attribute__((noinline)) int g1_op(unsigned op, byte *out, const args *v)
{
    POINTonE1 p;
    POINTonE1_affine a, b;
    if (op == 6) {
        if (v->nb > 255) return -1;
        blst_hash_to_g1(&p, v->a, v->na, v->b, v->nb, NULL, 0);
    } else if (op == 2) {
        byte scalar[32];
        if (v->na != 32 || !g1_decode(&a, v->b, v->nb)) return -1;
        unsigned neg = magnitude(scalar, v->a);
        blst_p1_from_affine(&p, &a);
        blst_p1_unchecked_mult(&p, &p, scalar, 256);
        blst_p1_cneg(&p, neg);
    } else {
        if (!g1_decode(&a, v->a, v->na)) return -1;
        blst_p1_from_affine(&p, &a);
        if (op == 0 || op == 3) {
            if (!g1_decode(&b, v->b, v->nb)) return -1;
            if (op == 3) return blst_p1_affine_is_equal(&a, &b);
            blst_p1_add_or_double_affine(&p, &p, &b);
        }
        if (op == 1) blst_p1_cneg(&p, 1);
    }
    blst_p1_compress(out, &p);
    return 48;
}

static __attribute__((noinline)) int g2_op(unsigned op, byte *out, const args *v)
{
    POINTonE2 p;
    POINTonE2_affine a, b;
    if (op == 6) {
        if (v->nb > 255) return -1;
        blst_hash_to_g2(&p, v->a, v->na, v->b, v->nb, NULL, 0);
    } else if (op == 2) {
        byte scalar[32];
        if (v->na != 32 || !g2_decode(&a, v->b, v->nb)) return -1;
        unsigned neg = magnitude(scalar, v->a);
        blst_p2_from_affine(&p, &a);
        // The w4 table fits RAM. The public blst_p2_mult GLS path does not.
        blst_p2_unchecked_mult(&p, &p, scalar, 256);
        blst_p2_cneg(&p, neg);
    } else {
        if (!g2_decode(&a, v->a, v->na)) return -1;
        blst_p2_from_affine(&p, &a);
        if (op == 0 || op == 3) {
            if (!g2_decode(&b, v->b, v->nb)) return -1;
            if (op == 3) return blst_p2_affine_is_equal(&a, &b);
            blst_p2_add_or_double_affine(&p, &p, &b);
        }
        if (op == 1) blst_p2_cneg(&p, 1);
    }
    blst_p2_compress(out, &p);
    return 96;
}

static __attribute__((noinline)) int miller(byte *out, const args *v)
{
    POINTonE1_affine p;
    POINTonE2_affine q;
    vec384fp12 r;
    if (!g1_decode(&p, v->a, v->na) || !g2_decode(&q, v->b, v->nb)) return -1;
    blst_miller_loop(r, &q, &p);
    blst_bendian_from_fp12(out, r);
    return sizeof(r);
}

static unsigned le16(const byte *p)
{
    return p[0] | ((unsigned)p[1] << 8);
}

// Inverse of blst_bendian_from_fp12. Coefficients are canonical field
// elements, each 48 bytes big endian. Read the tail of operand 2 via FIFO.
static int decode_ml(vec384fp12 r, const byte *in, unsigned left)
{
    byte chunk[48];
    vec384 raw, reduced;
    for (unsigned i = 0; i < 3; ++i)
        for (unsigned j = 0; j < 2; ++j)
            for (unsigned k = 0; k < 2; ++k) {
                for (unsigned l = 0; l < 48; ++l) {
                    if (left) {
                        --left;
                        chunk[l] = *in++;
                    } else {
                        unsigned next = stream_byte();
                        if (next > 255) return 0;
                        chunk[l] = next;
                    }
                }
                limbs_from_be_bytes(raw, chunk, 48);
                add_fp(reduced, raw, ZERO_384);
                if (!vec_is_equal(raw, reduced, 48)) return 0;
                mul_fp(r[j][i][k], raw, BLS12_381_RR);
            }
    return !vec_is_zero(r, sizeof(vec384fp12));
}

static __attribute__((noinline)) int combine(unsigned id, byte *out, unsigned n)
{
    vec384fp12 a, b;
    if (n != 1023 || le16(out) != 576 || le16(out+578) != 576) return -1;
    if (!decode_ml(a, out+2, 576) || !decode_ml(b, out+580, n-580) ||
        stream_byte() != 256) return -1;
    if (id == 70) {
        // Equivalent to blst_fp12_finalverify. Reuse a for its GT temporary.
        conjugate_fp12(a);
        mul_fp12(a, a, b);
        blst_final_exp(a, a);
        return blst_fp12_is_one(a);
    }
    mul_fp12(a, a, b);
    blst_bendian_from_fp12(out, a);
    return sizeof(a);
}

int bls(unsigned id, byte *box, unsigned len)
{
    if (id < 54 || id > 70) return -6;
    if (id >= 69) return combine(id, box, len);
    if (len < 2) return -1;
    args v = {box+2, NULL, le16(box), 0};
    if (v.na > len-2) return -1;
    unsigned pos = v.na+2;
    unsigned op = id < 61 ? id-54 : id-61;
    if (op == 1 || op == 4 || op == 5) {
        if (pos != len) return -1;
    } else {
        if (len-pos < 2) return -1;
        v.nb = le16(box+pos);
        v.b = box+pos+2;
        if (v.nb != len-pos-2) return -1;
    }
    if (id == 68) return miller(box, &v);
    if (id < 61) return g1_op(op, box, &v);
    return g2_op(op, box, &v);
}
