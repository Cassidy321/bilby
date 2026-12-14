import Darwin
import Foundation

enum Responsibility {
    private typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

    private static let marker = "BILBY_RECORD_RESPONSIBLE"

    static func takeIt() {
        let environment = ProcessInfo.processInfo.environment
        guard environment[marker] == nil else { return }
        relaunch(with: environment)
        Console.error(
            "bilby-record: macOS will ask for the app that launched bilby-record, not for bilby-record itself")
    }

    private static func relaunch(with environment: [String: String]) {
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "responsibility_spawnattrs_setdisclaim"),
            let executable = Bundle.main.executablePath
        else { return }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        guard unsafeBitCast(symbol, to: Disclaim.self)(&attributes, 1) == 0 else { return }
        let variables = environment.merging([marker: "1"]) { $1 }.map { "\($0.key)=\($0.value)" }
        var child = pid_t()
        let spawned = withCStrings(CommandLine.arguments) { arguments in
            withCStrings(variables) { variables in
                posix_spawn(&child, executable, nil, &attributes, arguments, variables)
            }
        }
        guard spawned == 0 else { return }
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        var status: Int32 = 0
        while waitpid(child, &status, 0) < 0, errno == EINTR {}
        let signal = status & 0x7F
        exit(signal == 0 ? (status >> 8) & 0xFF : 128 + signal)
    }

    private static func withCStrings<Result>(
        _ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>?) -> Result
    ) -> Result {
        let pointers = strings.map { strdup($0) } + [nil]
        defer {
            for pointer in pointers { free(pointer) }
        }
        return pointers.withUnsafeBufferPointer { body($0.baseAddress) }
    }
}
