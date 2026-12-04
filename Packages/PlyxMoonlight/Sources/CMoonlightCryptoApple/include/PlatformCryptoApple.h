#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Swift CryptoKit AES-GCM encryption bridge implemented in AppleCryptoBridge.swift.
bool plyx_apple_aes_gcm_encrypt(
    const uint8_t* key, int32_t keyLength,
    const uint8_t* iv, int32_t ivLength,
    const uint8_t* inputData, int32_t inputDataLength,
    uint8_t* outputData, int32_t* outputDataLength,
    uint8_t* tag, int32_t tagLength);

/// Swift CryptoKit AES-GCM decryption bridge implemented in AppleCryptoBridge.swift.
bool plyx_apple_aes_gcm_decrypt(
    const uint8_t* key, int32_t keyLength,
    const uint8_t* iv, int32_t ivLength,
    const uint8_t* inputData, int32_t inputDataLength,
    const uint8_t* tag, int32_t tagLength,
    uint8_t* outputData, int32_t* outputDataLength);

#ifdef __cplusplus
}
#endif
