import BilbyEngines
import Foundation
import Network

struct MaskedKey: Equatable {
    let ending: String

    init(ending: String) {
        self.ending = ending
    }

    init(key: String) {
        ending = Self.ending(of: key)
    }

    static func ending(of key: String) -> String {
        String(key.suffix(4))
    }

    var shown: String { "•••• \(ending)" }
    var spoken: String { localized("key ending in \(ending)") }
    var spokenEnding: String { localized("ending in \(ending)") }
}

struct AudioRoute: Equatable {
    enum Destination: Equatable {
        case thisMac
        case network
        case secure
        case open
    }

    enum Key: Equatable {
        case used(MaskedKey)
        case missing
        case none
    }

    let host: String
    let destination: Destination
    let key: Key

    init(account: Account, keyEnding: String?, needsKey: Bool) {
        host = account.host
        destination = Self.destination(of: account.baseURL)
        key =
            if let keyEnding, EngineClient.mayCarryKey(account.baseURL) {
                .used(MaskedKey(ending: keyEnding))
            } else {
                needsKey ? .missing : .none
            }
    }

    var sentence: String {
        switch key {
        case .used(let key): withKey(key.shown)
        case .missing: localized("Your audio goes to \(host) over HTTPS, without a key: this service needs one.")
        case .none: withoutKey
        }
    }

    var spoken: String {
        guard case .used(let key) = key else { return sentence }
        return withKey(key.spokenEnding)
    }

    private func withKey(_ key: String) -> String {
        switch destination {
        case .thisMac: localized("Your audio stays on this Mac (\(host)), with the key \(key).")
        case .network, .secure, .open: localized("Your audio goes to \(host) over HTTPS, with the key \(key).")
        }
    }

    private var withoutKey: String {
        switch destination {
        case .thisMac: localized("Your audio stays on this Mac (\(host)), without a key.")
        case .network: localized("Your audio goes to \(host), on your network, without a key.")
        case .secure: localized("Your audio goes to \(host) over HTTPS, without a key.")
        case .open: localized("Your audio goes to \(host), without a key.")
        }
    }

    static func place(of account: Account) -> String {
        let host = account.host
        return switch destination(of: account.baseURL) {
        case .thisMac: localized("\(host), on this Mac")
        case .network: localized("\(host), on your network")
        case .secure: localized("\(host) over HTTPS")
        case .open: host
        }
    }

    static func destination(of url: URL) -> Destination {
        let host = url.host()?.lowercased() ?? ""
        if ["localhost", "127.0.0.1", "::1"].contains(host) { return .thisMac }
        if url.scheme?.lowercased() == "https" { return .secure }
        return isOnLocalNetwork(host) ? .network : .open
    }

    private static func isOnLocalNetwork(_ host: String) -> Bool {
        if host.contains(":") {
            guard let address = IPv6Address(host) else { return false }
            return address.isLinkLocal || address.isUniqueLocal
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = labels.compactMap { UInt8($0) }
        if labels.count == 4, octets.count == 4 {
            switch (octets[0], octets[1]) {
            case (10, _), (192, 168), (172, 16...31), (169, 254): return true
            default: return false
            }
        }
        return host.hasSuffix(".local") || (labels.count == 1 && !host.isEmpty)
    }
}
