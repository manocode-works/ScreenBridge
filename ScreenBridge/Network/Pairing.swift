import Foundation
import Network
import Security

enum Pairing {
    static let alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    static func makeCode() -> String {
        (0..<4).map { _ in String((0..<4).map { _ in alphabet.randomElement()! }) }
            .joined(separator: "-")
    }

    static func normalize(_ code: String) -> String {
        code.uppercased().filter { !$0.isWhitespace && $0 != "-" }
    }

    static func valid(_ code: String) -> Bool {
        let key = normalize(code)
        return key.count == 16 && key.allSatisfy { alphabet.contains($0) }
    }

    static func parameters(code: String) -> NWParameters {
        parameters(secret: Data(normalize(code).utf8), identity: "ScreenBridge-v3")
    }

    static func parameters(pair: RememberedPair) -> NWParameters {
        parameters(secret: pair.secret, identity: "ScreenBridge-remembered-v1")
    }

    private static func parameters(secret: Data, identity label: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let key = secret.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(label.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let suite = UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: suite)!)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 8
        tcp.keepaliveInterval = 3
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }
}
