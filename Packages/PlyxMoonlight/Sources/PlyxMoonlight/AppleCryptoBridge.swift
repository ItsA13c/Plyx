import CryptoKit
import Foundation

public enum AppleCryptoBridge {
    public static func encryptAESGCM(
        key: Data,
        iv: Data,
        plaintext: Data,
        tagLength: Int = 16
    ) -> (ciphertext: Data, tag: Data)? {
        guard !key.isEmpty, !iv.isEmpty, tagLength > 0 else {
            return nil
        }

        do {
            let symmetricKey = SymmetricKey(data: key)
            let nonce = try AES.GCM.Nonce(data: iv)
            let sealedBox = try AES.GCM.seal(plaintext, using: symmetricKey, nonce: nonce)
            let tag = sealedBox.tag
            guard tag.count >= tagLength else {
                return nil
            }
            return (Data(sealedBox.ciphertext), Data(tag.prefix(tagLength)))
        } catch {
            return nil
        }
    }

    public static func decryptAESGCM(
        key: Data,
        iv: Data,
        ciphertext: Data,
        tag: Data
    ) -> Data? {
        guard !key.isEmpty, !iv.isEmpty, !tag.isEmpty else {
            return nil
        }

        do {
            let symmetricKey = SymmetricKey(data: key)
            let nonce = try AES.GCM.Nonce(data: iv)
            let sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plaintext = try AES.GCM.open(sealedBox, using: symmetricKey)
            return Data(plaintext)
        } catch {
            return nil
        }
    }
}

@_cdecl("plyx_apple_aes_gcm_encrypt")
public func plyx_apple_aes_gcm_encrypt(
    _ keyPtr: UnsafePointer<UInt8>?,
    _ keyLength: Int32,
    _ ivPtr: UnsafePointer<UInt8>?,
    _ ivLength: Int32,
    _ inputPtr: UnsafePointer<UInt8>?,
    _ inputLength: Int32,
    _ outputPtr: UnsafeMutablePointer<UInt8>?,
    _ outputLengthPtr: UnsafeMutablePointer<Int32>?,
    _ tagPtr: UnsafeMutablePointer<UInt8>?,
    _ tagLength: Int32
) -> Bool {
    guard
        let keyPtr, keyLength > 0,
        let ivPtr, ivLength > 0,
        inputLength >= 0,
        let outputPtr,
        let outputLengthPtr,
        let tagPtr, tagLength > 0
    else {
        return false
    }

    if inputLength > 0 && inputPtr == nil {
        return false
    }

    let keyData = Data(bytes: keyPtr, count: Int(keyLength))
    let ivData = Data(bytes: ivPtr, count: Int(ivLength))
    let plaintext = inputLength > 0
        ? Data(bytes: inputPtr!, count: Int(inputLength))
        : Data()

    guard let result = AppleCryptoBridge.encryptAESGCM(
        key: keyData,
        iv: ivData,
        plaintext: plaintext,
        tagLength: Int(tagLength)
    ) else {
        return false
    }

    if !result.ciphertext.isEmpty {
        result.ciphertext.copyBytes(to: outputPtr, count: result.ciphertext.count)
    }
    result.tag.copyBytes(to: tagPtr, count: Int(tagLength))
    outputLengthPtr.pointee = Int32(result.ciphertext.count)
    return true
}

@_cdecl("plyx_apple_aes_gcm_decrypt")
public func plyx_apple_aes_gcm_decrypt(
    _ keyPtr: UnsafePointer<UInt8>?,
    _ keyLength: Int32,
    _ ivPtr: UnsafePointer<UInt8>?,
    _ ivLength: Int32,
    _ inputPtr: UnsafePointer<UInt8>?,
    _ inputLength: Int32,
    _ tagPtr: UnsafePointer<UInt8>?,
    _ tagLength: Int32,
    _ outputPtr: UnsafeMutablePointer<UInt8>?,
    _ outputLengthPtr: UnsafeMutablePointer<Int32>?
) -> Bool {
    guard
        let keyPtr, keyLength > 0,
        let ivPtr, ivLength > 0,
        inputLength >= 0,
        let tagPtr, tagLength > 0,
        let outputPtr,
        let outputLengthPtr
    else {
        return false
    }

    if inputLength > 0 && inputPtr == nil {
        return false
    }

    let keyData = Data(bytes: keyPtr, count: Int(keyLength))
    let ivData = Data(bytes: ivPtr, count: Int(ivLength))
    let ciphertext = inputLength > 0
        ? Data(bytes: inputPtr!, count: Int(inputLength))
        : Data()
    let tagData = Data(bytes: tagPtr, count: Int(tagLength))

    guard let plaintext = AppleCryptoBridge.decryptAESGCM(
        key: keyData,
        iv: ivData,
        ciphertext: ciphertext,
        tag: tagData
    ) else {
        return false
    }

    if !plaintext.isEmpty {
        plaintext.copyBytes(to: outputPtr, count: plaintext.count)
    }
    outputLengthPtr.pointee = Int32(plaintext.count)
    return true
}
