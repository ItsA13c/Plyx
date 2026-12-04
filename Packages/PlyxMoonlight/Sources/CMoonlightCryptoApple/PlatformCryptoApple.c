#include "PlatformCryptoApple.h"
#include "../../Vendor/moonlight-common-c/src/PlatformCrypto.h"

#include <CommonCrypto/CommonCryptor.h>
#include <Security/SecRandom.h>
#include <stdlib.h>
#include <string.h>

struct evp_cipher_ctx_st {
    CCCryptorRef cryptor;
    bool isEncrypt;
    bool usesPkcs7;
};

static int addPkcs7PaddingInPlace(unsigned char* plaintext, int plaintextLen) {
    int paddedLength = ROUND_TO_PKCS7_PADDED_LEN(plaintextLen);
    unsigned char paddingByte = (unsigned char)(16 - (plaintextLen % 16));

    memset(&plaintext[plaintextLen], paddingByte, (size_t)(paddedLength - plaintextLen));

    return paddedLength;
}

static bool isReplayedMessage(PPLT_CRYPTO_CONTEXT ctx, int algorithm, int flags, unsigned char replayWindowIndex, unsigned int sequenceNumber) {
    if (algorithm == ALGORITHM_AES_CBC || (flags & CIPHER_FLAG_NO_REPLAY_CHECK)) {
        return false;
    }

    if (replayWindowIndex >= ctx->replayWindowCount) {
        return true;
    }

    PREPLAY_WINDOW window = &ctx->replayWindows[replayWindowIndex];
    if (!window->decryptedAuthedMessage) {
        return false;
    }

    uint32_t diff = sequenceNumber - window->lastDecryptedAuthedSeqNum;
    if (diff > 0 && diff < 0x80000000U) {
        // Newer sequence number
        return false;
    }

    if (diff == 0) {
        // Duplicate of highest received sequence number
        return true;
    }

    // Packet is older than lastDecryptedAuthedSeqNum
    uint32_t offset = window->lastDecryptedAuthedSeqNum - sequenceNumber;
    if (offset >= REPLAY_WINDOW_SIZE) {
        return true;
    }

    int wordIndex = (int)(offset / 64);
    int bitIndex = (int)(offset % 64);
    return (window->replayWindow[wordIndex] & ((uint64_t)1 << bitIndex)) != 0;
}

static void shiftReplayWindow(PREPLAY_WINDOW window, uint32_t shift) {
    if (shift >= REPLAY_WINDOW_SIZE) {
        memset(window->replayWindow, 0, sizeof(window->replayWindow));
        window->replayWindow[0] = 1;
        return;
    }

    int wordShift = (int)(shift / 64);
    int bitShift = (int)(shift % 64);

    for (int i = REPLAY_WINDOW_WORDS - 1; i >= 0; i--) {
        uint64_t val = 0;
        if (i >= wordShift) {
            val = window->replayWindow[i - wordShift] << bitShift;
            if (bitShift > 0 && i > wordShift) {
                val |= window->replayWindow[i - wordShift - 1] >> (64 - bitShift);
            }
        }
        window->replayWindow[i] = val;
    }

    window->replayWindow[0] |= 1;
}

static void recordSuccessfulAuthenticatedDecryption(PPLT_CRYPTO_CONTEXT ctx, int flags, unsigned char replayWindowIndex, unsigned int sequenceNumber) {
    if (flags & CIPHER_FLAG_NO_REPLAY_CHECK) {
        return;
    }

    if (replayWindowIndex >= ctx->replayWindowCount) {
        return;
    }

    PREPLAY_WINDOW window = &ctx->replayWindows[replayWindowIndex];
    if (!window->decryptedAuthedMessage) {
        window->decryptedAuthedMessage = true;
        window->lastDecryptedAuthedSeqNum = sequenceNumber;
        memset(window->replayWindow, 0, sizeof(window->replayWindow));
        window->replayWindow[0] = 1;
        return;
    }

    uint32_t diff = sequenceNumber - window->lastDecryptedAuthedSeqNum;
    if (diff > 0 && diff < 0x80000000U) {
        shiftReplayWindow(window, diff);
        window->lastDecryptedAuthedSeqNum = sequenceNumber;
    } else if (diff >= 0x80000000U) {
        uint32_t offset = window->lastDecryptedAuthedSeqNum - sequenceNumber;
        if (offset < REPLAY_WINDOW_SIZE) {
            int wordIndex = (int)(offset / 64);
            int bitIndex = (int)(offset % 64);
            window->replayWindow[wordIndex] |= ((uint64_t)1 << bitIndex);
        }
    }
}

static bool ensureCbcCryptor(
    PPLT_CRYPTO_CONTEXT ctx,
    CCOperation op,
    CCOptions options,
    const unsigned char* key,
    int keyLength,
    const unsigned char* iv,
    int ivLength,
    int flags
) {
    if (ctx == NULL || ctx->ctx == NULL || key == NULL || iv == NULL) {
        return false;
    }
    if (ivLength != kCCBlockSizeAES128) {
        return false;
    }
    if (keyLength != kCCKeySizeAES128 && keyLength != kCCKeySizeAES192 && keyLength != kCCKeySizeAES256) {
        return false;
    }

    if (!ctx->initialized || ctx->ctx->cryptor == NULL) {
        CCCryptorRef cryptor = NULL;
        CCCryptorStatus status = CCCryptorCreate(
            op,
            kCCAlgorithmAES,
            options,
            key,
            (size_t)keyLength,
            iv,
            &cryptor
        );
        if (status != kCCSuccess || cryptor == NULL) {
            return false;
        }
        ctx->ctx->cryptor = cryptor;
        ctx->ctx->isEncrypt = (op == kCCEncrypt);
        ctx->ctx->usesPkcs7 = (options & kCCOptionPKCS7Padding) != 0;
        ctx->initialized = true;
        return true;
    }

    if (flags & CIPHER_FLAG_RESET_IV) {
        CCCryptorStatus status = CCCryptorReset(ctx->ctx->cryptor, iv);
        if (status != kCCSuccess) {
            return false;
        }
    }

    return true;
}

PPLT_CRYPTO_CONTEXT PltCreateCryptoContext(unsigned char replayWindowCount) {
    PPLT_CRYPTO_CONTEXT ctx = (PPLT_CRYPTO_CONTEXT)calloc(
        1,
        sizeof(PLT_CRYPTO_CONTEXT) + ((size_t)replayWindowCount * sizeof(REPLAY_WINDOW))
    );
    if (!ctx) {
        return NULL;
    }

    ctx->replayWindowCount = replayWindowCount;
    ctx->ctx = (EVP_CIPHER_CTX*)calloc(1, sizeof(struct evp_cipher_ctx_st));
    if (!ctx->ctx) {
        free(ctx);
        return NULL;
    }

    return ctx;
}

void PltDestroyCryptoContext(PPLT_CRYPTO_CONTEXT ctx) {
    if (!ctx) {
        return;
    }

    if (ctx->ctx) {
        if (ctx->ctx->cryptor) {
            CCCryptorRelease(ctx->ctx->cryptor);
            ctx->ctx->cryptor = NULL;
        }
        free(ctx->ctx);
        ctx->ctx = NULL;
    }

    free(ctx);
}

bool PltEncryptMessage(PPLT_CRYPTO_CONTEXT ctx, int algorithm, int flags,
                       unsigned char* key, int keyLength,
                       unsigned char* iv, int ivLength,
                       unsigned char* tag, int tagLength,
                       unsigned char* inputData, int inputDataLength,
                       unsigned char* outputData, int* outputDataLength) {
    if (ctx == NULL || key == NULL || iv == NULL || outputData == NULL || outputDataLength == NULL) {
        return false;
    }
    if (inputDataLength < 0 || (inputDataLength > 0 && inputData == NULL)) {
        return false;
    }

    if (algorithm == ALGORITHM_AES_GCM) {
        if (tag == NULL || tagLength <= 0) {
            return false;
        }
        bool ok = plyx_apple_aes_gcm_encrypt(
            key, (int32_t)keyLength,
            iv, (int32_t)ivLength,
            inputData, (int32_t)inputDataLength,
            outputData, (int32_t*)outputDataLength,
            tag, (int32_t)tagLength
        );
        if (ok) {
            ctx->initialized = true;
        }
        return ok;
    }

    if (algorithm == ALGORITHM_AES_CBC) {
        if (tag != NULL || tagLength != 0) {
            return false;
        }

        const bool padToBlock = (flags & CIPHER_FLAG_PAD_TO_BLOCK_SIZE) != 0;
        const CCOptions options = padToBlock ? 0 : kCCOptionPKCS7Padding;

        if (!ensureCbcCryptor(ctx, kCCEncrypt, options, key, keyLength, iv, ivLength, flags)) {
            return false;
        }

        if (padToBlock) {
            inputDataLength = addPkcs7PaddingInPlace(inputData, inputDataLength);
        }

        size_t updateOutAvailable = (flags & CIPHER_FLAG_FINISH)
            ? (size_t)ROUND_TO_PKCS7_PADDED_LEN(inputDataLength)
            : (size_t)inputDataLength;
        size_t outLen = 0;

        CCCryptorStatus status = CCCryptorUpdate(
            ctx->ctx->cryptor,
            inputData,
            (size_t)inputDataLength,
            outputData,
            updateOutAvailable,
            &outLen
        );
        if (status != kCCSuccess) {
            return false;
        }

        if (flags & CIPHER_FLAG_FINISH) {
            size_t finalLen = 0;
            size_t totalOutAvailable = (size_t)ROUND_TO_PKCS7_PADDED_LEN(inputDataLength);
            if (outLen > totalOutAvailable) {
                return false;
            }
            status = CCCryptorFinal(
                ctx->ctx->cryptor,
                outputData + outLen,
                totalOutAvailable - outLen,
                &finalLen
            );
            if (status != kCCSuccess) {
                return false;
            }
            outLen += finalLen;
        }

        *outputDataLength = (int)outLen;
        return true;
    }

    return false;
}

bool PltDecryptMessage(PPLT_CRYPTO_CONTEXT ctx, int algorithm, int flags,
                       unsigned char replayWindowIndex,
                       unsigned int sequenceNumber,
                       unsigned char* key, int keyLength,
                       unsigned char* iv, int ivLength,
                       unsigned char* tag, int tagLength,
                       unsigned char* inputData, int inputDataLength,
                       unsigned char* outputData, int* outputDataLength) {
    if (ctx == NULL || key == NULL || iv == NULL || outputData == NULL || outputDataLength == NULL) {
        return false;
    }
    if (inputDataLength < 0 || (inputDataLength > 0 && inputData == NULL)) {
        return false;
    }

    if (isReplayedMessage(ctx, algorithm, flags, replayWindowIndex, sequenceNumber)) {
        return false;
    }

    if (algorithm == ALGORITHM_AES_GCM) {
        if (tag == NULL || tagLength <= 0) {
            return false;
        }

        bool ok = plyx_apple_aes_gcm_decrypt(
            key, (int32_t)keyLength,
            iv, (int32_t)ivLength,
            inputData, (int32_t)inputDataLength,
            tag, (int32_t)tagLength,
            outputData, (int32_t*)outputDataLength
        );
        if (!ok) {
            return false;
        }

        ctx->initialized = true;
        recordSuccessfulAuthenticatedDecryption(ctx, flags, replayWindowIndex, sequenceNumber);
        return true;
    }

    if (algorithm == ALGORITHM_AES_CBC) {
        if (tag != NULL || tagLength != 0) {
            return false;
        }

        if (!ensureCbcCryptor(ctx, kCCDecrypt, kCCOptionPKCS7Padding, key, keyLength, iv, ivLength, flags)) {
            return false;
        }

        size_t outAvailable = (size_t)ROUND_TO_PKCS7_PADDED_LEN(inputDataLength);
        size_t outLen = 0;

        CCCryptorStatus status = CCCryptorUpdate(
            ctx->ctx->cryptor,
            inputData,
            (size_t)inputDataLength,
            outputData,
            outAvailable,
            &outLen
        );
        if (status != kCCSuccess) {
            return false;
        }

        if (flags & CIPHER_FLAG_FINISH) {
            size_t finalLen = 0;
            if (outLen > outAvailable) {
                return false;
            }
            status = CCCryptorFinal(
                ctx->ctx->cryptor,
                outputData + outLen,
                outAvailable - outLen,
                &finalLen
            );
            if (status != kCCSuccess) {
                return false;
            }
            outLen += finalLen;
        }

        *outputDataLength = (int)outLen;
        return true;
    }

    return false;
}

void PltGenerateRandomData(unsigned char* data, int length) {
    if (data == NULL || length <= 0) {
        return;
    }

    (void)SecRandomCopyBytes(kSecRandomDefault, (size_t)length, data);
}
