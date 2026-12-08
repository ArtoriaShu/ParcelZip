#ifndef PARCELZIP_FAST_ZIP_ACCEL_H
#define PARCELZIP_FAST_ZIP_ACCEL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Updates ZipCrypto 96-bit state (`keys[3]`) with password/plaintext bytes.
void pz_zipcrypto_update_keys(const uint8_t * _Nullable bytes, size_t count, uint32_t * _Nonnull keys);

/// Decrypts `count` bytes of PKWARE ZipCrypto ciphertext in place and updates `keys[3]`.
void pz_zipcrypto_decrypt_inplace(uint8_t * _Nullable buf, size_t count, uint32_t * _Nonnull keys);

/// Writes `block_count` 16-byte little-endian WinZip AES-CTR counter blocks and advances the 128-bit counter.
void pz_aes_ctr_fill_blocks(uint8_t * _Nonnull dst, size_t block_count,
                            uint64_t * _Nonnull counter_lo, uint64_t * _Nonnull counter_hi);

/// Computes `dst[i] ^= src[i]` for `count` non-overlapping bytes.
void pz_xor_inplace(uint8_t * _Nonnull dst, const uint8_t * _Nonnull src, size_t count);

#ifdef __cplusplus
}
#endif

#endif /* PARCELZIP_FAST_ZIP_ACCEL_H */
