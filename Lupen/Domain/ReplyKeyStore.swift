//
//  ReplyKeyStore.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import CryptoKit
import Foundation
import Security

/// Keeps the private half of the key that messages to a session are signed with.
struct ReplyKeyStore: Sendable {

    struct Failure: LocalizedError, Equatable {
        let status: OSStatus

        var errorDescription: String? {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            return "The Keychain didn’t give Lupen its key: \(reason)"
        }
    }

    var save: @Sendable (P256.Signing.PrivateKey) throws -> Void
    var load: @Sendable (P256.Signing.PublicKey) throws -> P256.Signing.PrivateKey
    var delete: @Sendable (P256.Signing.PublicKey) -> Void

    /// The login keychain, where an item opens only for the app that made it.
    /// That is what keeps other programs, a Claude session among them, from
    /// writing messages in the user's name.
    ///
    /// Each key is an item of its own: one made by a differently signed build
    /// can be neither read nor deleted, and must not be in the way.
    static let keychain = ReplyKeyStore(
        save: { key in
            var item = query(key.publicKey)
            item[kSecAttrLabel] = "Lupen replies"
            item[kSecValueData] = key.rawRepresentation
            let status = SecItemAdd(item as CFDictionary, nil)
            guard status == errSecSuccess else { throw Failure(status: status) }
        },
        load: { publicKey in
            var item = query(publicKey)
            item[kSecReturnData] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(item as CFDictionary, &result)
            guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
            let key = try P256.Signing.PrivateKey(rawRepresentation: data)
            // Any program may overwrite an item it cannot read.
            guard key.publicKey.rawRepresentation == publicKey.rawRepresentation else {
                throw Failure(status: errSecItemNotFound)
            }
            return key
        },
        delete: { publicKey in
            SecItemDelete(query(publicKey) as CFDictionary)
        }
    )

    private static func query(_ publicKey: P256.Signing.PublicKey) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.momoraul.lupen.replies",
            kSecAttrAccount: publicKey.rawRepresentation.base64EncodedString(),
        ]
    }
}
