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

    var symbol: String? {
        switch self {
        case .untested, .testing: nil
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failure: "exclamationmark.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .untested, .testing: Color(.text3)
        case .ok: Color(.statusOk)
        case .warning: Color(.saffron)
        case .failure: Color(.dangerInk)
        }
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

    var summary: Text {
        switch self {
        case .untested: Text("Not tested yet", bundle: .module)
        case .testing: Text("Testing…", bundle: .module)
        case .ok: Text("Responds", bundle: .module)
        case .warning, .failure: shortText ?? Text(verbatim: "")
        }
    }

    var shortText: Text? {
        switch self {
        case .testing: Text("Testing…", bundle: .module)
        case .warning: Text("No times", bundle: .module)
        case .failure(let result):
            if case .failed(let failure, let status) = result.outcome {
                Self.short(failure, status: status)
            } else {
                nil
            }
        case .untested, .ok: nil
        }
    }

    private static func describe(_ result: EngineTestResult) -> Text {
        let host = result.host
        switch result.outcome {
        case .answered(timing: .none, _):
            return Text("Responds, but without times: the transcript won't follow the audio", bundle: .module)
        case .answered(let timing, let speakers):
            switch (timing, speakers) {
            case (.word, true):
                return Text("Responds · times per passage and per word · separate voices", bundle: .module)
            case (.word, false):
                return Text("Responds · times per passage and per word · doesn't separate voices", bundle: .module)
            case (_, true):
                return Text("Responds · times per passage · separate voices", bundle: .module)
            case (_, false):
                return Text("Responds · times per passage · doesn't separate voices", bundle: .module)
            }
        case .failed(let failure, let status):
            let code = status.map { " (\($0))" } ?? ""
            switch failure {
            case .unauthorized: return Text("Key refused by \(host)\(code)", bundle: .module)
            case .offline: return Text("\(host) isn't responding", bundle: .module)
            case .server: return Text("Server error at \(host)\(code)", bundle: .module)
            case .rateLimited: return Text("Too many requests to \(host)\(code), try again shortly", bundle: .module)
            case .tooLarge: return Text("\(host) refuses the upload size\(code)", bundle: .module)
            case .rejected:
                return status == nil
                    ? Text("Bilby refused the connection to \(host): it isn't secure", bundle: .module)
                    : Text("\(host) refused the request\(code)", bundle: .module)
            case .unreadable: return Text("\(host) answered in an unknown format", bundle: .module)
            case .local: return Text("Bilby couldn't prepare the test", bundle: .module)
            }
        }
    }

    private static func short(_ failure: TranscriptionFailure, status: Int?) -> Text {
        let code = status.map { " (\($0))" } ?? ""
        return switch failure {
        case .unauthorized: Text("Key refused\(code)", bundle: .module)
        case .offline: Text("Not responding", bundle: .module)
        case .server: Text("Server error\(code)", bundle: .module)
        case .rateLimited: Text("Too many requests\(code)", bundle: .module)
        case .tooLarge: Text("Upload too large\(code)", bundle: .module)
        case .rejected: Text("Request refused\(code)", bundle: .module)
        case .unreadable: Text("Unknown answer", bundle: .module)
        case .local: Text("Test failed", bundle: .module)
        }
    }
}

extension EnginesModel {
    func status(of engine: Engine) -> EngineStatus {
        EngineStatus(
            testing: testing.contains(engine.id), result: tests[engine.id], host: account(for: engine)?.host ?? "")
    }
}

struct StatusSymbol: View {
    let status: EngineStatus
    var plain = false

    var body: some View {
        if let symbol = status.symbol {
            if plain {
                Image(systemName: symbol)
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
            } else if case .warning = status {
                Image(systemName: symbol)
                    .symbolRenderingMode(.multicolor)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: symbol)
                    .foregroundStyle(status.tint)
                    .accessibilityHidden(true)
            }
        }
    }
}
