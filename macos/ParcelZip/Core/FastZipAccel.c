#include "FastZipAccel.h"

#include <string.h>

#if defined(__aarch64__) && defined(__ARM_FEATURE_CRC32)
#include <arm_acle.h>
#define PZ_HAS_HW_CRC32 1
#else
#define PZ_HAS_HW_CRC32 0
static uint32_t pz_crc_table[256];
static int pz_crc_table_ready = 0;

static void pz_ensure_crc_table(void) {
    if (__builtin_expect(pz_crc_table_ready, 1)) {
        return;
    }
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t c = i;
        for (int bit = 0; bit < 8; bit++) {
            c = (c & 1u) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
        }
        pz_crc_table[i] = c;
    }
    __atomic_store_n(&pz_crc_table_ready, 1, __ATOMIC_RELEASE);
}
#endif

static inline uint32_t pz_crc32_byte(uint32_t crc, uint8_t b) {
#if PZ_HAS_HW_CRC32
    return __crc32b(crc, b);
#else
    return (crc >> 8) ^ pz_crc_table[(crc ^ (uint32_t)b) & 0xFFu];
#endif
}

void pz_zipcrypto_update_keys(const uint8_t * _Nullable bytes, size_t count, uint32_t * _Nonnull keys) {
    if (bytes == NULL || count == 0) {
        return;
    }
#if !PZ_HAS_HW_CRC32
    pz_ensure_crc_table();
#endif
    uint32_t k0 = keys[0];
    uint32_t k1 = keys[1];
    uint32_t k2 = keys[2];
    for (size_t i = 0; i < count; i++) {
        k0 = pz_crc32_byte(k0, bytes[i]);
        k1 = (k1 + (k0 & 0xFFu)) * 134775813u + 1u;
        k2 = pz_crc32_byte(k2, (uint8_t)(k1 >> 24));
    }
    keys[0] = k0;
    keys[1] = k1;
    keys[2] = k2;
}

void pz_zipcrypto_decrypt_inplace(uint8_t * _Nullable buf, size_t count, uint32_t * _Nonnull keys) {
    if (buf == NULL || count == 0) {
        return;
    }
#if !PZ_HAS_HW_CRC32
    pz_ensure_crc_table();
#endif
    uint32_t k0 = keys[0];
    uint32_t k1 = keys[1];
    uint32_t k2 = keys[2];
    uint32_t t = (k2 & 0xFFFFu) | 2u;

    size_t i = 0;
    for (; i + 4 <= count; i += 4) {
        uint8_t c0 = buf[i] ^ (uint8_t)((t * (t ^ 1u)) >> 8);
        buf[i] = c0;
        k0 = pz_crc32_byte(k0, c0);
        k1 = (k1 + (k0 & 0xFFu)) * 134775813u + 1u;
        k2 = pz_crc32_byte(k2, (uint8_t)(k1 >> 24));
        t = (k2 & 0xFFFFu) | 2u;

        uint8_t c1 = buf[i + 1] ^ (uint8_t)((t * (t ^ 1u)) >> 8);
        buf[i + 1] = c1;
        k0 = pz_crc32_byte(k0, c1);
        k1 = (k1 + (k0 & 0xFFu)) * 134775813u + 1u;
        k2 = pz_crc32_byte(k2, (uint8_t)(k1 >> 24));
        t = (k2 & 0xFFFFu) | 2u;

        uint8_t c2 = buf[i + 2] ^ (uint8_t)((t * (t ^ 1u)) >> 8);
        buf[i + 2] = c2;
        k0 = pz_crc32_byte(k0, c2);
        k1 = (k1 + (k0 & 0xFFu)) * 134775813u + 1u;
        k2 = pz_crc32_byte(k2, (uint8_t)(k1 >> 24));
        t = (k2 & 0xFFFFu) | 2u;

        uint8_t c3 = buf[i + 3] ^ (uint8_t)((t * (t ^ 1u)) >> 8);
        buf[i + 3] = c3;
        k0 = pz_crc32_byte(k0, c3);
        k1 = (k1 + (k0 & 0xFFu)) * 134775813u + 1u;
        k2 = pz_crc32_byte(k2, (uint8_t)(k1 >> 24));
        t = (k2 & 0xFFFFu) | 2u;
    }
    for (; i < count; i++) {
        uint8_t c = buf[i] ^ (uint8_t)((t * (t ^ 1u)) >> 8);
        buf[i] = c;
        k0 = pz_crc32_byte(k0, c);
        k1 = (k1 + (k0 & 0xFFu)) * 134775813u + 1u;
        k2 = pz_crc32_byte(k2, (uint8_t)(k1 >> 24));
        t = (k2 & 0xFFFFu) | 2u;
    }

    keys[0] = k0;
    keys[1] = k1;
    keys[2] = k2;
}

void pz_aes_ctr_fill_blocks(uint8_t * _Nonnull dst, size_t block_count,
                            uint64_t * _Nonnull counter_lo, uint64_t * _Nonnull counter_hi) {
    uint64_t lo = *counter_lo;
    uint64_t hi = *counter_hi;
    for (size_t b = 0; b < block_count; b++) {
        uint8_t *out = dst + b * 16;
        memcpy(out, &lo, sizeof(uint64_t));
        memcpy(out + 8, &hi, sizeof(uint64_t));
        lo += 1;
        if (__builtin_expect(lo == 0, 0)) {
            hi += 1;
        }
    }
    *counter_lo = lo;
    *counter_hi = hi;
}

void pz_xor_inplace(uint8_t * _Nonnull dst, const uint8_t * _Nonnull src, size_t count) {
    uint8_t * __restrict d = dst;
    const uint8_t * __restrict s = src;
    for (size_t i = 0; i < count; i++) {
        d[i] ^= s[i];
    }
}
