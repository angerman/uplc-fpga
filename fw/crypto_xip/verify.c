// SPDX-License-Identifier: Apache-2.0
// Verification of public inputs only. The mailbox parser validates lengths.
#include "micro_ecc.inc"
#include <stddef.h>

int ed25519_check(const uint8_t sig[64], const uint8_t pk[32],
                  const uint8_t *msg, size_t len);

typedef uint32_t word256[8];
typedef struct {
    word256 x, y, z;
} point;

static int lift(uint32_t q[16], const uint8_t pk[32], unsigned odd)
{
    uECC_Curve c = &curve_secp256k1;
    uint32_t *y = q + 8;
    word256 rhs, check;
    uECC_vli_bytesToNative(q, pk, 32);
    if (uECC_vli_cmp_unsafe(q, c->p, 8) >= 0) return 0;
    c->x_side(rhs, q, c);
    uECC_vli_set(y, rhs, 8);
    c->mod_sqrt(y, c);
    uECC_vli_modSquare_fast(check, y, c);
    if (!uECC_vli_equal(check, rhs, 8)) return 0;
    if ((y[0] & 1) != odd) uECC_vli_sub(y, c->p, y, 8);
    return 1;
}

// Add affine Q to P. micro-ecc's co-Z add requires distinct x coordinates.
// Handle infinity, equal points and inverses before using that formula.
static void add(point *p, const uint32_t q[16])
{
    uECC_Curve c = &curve_secp256k1;
    if (uECC_vli_isZero(p->z, 8)) {
        uECC_vli_set(p->x, q, 8);
        uECC_vli_set(p->y, q+8, 8);
        p->z[0] = 1;
        return;
    }
    word256 x, y, dx;
    uECC_vli_set(x, q, 8);
    uECC_vli_set(y, q+8, 8);
    apply_z(x, y, p->z, c);
    if (uECC_vli_equal(p->x, x, 8)) {
        if (uECC_vli_equal(p->y, y, 8)) c->double_jacobian(p->x, p->y, p->z, c);
        else uECC_vli_clear(p->z, 8);
        return;
    }
    uECC_vli_modSub(dx, p->x, x, c->p, 8);
    uECC_vli_modMult_fast(p->z, p->z, dx, c);
    XYcZ_add(x, y, p->x, p->y, c);
}

// Evaluate aG + bQ. Both signature schemes reject the point at infinity.
static int linear_combination(point *p, const word256 a, const word256 b,
                              const uint32_t q[16])
{
    uECC_Curve c = &curve_secp256k1;
    uECC_vli_clear(p->z, 8);
    for (int i = 255; i >= 0; --i) {
        c->double_jacobian(p->x, p->y, p->z, c);
        if (uECC_vli_testBit(a, i)) add(p, c->G);
        if (uECC_vli_testBit(b, i)) add(p, q);
    }
    if (uECC_vli_isZero(p->z, 8)) return 0;
    uECC_vli_modInv(p->z, p->z, c->p, 8);
    apply_z(p->x, p->y, p->z, c);
    return 1;
}

// Both field and digest values are < 2^256 < 2n.
static void reduce_order(word256 x)
{
    const uint32_t *n = curve_secp256k1.n;
    if (uECC_vli_cmp_unsafe(x, n, 8) >= 0) uECC_vli_sub(x, x, n, 8);
}

static int ecdsa(const uint8_t pk[33], const uint8_t hash[32],
                 const word256 r, const word256 s)
{
    const uint32_t *n = curve_secp256k1.n;
    uint32_t q[16];
    if ((pk[0] != 2 && pk[0] != 3) || !lift(q, pk+1, pk[0] & 1)) return -1;
    if (uECC_vli_cmp_unsafe(r, n, 8) >= 0 || uECC_vli_cmp_unsafe(s, n, 8) >= 0)
        return -1;
    // Compact encoding permits zero, but such a signature cannot verify.
    if (uECC_vli_isZero(r, 8) || uECC_vli_isZero(s, 8)) return 0;

    word256 inv, a, b;
    uECC_vli_sub(inv, n, s, 8);
    if (uECC_vli_cmp_unsafe(s, inv, 8) > 0) return 0; // Plutus low-S
    uECC_vli_modInv(inv, s, n, 8);
    uECC_vli_bytesToNative(a, hash, 32);
    uECC_vli_modMult(a, a, inv, n, 8);
    uECC_vli_modMult(b, r, inv, n, 8);
    point p;
    if (!linear_combination(&p, a, b, q)) return 0;
    reduce_order(p.x);
    return uECC_vli_equal(p.x, r, 8);
}

static void sha_bytes(const uint8_t *p, unsigned len)
{
    for (unsigned i = 0; i < len; ++i) sha_put(p[i]);
}

static int schnorr(const uint8_t pk[32], const uint8_t *msg, unsigned len,
                   const uint8_t sig[64], const word256 r, const word256 s)
{
    uECC_Curve c = &curve_secp256k1;
    uint32_t q[16];
    if (!lift(q, pk, 0)) return -1;
    if (uECC_vli_cmp_unsafe(r, c->p, 8) >= 0 ||
        uECC_vli_cmp_unsafe(s, c->n, 8) >= 0) return 0;

    // BIP-340 tagged SHA-256 challenge over the original message.
    static const uint8_t tag[] = "BIP0340/challenge";
    uint8_t h[32];
    sha_init(sizeof(tag)-1);
    sha_bytes(tag, sizeof(tag)-1);
    for (unsigned i = 0; i < 32; ++i) h[i] = sha_get();
    sha_init(128 + len);
    sha_bytes(h, 32);
    sha_bytes(h, 32);
    sha_bytes(sig, 32);
    sha_bytes(pk, 32);
    sha_bytes(msg, len);
    for (unsigned i = 0; i < 32; ++i) h[i] = sha_get();

    word256 e;
    uECC_vli_bytesToNative(e, h, 32);
    reduce_order(e);
    uECC_vli_sub(q+8, c->p, q+8, 8); // -Q
    point p;
    return linear_combination(&p, s, e, q) && !(p.y[0] & 1) &&
           uECC_vli_equal(p.x, r, 8);
}

int verify(unsigned id, const uint8_t *pk, const uint8_t *msg, unsigned len,
           const uint8_t *sig)
{
    if (!pk || (!msg && len) || !sig) return -1;
    if (id == 21) return ed25519_check(sig, pk, msg, len) == 0;
    word256 r, s;
    uECC_vli_bytesToNative(r, sig, 32);
    uECC_vli_bytesToNative(s, sig+32, 32);
    if (id == 52 && len == 32) return ecdsa(pk, msg, r, s);
    if (id == 53 && len <= 65535 - 128) return schnorr(pk, msg, len, sig, r, s);
    return -1;
}
