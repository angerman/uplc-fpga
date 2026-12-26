#ifndef XIP_H
#define XIP_H
#include <stdint.h>
#include <stddef.h>

void *memcpy(void *, const void *, size_t);
void *memset(void *, int, size_t);
int memcmp(const void *, const void *, size_t);

#define REG(i) (((volatile uint32_t *)0x10000000u)[i])
static inline unsigned stream_byte(void) { return REG(2); }
static inline void sha_init(unsigned n) { REG(3) = n; }
static inline void sha_put(unsigned x) { REG(4) = x; }
static inline unsigned sha_get(void) { return REG(5); }
static inline void k_init(unsigned mode) { REG(6) = mode; }
static inline void k_put(unsigned x) { REG(7) = x; }
static inline void k_final(void) { REG(8) = 1; }
static inline unsigned k_get(void) { return REG(9); }
static inline uint64_t mul32(uint32_t a, uint32_t b)
{
    REG(10) = a;
    REG(11) = b;
    uint32_t lo = REG(12);
    return ((uint64_t)REG(13) << 32) | lo;
}
#endif
