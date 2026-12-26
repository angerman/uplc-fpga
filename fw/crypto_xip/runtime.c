#include "xip.h"

void *memcpy(void *out, const void *in, size_t n)
{
    unsigned char *p = out;
    const unsigned char *q = in;
    while (n--) *p++ = *q++;
    return out;
}

void *memset(void *out, int x, size_t n)
{
    unsigned char *p = out;
    while (n--) *p++ = (unsigned char)x;
    return out;
}

int memcmp(const void *a, const void *b, size_t n)
{
    const unsigned char *p = a, *q = b;
    while (n--) {
        if (*p != *q) return *p - *q;
        p++;
        q++;
    }
    return 0;
}

uint32_t __mulsi3(uint32_t a, uint32_t b)
{
    return (uint32_t)mul32(a,b);
}

uint64_t __muldi3(uint64_t a, uint64_t b)
{
    uint64_t low = mul32((uint32_t)a, (uint32_t)b);
    uint32_t high = __mulsi3((uint32_t)(a >> 32), (uint32_t)b)
                  + __mulsi3((uint32_t)(b >> 32), (uint32_t)a);
    return low + ((uint64_t)high << 32);
}

static uint32_t divide(uint32_t a, uint32_t b, int remainder)
{
    uint32_t q = 0, r = 0;
    for (unsigned i = 0; i < 32; i++) {
        r = (r << 1) | (a >> 31);
        a <<= 1;
        q <<= 1;
        if (r >= b) {
            r -= b;
            q++;
        }
    }
    return remainder ? r : q;
}

uint32_t __udivsi3(uint32_t a, uint32_t b) { return divide(a,b,0); }
uint32_t __umodsi3(uint32_t a, uint32_t b) { return divide(a,b,1); }
