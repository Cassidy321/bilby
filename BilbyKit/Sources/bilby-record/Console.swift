import Foundation

enum Console {
    static func line(_ text: String) {
        FileHandle.standardOutput.write(Data("\(text)\n".utf8))
    }

    static func error(_ text: String) {
        FileHandle.standardError.write(Data("\(text)\n".utf8))
    }

    static func decibels(_ level: Float?) -> String {
        guard let level, level > 0 else { return "-inf dBFS" }
        return String(format: "%.1f dBFS", 20 * log10(level))
    }
}
