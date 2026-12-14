import BilbyCore
import BilbyEngines
import SwiftUI

enum EngineStatus: Equatable {
    case untested
    case testing(host: String)
    case ok(EngineTestResult)
    case warning(EngineTestResult)
    case failure(EngineTestResult)

    init(testing: Bool, result: EngineTestResult?, host: String) {
        if testing {
            self = .testing(host: host)
            return
        }
        guard let result else {
            self = .untested
            return
        }
        switch result.outcome {
        case .answered(timing: .none, _): self = .warning(result)
        case .answered: self = .ok(result)
        case .failed: self = .failure(result)
        }
    }

    var badge: StatusBadge? {
        switch self {
        case .untested, .ok: nil
        case .testing: .testing
        case .warning: .warning
        case .failure: .failure
        }
    }

    var isTesting: Bool { badge == .testing }

    var isKeyRefused: Bool {
        guard case .failure(let result) = self, case .failed(.unauthorized, _) = result.outcome else { return false }
        return true
    }

    var date: Date? {
        switch self {
        case .ok(let result), .warning(let result), .failure(let result): result.date
        case .untested, .testing: nil
        }
    }

    var text: Text {
        switch self {
        case .untested:
            Text("Not tested yet", bundle: .module)
        case .testing:
            Text("Testing…", bundle: .module)
        case .ok(let result), .warning(let result), .failure(let result):
            Self.describe(result)
        }
    }

    var summary: String {
        switch self {
        case .untested: localized("Not tested yet")
        case .testing: localized("Testing…")
        case .ok: localized("Ready")
        case .warning: localized("Ready, no timing")
        case .failure: problem ?? ""
        }
    }

    var problem: String? {
        switch self {
        case .untested, .ok: nil
        case .testing: localized("Testing…")
        case .warning: localized("No timing")
        case .failure(let result):
            if case .failed(let failure, _) = result.outcome { Self.short(failure) } else { nil }
        }
    }

    private static func describe(_ result: EngineTestResult) -> Text {
        let host = result.host
        switch result.outcome {
        case .answered(timing: .none, _):
            return Text("Ready, but without timing: the transcript won’t follow the audio", bundle: .module)
        case .answered(let timing, let speakers):
            switch (timing, speakers) {
            case (.word, true):
                return Text("Ready · timing per passage and per word · separate voices", bundle: .module)
            case (.word, false):
                return Text("Ready · timing per passage and per word · doesn’t separate voices", bundle: .module)
            case (_, true):
                return Text("Ready · timing per passage · separate voices", bundle: .module)
            case (_, false):
                return Text("Ready · timing per passage · doesn’t separate voices", bundle: .module)
            }
        case .failed(let failure, let status):
            let code = status.map { " (\($0))" } ?? ""
            switch failure {
            case .unauthorized:
                guard let status else { return Text("Key refused by \(host)", bundle: .module) }
                return Text("Key refused by \(host) (error \(String(status)))", bundle: .module)
            case .offline: return Text("\(host) isn’t responding", bundle: .module)
            case .timedOut: return Text("\(host) didn’t answer in time", bundle: .module)
            case .server: return Text("Server error at \(host)\(code)", bundle: .module)
            case .rateLimited: return Text("Too many requests to \(host)\(code), try again shortly", bundle: .module)
            case .tooLarge: return Text("\(host) refuses the upload size\(code)", bundle: .module)
            case .rejected:
                return status == nil
                    ? Text("Bilby refused the connection to \(host): it isn’t secure", bundle: .module)
                    : Text("\(host) refused the request\(code)", bundle: .module)
            case .unreadable: return Text("\(host) answered in an unknown format", bundle: .module)
            case .local, .audioUnreadable, .alreadyRunning:
                return Text("Bilby couldn’t prepare the test", bundle: .module)
            }
        }
    }

    private static func short(_ failure: TranscriptionFailure) -> String {
        switch failure {
        case .unauthorized: localized("Key refused")
        case .offline: localized("Not responding")
        case .timedOut: localized("No answer")
        case .server: localized("Server error")
        case .rateLimited: localized("Too many requests")
        case .tooLarge: localized("Upload too large")
        case .rejected: localized("Request refused")
        case .unreadable: localized("Unknown answer")
        case .local, .audioUnreadable, .alreadyRunning: localized("Test failed")
        }
    }
}

extension EnginesModel {
    func status(of engine: Engine) -> EngineStatus {
        EngineStatus(
            testing: testing.contains(engine.id), result: tests[engine.id], host: account(for: engine)?.host ?? "")
    }
}

enum StatusBadge {
    case testing
    case warning
    case failure
}

struct StatusIcon: View {
    let badge: StatusBadge

    var body: some View {
        Group {
            switch badge {
            case .testing:
                Spinner()
            case .warning:
                Image(systemName: "exclamationmark.triangle.fill")
                    .icon(IconSize.small)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color(.onAccent), Color(.warnInk))
            case .failure:
                Image(systemName: "exclamationmark.circle.fill")
                    .icon(IconSize.small)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color(.onStop), Color(.dangerInk))
            }
        }
        .accessibilityHidden(true)
    }
}
