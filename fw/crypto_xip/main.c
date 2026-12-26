#include "xip.h"

typedef unsigned char byte;
extern byte mailbox[1024];
void ripemd160(byte *, unsigned);
int verify(unsigned, const byte *, const byte *, unsigned, const byte *);
int pq_verify(unsigned, byte *, unsigned);
int bls(unsigned, byte *, unsigned);

// Consume exactly three length-prefixed arguments, with no trailing bytes.
static int signature(unsigned id, unsigned n)
{
    const byte *arg[3];
    unsigned len[3], pos = 0;
    for (unsigned i = 0; i < 3; i++) {
        if (n - pos < 2) return -1;
        len[i] = mailbox[pos] | (mailbox[pos+1] << 8);
        pos += 2;
        if (len[i] > n - pos) return -1;
        arg[i] = mailbox + pos;
        pos += len[i];
    }
    if (pos != n || len[0] != (id == 52 ? 33u : 32u) ||
        (id == 52 && len[1] != 32) || len[2] != 64) return -1;
    return verify(id, arg[0], arg[1], len[1], arg[2]);
}

// Result register: bytes in bits 25:16, boolean bit 8, status bits 7:0.
unsigned dispatch(void)
{
    unsigned request = REG(0), id = request & 255, n = request >> 16;
    int result;
    switch (id) {
    case 18:
        sha_init(n);
        for (unsigned i = 0; i < n; i++) sha_put(mailbox[i]);
        for (unsigned i = 0; i < 32; i++) mailbox[i] = (byte)sha_get();
        return 32u << 16;
    case 19:
    case 71:
        k_init(id == 19 ? 2 : 3);
        for (unsigned i = 0; i < n; i++) k_put(mailbox[i]);
        k_final();
        for (unsigned i = 0; i < 32; i++) mailbox[i] = (byte)k_get();
        return 32u << 16;
    case 86:
        ripemd160(mailbox,n);
        return 20u << 16;
    case 21:
    case 52:
    case 53:
        result = signature(id,n);
        break;
    default:
        if (id >= 224 && id <= 228) result = pq_verify(id,mailbox,n);
        else if (id >= 54 && id <= 70) result = bls(id,mailbox,n);
        else return 6;
        break;
    }
    if (result < 0) return result == -6 ? 6 : 1;
    if (result > 1023) return 1;
    return (unsigned)result << (result > 1 ? 16 : 8);
}
