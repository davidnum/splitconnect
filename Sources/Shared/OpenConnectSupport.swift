import Foundation

protocol OpenConnectLogTarget: AnyObject {
    func openConnectLog(level: Int32, message: String)
}

enum OpenConnect {
    static let userAgent = "Open AnyConnect VPN Agent"
    static let commandCancel = CChar(bitPattern: UInt8(ascii: "x"))
    static let commandStats = CChar(bitPattern: UInt8(ascii: "s"))
    static let commandPause = CChar(bitPattern: UInt8(ascii: "p"))

    static func installLogHandler() {
        sc_set_log_handler { privdata, level, message in
            guard let privdata, let message else { return }
            let target = Unmanaged<AnyObject>.fromOpaque(privdata).takeUnretainedValue()
            (target as? OpenConnectLogTarget)?.openConnectLog(level: level, message: String(cString: message))
        }
    }

    static func string(_ pointer: UnsafePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        let value = String(cString: pointer)
        return value.isEmpty ? nil : value
    }

    static func string(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
        string(UnsafePointer(pointer))
    }

    static var libraryVersion: String {
        string(openconnect_get_version()) ?? "?"
    }
}

func withOptionalCString<Result>(_ string: String?, _ body: (UnsafePointer<CChar>?) -> Result) -> Result {
    guard let string else { return body(nil) }
    return string.withCString { body($0) }
}

extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension Optional where Wrapped == String {
    var nilIfBlank: String? { self?.nilIfBlank }
}
