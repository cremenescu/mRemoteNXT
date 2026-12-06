// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import CryptoKit
import CommonCrypto

/// Reimplementation of mRemoteNG's encryption scheme
/// (EncryptionEngine="AES", BlockCipherMode="GCM").
/// Blob layout (after base64-decode): [salt 16B][nonce 16B][ciphertext ...][tag 16B].
/// Key: PBKDF2-HMAC-SHA1(password, salt, iterations) -> 32B. AAD = salt.
/// The scheme of mRemoteNG 1.75 and older is only read, at the end of this file.
public enum MRNGCrypto {
    /// Default passphrase used by mRemoteNG when the user has not set a custom one.
    public static let defaultPassword = "mR3m"

    /// The iteration counts keys are derived with. mRemoteNG saves from 1,000 to 50,000
    /// (Tools › Options › Security) and reads a file's count without checking it. Below 1,000
    /// a file is only weaker; above 50,000 every open and every password read slows down (two
    /// billion held the app for minutes), and 0, a negative count or one above UInt32.max
    /// stopped it.
    public static let kdfIterationsRange = 1...50_000

    /// PBKDF2-HMAC-SHA1. Nil when `iterations` is outside `kdfIterationsRange` or CommonCrypto
    /// refuses the derivation: a count read from a file can make it fail, never stop the app.
    public static func pbkdf2SHA1(password: String, salt: Data, iterations: Int, keyLength: Int) -> Data? {
        guard kdfIterationsRange.contains(iterations) else { return nil }
        var derived = Data(count: keyLength)
        let pwBytes = Array(password.utf8)
        let saltBytes = [UInt8](salt)
        let status = derived.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) -> Int32 in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                pwBytes.map { Int8(bitPattern: $0) }, pwBytes.count,
                saltBytes, saltBytes.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                UInt32(iterations),
                out.bindMemory(to: UInt8.self).baseAddress, keyLength)
        }
        return status == kCCSuccess ? derived : nil
    }

    /// Decrypt a base64-encoded encrypted field. Returns nil if the password is
    /// wrong (GCM tag mismatch), the blob is malformed or `iterations` is outside
    /// `kdfIterationsRange`.
    public static func decrypt(base64: String, password: String, iterations: Int) -> String? {
        guard let blob = Data(base64Encoded: base64), blob.count > 16 + 16 + 16 else { return nil }
        let salt = blob.prefix(16)
        let nonce = blob.subdata(in: 16..<32)
        let body = blob.subdata(in: 32..<blob.count)
        let tag = body.suffix(16)
        let ciphertext = body.prefix(body.count - 16)

        guard let key = pbkdf2SHA1(password: password, salt: Data(salt), iterations: iterations,
                                   keyLength: 32) else { return nil }
        do {
            let gcmNonce = try AES.GCM.Nonce(data: nonce)
            let box = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
            let plain = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data(salt))
            return String(data: plain, encoding: .utf8)
        } catch {
            return nil
        }
    }

    /// Marker plaintexts mRemoteNG seals into the root `Protected` attribute. It writes
    /// "ThisIsProtected" when a custom master password is set and "ThisIsNotProtected"
    /// when the file still uses the default one (XmlRootNodeSerializer.cs), so writing the
    /// wrong one produces a file mRemoteNG no longer treats correctly.
    public static let protectedMarker = "ThisIsProtected"
    public static let unprotectedMarker = "ThisIsNotProtected"

    /// Build the root `Protected` blob for a master password, picking the marker the same
    /// way mRemoteNG does. Nil if the encryption itself failed; see `encrypt`.
    public static func makeProtected(password: String, iterations: Int) -> String? {
        let marker = password == defaultPassword ? unprotectedMarker : protectedMarker
        return encrypt(plaintext: marker, password: password, iterations: iterations)
    }

    /// Checks whether a password successfully decrypts the root `Protected` attribute.
    public static func passwordIsCorrect(protectedBase64: String, password: String, iterations: Int) -> Bool {
        return decrypt(base64: protectedBase64, password: password, iterations: iterations) != nil
    }

    /// Encrypt a string in the mRemoteNG format (read back by mRemoteNG itself):
    /// [salt 16B][nonce 16B][ciphertext][tag 16B] -> base64. AAD = salt.
    ///
    /// Nil when `iterations` is outside `kdfIterationsRange`. With fixed-size salt, nonce and
    /// key there is no input that makes CryptoKit throw here, so that part is a formality —
    /// but the alternative, returning "", is indistinguishable from "no password" and callers
    /// would happily store that over a real one. A password is not something to lose quietly.
    public static func encrypt(plaintext: String, password: String, iterations: Int) -> String? {
        let salt = randomBytes(16)
        let nonce = randomBytes(16)
        guard let key = pbkdf2SHA1(password: password, salt: salt, iterations: iterations,
                                   keyLength: 32) else { return nil }
        do {
            let gcmNonce = try AES.GCM.Nonce(data: nonce)
            let sealed = try AES.GCM.seal(Data(plaintext.utf8), using: SymmetricKey(data: key),
                                          nonce: gcmNonce, authenticating: salt)
            var out = Data()
            out.append(salt)
            out.append(nonce)
            out.append(sealed.ciphertext)
            out.append(sealed.tag)
            return out.base64EncodedString()
        } catch {
            return nil
        }
    }

    private static func randomBytes(_ count: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: UInt8.min...UInt8.max, using: &g) })
    }

    // MARK: - mRemoteNG 1.75 and older (ConfVersion below 2.6)

    /// Decrypt a value written by mRemoteNG 1.75 or older (its LegacyRijndaelCryptographyProvider):
    /// AES-128-CBC with PKCS7 padding, the key the MD5 of the password's UTF-8 bytes, and the
    /// blob [IV 16B][ciphertext] in base64. Only ever read: what is saved is always the
    /// AES-GCM scheme above, as mRemoteNG itself does since 1.76.
    ///
    /// Nil when the blob is malformed or does not decrypt. A wrong password nearly always
    /// fails on the padding, but about one time in 256 the padding comes out valid and the
    /// result is garbage, so whether a password is the right one is for
    /// `legacyPasswordIsCorrect` to say, which compares the whole marker.
    public static func legacyDecrypt(base64: String, password: String) -> String? {
        // .NET's Convert.FromBase64String skips whitespace, and so does this.
        guard let blob = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              blob.count >= 32, blob.count % 16 == 0 else { return nil }
        let key = Data(Insecure.MD5.hash(data: Data(password.utf8)))
        let iv = Data(blob.prefix(16))
        let body = Data(blob.dropFirst(16))
        var out = Data(count: body.count + kCCBlockSizeAES128)
        let capacity = out.count
        var moved = 0
        let status = out.withUnsafeMutableBytes { outBuf in
            body.withUnsafeBytes { inBuf in
                iv.withUnsafeBytes { ivBuf in
                    key.withUnsafeBytes { keyBuf in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                keyBuf.baseAddress, key.count, ivBuf.baseAddress,
                                inBuf.baseAddress, body.count,
                                outBuf.baseAddress, capacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess, var text = String(data: out.prefix(moved), encoding: .utf8) else {
            return nil
        }
        // mRemoteNG reads the plaintext through a StreamReader that drops a byte order mark.
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    /// Whether `password` is the master password of a file saved by mRemoteNG 1.75 or older,
    /// checked against its root `Protected` value: one of the two markers has to come back whole.
    public static func legacyPasswordIsCorrect(protectedBase64: String, password: String) -> Bool {
        let marker = legacyDecrypt(base64: protectedBase64, password: password)
        return marker == protectedMarker || marker == unprotectedMarker
    }
}
