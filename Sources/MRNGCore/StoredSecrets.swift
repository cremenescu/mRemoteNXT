// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// The secrets a document keeps encrypted under its master password, and moving them from one
/// key or scheme to another: a new master password, or a file from mRemoteNG 1.75 or older.
extension ConfCons {
    /// The node attributes mRemoteNG keeps encrypted: the four its XmlConnectionsDeserializer
    /// decrypts. Anything that re-encrypts the document has to take all of them, or the ones
    /// left behind stay under a key the file no longer uses.
    public static let encryptedAttributes = ["Password", "RDGatewayPassword", "VNCProxyPassword",
                                             "RDGatewayAccessToken"]

    /// Written by mRemoteNG 1.75 or older: ConfVersion below 2.6, or none at all, which
    /// mRemoteNG reads as 0. Its secrets and its `Protected` value are in the legacy scheme.
    public var usesLegacyEncryption: Bool {
        let v = confVersion.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { return true }
        guard let number = Double(v.replacingOccurrences(of: ",", with: ".")) else { return false }
        return number < 2.6
    }

    /// Whether `candidate` opens the root `Protected` value, in whichever scheme the file is.
    public func acceptsMasterPassword(_ candidate: String) -> Bool {
        usesLegacyEncryption
            ? MRNGCrypto.legacyPasswordIsCorrect(protectedBase64: protected, password: candidate)
            : MRNGCrypto.passwordIsCorrect(protectedBase64: protected, password: candidate,
                                           iterations: kdfIterations)
    }

    /// One stored secret, sealed again; see `resealSecrets`.
    public struct ResealedSecret {
        public let node: MRNGNode
        public let attribute: String
        public let sealed: String
    }

    /// What `resealSecrets` worked out, not yet applied to any node.
    public struct ResealPlan {
        public var resealed: [ResealedSecret] = []
        /// The secrets `open` could not read.
        public var unreadable: [(node: MRNGNode, attribute: String)] = []

        /// Writes the new values into the nodes.
        public func apply() {
            for item in resealed { item.node.attributes[item.attribute] = item.sealed }
        }
    }

    /// Every stored secret in the document, read with `open` and sealed again under
    /// `newPassword` in the AES-GCM scheme. Nothing is changed here: the caller applies the
    /// plan, or drops it. Nil when encrypting failed.
    public func resealSecrets(open: (String) -> String?, newPassword: String, iterations: Int) -> ResealPlan? {
        var plan = ResealPlan()
        for node in allNodes() {
            for key in Self.encryptedAttributes {
                guard let enc = node.attributes[key], !enc.isEmpty else { continue }
                guard let plain = open(enc) else {
                    plan.unreadable.append((node, key))
                    continue
                }
                guard let sealed = MRNGCrypto.encrypt(plaintext: plain, password: newPassword,
                                                      iterations: iterations) else { return nil }
                plan.resealed.append(ResealedSecret(node: node, attribute: key, sealed: sealed))
            }
        }
        return plan
    }

    /// Moves a document saved by mRemoteNG 1.75 or older, opened with its master password
    /// `password`, to the scheme mRemoteNG has written since 1.76: every secret and the
    /// `Protected` value sealed with AES-GCM, ConfVersion 2.6. That is what mRemoteNG itself
    /// does with such a file when it saves it, and nothing here writes the old scheme.
    ///
    /// Returns the secrets that did not decrypt, which are left empty: kept as they were they
    /// would be legacy blobs in an AES-GCM file, and mRemoteNG, failing to decrypt one, stops
    /// reading the rest of that connection's settings. Nil, with nothing changed, when
    /// encrypting failed.
    public mutating func upgradeLegacyEncryption(password: String) -> [(node: MRNGNode, attribute: String)]? {
        let iterations = 1000
        let open: (String) -> String? = { enc in
            // mRemoteNG 1.75 stored a value that is only whitespace as it was, unencrypted.
            if enc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return enc }
            return MRNGCrypto.legacyDecrypt(base64: enc, password: password)
        }
        guard let plan = resealSecrets(open: open, newPassword: password, iterations: iterations),
              let protectedBlob = MRNGCrypto.makeProtected(password: password, iterations: iterations)
        else { return nil }
        plan.apply()
        for item in plan.unreadable { item.node.attributes[item.attribute] = "" }
        encryptionEngine = "AES"
        blockCipherMode = "GCM"
        kdfIterations = iterations
        protected = protectedBlob
        confVersion = "2.6"
        return plan.unreadable
    }
}
