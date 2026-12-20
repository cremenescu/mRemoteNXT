// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import Security

/// Remembers a file's master password in the login keychain, keyed by its path.
///
/// Not UserDefaults: that is a plist in the user's Library, readable by anything running
/// as them — which would undo the point of setting a master password in the first place.
enum MasterPasswordStore {
    private static let service = "ro.cremenescu.mRemoteNXT.masterPassword"

    static func password(for fileURL: URL) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: fileURL.path,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for fileURL: URL) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: fileURL.path,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(password.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func clear(for fileURL: URL) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: fileURL.path,
        ]
        SecItemDelete(base as CFDictionary)
    }

    /// The file was moved: what is remembered for it goes with it. With nothing remembered,
    /// what a file replaced at the new path left there goes instead.
    static func move(from old: URL, to new: URL) {
        guard let remembered = password(for: old) else {
            clear(for: new)
            return
        }
        save(remembered, for: new)
        clear(for: old)
    }
}
