import CryptoKit
import Foundation
import Security

// One counterpart per role for this two-Mac app. The public lookup ID is a
// hint only: the TLS handshake must still prove possession of the full key.
struct RememberedPair {
    let secret: Data
    var id: String {
        SHA256.hash(data: secret).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    init() {
        secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    init?(secret: Data) {
        guard secret.count == 32 else { return nil }
        self.secret = secret
    }
}

enum PairingRole: String { case sharing, viewing }

protocol PairingStore {
    func load(_ role: PairingRole) throws -> RememberedPair?
    func save(_ pair: RememberedPair, for role: PairingRole) throws
    func forget(_ role: PairingRole) throws
}

// Use the macOS login keychain, with no iCloud synchronization. Never put the
// code or the long-term credential in preferences, Bonjour or application logs.
struct KeychainPairingStore: PairingStore {
    let service: String

    init(service: String = "com.dejanmancic.ScreenBridge.pairing.v1") {
        self.service = service
    }

    private func query(_ role: PairingRole) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: role.rawValue,
         kSecAttrSynchronizable as String: false]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    func load(_ role: PairingRole) throws -> RememberedPair? {
        var request = query(role)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let bytes = value as? Data, let pair = RememberedPair(secret: bytes) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
        }
        return pair
    }

    func save(_ pair: RememberedPair, for role: PairingRole) throws {
        var item = query(role)
        item[kSecAttrLabel as String] = "ScreenBridge – " + role.rawValue
        item[kSecValueData as String] = pair.secret
        // Never silently replace an existing trust relationship.
        try check(SecItemAdd(item as CFDictionary, nil))
    }

    func forget(_ role: PairingRole) throws {
        let status = SecItemDelete(query(role) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}

enum RememberState: Equatable {
    case idle, waitingForApproval, askingApproval, saving, saved, declined, failed
}
