import CryptoKit
import Foundation
import Security

/// the phone's signing key. it is created in the secure enclave, so the private
/// key can't be read or copied off this device; the mac only ever sees the public key.
struct DeviceKey {
    private enum Backing {
        case enclave(SecureEnclave.P256.Signing.PrivateKey)
        case software(P256.Signing.PrivateKey)   // simulator only
    }
    private let backing: Backing

    private static let account = "device-key"
    private static let service = "gd.leo.multi-platform-broadcast"

    static func loadOrCreate() throws -> DeviceKey {
        if let stored = Keychain.read(service: service, account: account) {
            if SecureEnclave.isAvailable {
                return DeviceKey(backing: .enclave(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: stored)))
            }
            return DeviceKey(backing: .software(try P256.Signing.PrivateKey(rawRepresentation: stored)))
        }
        if SecureEnclave.isAvailable {
            let key = try SecureEnclave.P256.Signing.PrivateKey()
            try Keychain.write(key.dataRepresentation, service: service, account: account)
            return DeviceKey(backing: .enclave(key))
        }
        let key = P256.Signing.PrivateKey()
        try Keychain.write(key.rawRepresentation, service: service, account: account)
        return DeviceKey(backing: .software(key))
    }

    static func delete() { Keychain.delete(service: service, account: account) }

    var publicKeyBase64: String {
        switch backing {
        case .enclave(let k): return k.publicKey.derRepresentation.base64EncodedString()
        case .software(let k): return k.publicKey.derRepresentation.base64EncodedString()
        }
    }

    func sign(_ message: String) throws -> String {
        let data = Data(message.utf8)
        switch backing {
        case .enclave(let k): return try k.signature(for: data).derRepresentation.base64EncodedString()
        case .software(let k): return try k.signature(for: data).derRepresentation.base64EncodedString()
        }
    }
}

enum Keychain {
    static func read(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var out: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func write(_ data: Data, service: String, account: String) throws {
        delete(service: service, account: account)
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else { throw APIError.message("Couldn't save the key (keychain \(status))") }
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
