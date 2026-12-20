import Foundation

public struct UpdateFailure: Equatable, Sendable {
    enum SparkleCode: Int {
        case runningFromDiskImage = 1003
        case runningTranslocated = 1005
        case signature = 3001
        case validation = 3002
    }

    public let problem: UpdateProblem
    public let checkProblem: CheckProblem

    public init(_ error: any Error, sparkleDomain: String, feedHost: String) {
        let chain = Self.chain(error as NSError)
        let sparkle = Set(chain.filter { $0.domain == sparkleDomain }.compactMap { SparkleCode(rawValue: $0.code) })
        if !sparkle.isDisjoint(with: [.runningFromDiskImage, .runningTranslocated]) {
            problem = .connection
            checkProblem = .diskImage
        } else if !sparkle.isDisjoint(with: [.signature, .validation]) {
            problem = .signature
            checkProblem = .server(host: feedHost, code: nil)
        } else if chain.contains(where: Self.isOffline) {
            problem = .connection
            checkProblem = .offline
        } else {
            problem = .connection
            checkProblem = .server(host: feedHost, code: chain.lazy.compactMap(Self.statusCode).first)
        }
    }

    private static func chain(_ error: NSError) -> [NSError] {
        var errors = [error]
        while errors.count < 8, let next = errors[errors.count - 1].userInfo[NSUnderlyingErrorKey] as? NSError {
            errors.append(next)
        }
        return errors
    }

    private static func isOffline(_ error: NSError) -> Bool {
        let offline: [URLError.Code] = [
            .notConnectedToInternet, .networkConnectionLost, .internationalRoamingOff, .dataNotAllowed,
        ]
        return error.domain == NSURLErrorDomain && offline.map(\.rawValue).contains(error.code)
    }

    private static func statusCode(_ error: NSError) -> Int? {
        let text = error.localizedDescription
        guard let match = text.firstMatch(of: /\((\d{3})\)\s*$/), let code = Int(match.1), (400..<600).contains(code)
        else { return nil }
        return code
    }
}
