// Copyright 2026 zw3rk pte. ltd.
// SPDX-License-Identifier: Apache-2.0
// QuantumDingo verification, pure mode with empty context. All SHA calls
// use the shared MMIO engines. See pq.md for the replay protocol.
#include <stdint.h>
#include "xip.h"
#include "pq_twiddles.h"

typedef unsigned char byte;

static int read_bytes(byte *p, unsigned n)
{
    while (n--) {
        unsigned x = stream_byte();
        if (x > 255) return 0;
        *p++ = (byte)x;
    }
    return 1;
}

static void sha_bytes(const byte *p, unsigned n)
{
    while (n--) sha_put(*p++);
}

static void sha_digest(byte *p, unsigned n)
{
    while (n--) *p++ = (byte)sha_get();
}

static void absorb(const byte *p, unsigned n)
{
    while (n--) k_put(*p++);
}

static void squeeze(byte *p, unsigned n)
{
    k_final();
    while (n--) *p++ = (byte)k_get();
}

// SHAKE256(tr || 0x00 || ctx_len || msg), where tr = SHAKE256(pk,64).
static void representative(byte mu[64], const byte *msg, unsigned len)
{
    squeeze(mu, 64);
    k_init(1);
    absorb(mu, 64);
    k_put(0);
    k_put(0);
    absorb(msg, len);
    squeeze(mu, 64);
}

// FIPS 205 SHA2-128s uses 22-byte compressed addresses. Encode the
// layer and 54-bit tree separately so the RV32I never needs a 64-bit shift.
struct slh_state {
    byte pk[32];
    byte layer;
    byte tree[8];
};

static void sha_be32(unsigned x)
{
    sha_put(x >> 24);
    sha_put((byte)(x >> 16));
    sha_put((byte)(x >> 8));
    sha_put((byte)x);
}

static void slh_hash(const struct slh_state *s, unsigned type, unsigned key,
                     unsigned height, unsigned index, const byte *data,
                     unsigned n, byte *out)
{
    sha_init(64 + 22 + n);
    sha_bytes(s->pk, 16);
    for (unsigned i = 0; i < 48; ++i) sha_put(0);
    sha_put(s->layer);
    sha_bytes(s->tree, 8);
    sha_put(type);
    sha_be32(key);
    sha_be32(height);
    sha_be32(index);
    sha_bytes(data, n);
    sha_digest(out, 16);
}

static int merkle_path(const struct slh_state *s, unsigned type,
                       unsigned key, unsigned index, unsigned h, byte node[16])
{
    byte pair[32];
    for (unsigned i = 1; i <= h; ++i) {
        const unsigned side = (index & 1) << 4;
        for (unsigned j = 0; j < 16; ++j) pair[side + j] = node[j];
        if (!read_bytes(pair + (16 - side), 16)) return 0;
        index >>= 1;
        slh_hash(s, type, key, i, index, pair, 32, node);
    }
    return 1;
}

// Keep per-algorithm workspaces out of the common dispatch frame.
static __attribute__((noinline)) int slh_verify(const byte *msg, unsigned len)
{
    struct slh_state s = {0};
    byte r[16], digest[32], node[16], roots[35 * 16];
    if (!read_bytes(s.pk, 32) || !read_bytes(r, 16)) return -1;

    // H_msg = MGF1(R || PK.seed || SHA256(R || PK || M'),30).
    sha_init(50 + len);
    sha_bytes(r, 16);
    sha_bytes(s.pk, 32);
    sha_put(0);
    sha_put(0);
    sha_bytes(msg, len);
    sha_digest(digest, 32);
    sha_init(68);
    sha_bytes(r, 16);
    sha_bytes(s.pk, 16);
    sha_bytes(digest, 32);
    sha_be32(0);
    sha_digest(digest, 30);

    for (unsigned i = 1; i < 8; ++i) s.tree[i] = digest[20+i];
    s.tree[1] &= 63;
    unsigned leaf = ((digest[28] & 1u) << 8) | digest[29];

    // Fourteen 12-bit FORS leaf indices, most significant bit first.
    for (unsigned i = 0; i < 14; ++i) {
        const byte *p = digest + i + (i >> 1);
        unsigned idx = ((unsigned)p[0] << 8) | p[1];
        idx = ((i & 1) ? (idx & 4095) : (idx >> 4)) | (i << 12);
        byte *root = roots + 16*i;
        if (!read_bytes(root, 16)) return -1;
        slh_hash(&s, 3, leaf, 0, idx, root, 16, root);
        if (!merkle_path(&s, 3, leaf, idx, 12, root)) return -1;
    }
    slh_hash(&s, 4, leaf, 0, 0, roots, 14*16, node);

    // Seven XMSS layers. Reuse FORS space for WOTS+ chain endpoints.
    for (s.layer = 0; s.layer < 7; ++s.layer) {
        unsigned checksum = 0;
        for (unsigned i = 0; i < 35; ++i) {
            unsigned digit;
            if (i < 32) {
                digit = (node[i >> 1] >> ((i & 1) ? 0 : 4)) & 15;
                checksum += 15 - digit;
            } else {
                digit = (checksum >> (4 * (34 - i))) & 15;
            }
            byte *root = roots + 16*i;
            if (!read_bytes(root, 16)) return -1;
            for (unsigned j = digit; j < 15; ++j)
                slh_hash(&s, 0, leaf, i, j, root, 16, root);
        }
        slh_hash(&s, 1, leaf, 0, 0, roots, sizeof roots, node);
        if (!merkle_path(&s, 2, 0, leaf, 9, node)) return -1;
        leaf = ((s.tree[6] & 1u) << 8) | s.tree[7];
        for (unsigned j = 7; j >= 2; --j)
            s.tree[j] = (byte)((s.tree[j-2] << 7) | (s.tree[j-1] >> 1));
        s.tree[1] = 0;
    }
    for (unsigned i = 0; i < 16; ++i)
        if (node[i] != s.pk[16+i]) return 0;
    return 1;
}

// Both lattice verifiers use a negacyclic number theoretic transform.
// R = 2^32. Given canonical residues, the Montgomery quotient is in
// (-q, q). The low words cancel exactly, leaving a high-word subtraction.
static unsigned sub_mod(unsigned a, unsigned b, unsigned q)
{
    return a < b ? a + q - b : a - b;
}

static unsigned mont(unsigned a, unsigned b, unsigned q, unsigned inv)
{
    uint64_t t = mul32(a, b);
    unsigned m = (unsigned)t * inv;
    return sub_mod((unsigned)(t >> 32), (unsigned)(mul32(m, q) >> 32), q);
}

static void forward(unsigned *v, unsigned n, const unsigned *w,
                    unsigned q, unsigned inv)
{
    for (unsigned groups = 1, half = n >> 1; half; groups <<= 1, half >>= 1) {
        unsigned pos = 0;
        for (unsigned i = 0; i < groups; ++i) {
            unsigned factor = w[groups + i];
            for (unsigned j = 0; j < half; ++j, ++pos) {
                unsigned x = v[pos], y = mont(v[pos+half], factor, q, inv);
                v[pos] = sub_mod(x, q - y, q);
                v[pos+half] = sub_mod(x, y, q);
            }
            pos += half;
        }
    }
}

// Inputs are pointwise Montgomery products. Multiply by R^2/n at the
// end to undo both the transform's scale and the extra factor 1/R.
static void inverse(unsigned *v, unsigned n, const unsigned *w,
                    unsigned q, unsigned inv, unsigned scale)
{
    for (unsigned groups = n >> 1, half = 1; groups; groups >>= 1, half <<= 1) {
        unsigned pos = 0;
        for (unsigned i = 0; i < groups; ++i) {
            unsigned factor = q - w[2*groups - 1 - i];
            for (unsigned j = 0; j < half; ++j, ++pos) {
                unsigned x = v[pos], y = v[pos+half];
                v[pos] = sub_mod(x, q - y, q);
                v[pos+half] = mont(sub_mod(x, y, q), factor, q, inv);
            }
            pos += half;
        }
    }
    for (unsigned i = 0; i < n; ++i) v[i] = mont(v[i], scale, q, inv);
}

// FN-DSA-512 uses the go-fn-dsa v0.3.0 little-endian encoding, NTT
// public key and both the squared norm and infinity norm checks.
static __attribute__((noinline)) int fn_verify(const byte *msg, unsigned len)
{
    unsigned h[512], v[512];
    byte mu[64], nonce[40];
    if (stream_byte() != 9) return 0;
    k_init(1);
    k_put(9);
    unsigned bits = 0, count = 0;
    for (unsigned i = 0; i < 512; ++i) {
        while (count < 14) {
            unsigned b = stream_byte();
            if (b > 255) return -1;
            k_put(b);
            bits |= b << count;
            count += 8;
        }
        h[i] = bits & 16383;
        if (h[i] >= FN_Q) return 0;
        bits >>= 14;
        count -= 14;
    }
    representative(mu, msg, len);
    if (stream_byte() != 0x39 || !read_bytes(nonce, 40)) return 0;
    unsigned norm = 0, left = 625;
    for (unsigned i = 0; i < 512; ++i) {
        // Decode 8 low bits and the unary high part of each coefficient.
        if (!left--) return 0;
        unsigned b = stream_byte();
        if (b > 255) return -1;
        bits |= b << count;
        unsigned neg = bits & 1, x = (bits >> 1) & 127;
        bits >>= 8;
        while (!(bits & 1)) {
            if (!count) {
                if (!left--) return 0;
                bits = stream_byte();
                if (bits > 255) return -1;
                count = 8;
                continue;
            }
            x += 128;
            if (x > 840) return 0;
            bits >>= 1;
            --count;
        }
        bits >>= 1;
        --count;
        if (!x && neg) return 0;
        norm += x*x;
        v[i] = neg ? FN_Q - x : x;
    }
    if (bits) return 0;
    while (left--) if (stream_byte() != 0) return 0;

    forward(v, 512, FN_twiddle, FN_Q, FN_INV);
    for (unsigned i = 0; i < 512; ++i) v[i] = mont(v[i], h[i], FN_Q, FN_INV);
    inverse(v, 512, FN_twiddle, FN_Q, FN_INV, FN_SCALE);
    k_init(1);
    absorb(nonce, 40);
    absorb(mu, 64);
    k_final();
    for (unsigned i = 0; i < 512; ++i) {
        unsigned x;
        do {
            x = k_get();
            x |= k_get() << 8;
        } while (x >= 5 * FN_Q);
        while (x >= FN_Q) x -= FN_Q;
        x = sub_mod(x, v[i], FN_Q);
        if (x > FN_Q / 2) x = FN_Q - x;
        if (x > 840) return 0;
        norm += x*x;
    }
    return norm <= 34034726;
}

// ML-DSA parameters from FIPS 204, Table 1.
struct ml_params {
    unsigned k, l, tau, beta, omega, width, gamma2;
};
static const struct ml_params ml_sets[3] = {
    {4, 4, 39,  78, 80, 18, (ML_Q-1)/88},
    {6, 5, 49, 196, 55, 20, (ML_Q-1)/32},
    {8, 7, 60, 120, 75, 20, (ML_Q-1)/32}
};

// Reconstruct one z polynomial from the stream. Bind every replay to
// the first pass through SHA-256. Reject ||z||_inf >= gamma1-beta.
static int ml_z(unsigned v[256], const struct ml_params *p)
{
    unsigned width = p->width, base = 1u << width;
    unsigned bits = 0, count = 0;
    for (unsigned i = 0; i < 256; ++i) {
        while (count < width) {
            unsigned b = stream_byte();
            if (b > 255) return -1;
            sha_put(b);
            bits |= b << count;
            count += 8;
        }
        unsigned x = bits & (base - 1);
        if (x <= p->beta || x >= base - p->beta) return 0;
        v[i] = sub_mod(base >> 1, x, ML_Q);
        bits >>= width;
        count -= width;
    }
    forward(v, 256, ML_twiddle, ML_Q, ML_INV);
    return 1;
}

// ExpandA produces coefficients directly in the NTT domain. Consume
// SHAKE128 rejection samples immediately, without storing a matrix.
static void ml_accumulate(unsigned a[256], const unsigned z[256],
                          const byte rho[32], unsigned row, unsigned col)
{
    k_init(0);
    absorb(rho, 32);
    k_put(col);
    k_put(row);
    k_final();
    for (unsigned j = 0; j < 256; ++j) {
        unsigned x;
        do {
            x = k_get();
            x |= k_get() << 8;
            x |= (k_get() & 127) << 16;
        } while (x >= ML_Q);
        unsigned y = mont(z[j], x, ML_Q, ML_INV);
        a[j] = sub_mod(a[j], ML_Q - y, ML_Q);
    }
}

// SampleInBall with the Fisher-Yates permutation encoded sparsely.
// Index i in pos[] always retains sign bit i.
static void ml_challenge(byte pos[60], byte signs[8], const byte *ct,
                         unsigned ct_len, unsigned tau)
{
    k_init(1);
    absorb(ct, ct_len);
    squeeze(signs, 8);
    for (unsigned i = 0; i < tau; ++i) {
        unsigned hi = 256 - tau + i, j;
        do { j = k_get(); } while (j > hi);
        for (unsigned t = 0; t < i; ++t)
            if (pos[t] == j) pos[t] = (byte)hi;
        pos[i] = (byte)j;
    }
}

// Decode 10-bit t1 into the previous z workspace, then subtract the
// sparse negacyclic product c*t1*2^13 directly in the coefficient domain.
static void ml_subtract(unsigned a[256], unsigned work[256], const byte *t1,
                        const byte pos[60], const byte signs[8], unsigned tau)
{
    unsigned bits = 0, count = 0;
    for (unsigned j = 0; j < 256; ++j) {
        while (count < 10) {
            bits |= (unsigned)*t1++ << count;
            count += 8;
        }
        work[j] = (bits & 1023) << 13;
        bits >>= 10;
        count -= 10;
    }
    for (unsigned i = 0; i < tau; ++i) {
        unsigned neg = (signs[i >> 3] >> (i & 7)) & 1;
        for (unsigned j = 0; j < 256; ++j) {
            unsigned t = j + pos[i], x = work[j];
            if (neg ^ (t >> 8)) x = ML_Q - x;
            a[t & 255] = sub_mod(a[t & 255], x, ML_Q);
        }
    }
}

static int ml_hints(const struct ml_params *p, byte *h)
{
    if (!read_bytes(h, p->omega + p->k)) return -1;
    unsigned begin = 0;
    for (unsigned i = 0; i < p->k; ++i) {
        unsigned end = h[p->omega+i];
        if (end < begin || end > p->omega) return 0;
        for (unsigned j = begin+1; j < end; ++j)
            if (h[j] <= h[j-1]) return 0;
        begin = end;
    }
    while (begin < p->omega) if (h[begin++]) return 0;
    return 1;
}

// Apply UseHint then overwrite consumed t1 with w1Encode for this row.
static void ml_pack(byte *out, const unsigned a[256], const byte *h,
                    unsigned nh, const struct ml_params *p)
{
    unsigned g = p->gamma2, m = p->k == 4 ? 44 : 16;
    unsigned bits = 0, count = 0;
    for (unsigned i = 0; i < 256; ++i) {
        unsigned hi = (a[i] + g - 1) / (2*g);
        unsigned positive = a[i] > hi*(2*g);
        if (hi == m) hi = 0;
        if (nh && i == *h) {
            hi = sub_mod(hi, positive ? m - 1 : 1, m);
            --nh;
            ++h;
        }
        bits |= hi << count;
        count += m == 44 ? 6 : 4;
        if (count >= 8) {
            *out++ = (byte)bits;
            bits >>= 8;
            count -= 8;
        }
    }
}

static __attribute__((noinline)) int ml_verify(byte *msg, unsigned len, const struct ml_params *p)
{
    byte rho[32], mu[64];
    byte t1[8][320];
    unsigned a[256], work[256];
    if (!read_bytes(rho, 32)) return -1;
    k_init(1);
    absorb(rho, 32);
    for (unsigned i = 0; i < p->k; ++i) {
        if (!read_bytes(t1[i], 320)) return -1;
        absorb(t1[i], 320);
    }
    representative(mu, msg, len);
    // Message is now fully committed to mu. Reuse the first 248 bytes of
    // the mailbox for ct[64], digest[32], h[84], pos[60], signs[8].
    byte *ct = msg, *digest = msg+64, *h = msg+96;
    byte *pos = msg+180, *signs = msg+240;
    unsigned ct_len = p->k * 8;
    if (!read_bytes(ct, ct_len)) return -1;
    ml_challenge(pos, signs, ct, ct_len, p->tau);
    unsigned begin = 0;
    for (unsigned i = 0; i < p->k; ++i) {
        for (unsigned j = 0; j < 256; ++j) a[j] = 0;
        sha_init(p->l * p->width * 32);
        for (unsigned j = 0; j < p->l; ++j) {
            int ok = ml_z(work, p);
            if (ok != 1) return ok;
            ml_accumulate(a, work, rho, i, j);
        }
        if (i == 0) {
            sha_digest(digest, 32);
            int ok = ml_hints(p, h);
            if (ok != 1) return ok;
        } else {
            for (unsigned j = 0; j < 32; ++j)
                if (sha_get() != digest[j]) return 0;
        }
        inverse(a, 256, ML_twiddle, ML_Q, ML_INV, ML_SCALE);
        ml_subtract(a, work, t1[i], pos, signs, p->tau);
        unsigned end = h[p->omega+i];
        ml_pack(t1[i], a, h+begin, end-begin, p);
        begin = end;
    }
    k_init(1);
    absorb(mu, 64);
    for (unsigned i = 0; i < p->k; ++i) absorb(t1[i], p->k == 4 ? 192 : 128);
    k_final();
    for (unsigned j = 0; j < ct_len; ++j)
        if (k_get() != ct[j]) return 0;
    return 1;
}

int pq_verify(unsigned id, byte *mailbox, unsigned len)
{
    int ok;
    if (id == 224) ok = slh_verify(mailbox, len);
    else if (id == 225) ok = fn_verify(mailbox, len);
    else if (id >= 226 && id <= 228) ok = ml_verify(mailbox, len, ml_sets + (id-226));
    else return -1;
    if (ok == 1 && stream_byte() != 256) ok = -1;
    // Always drain any unread stream bytes (e.g. after early reject) so the
    // host CMD_STREAM exchange finishes cleanly before RSP_RESULT.
    while (stream_byte() <= 255) ;
    return ok;
}
