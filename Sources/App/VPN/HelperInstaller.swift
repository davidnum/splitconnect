import Foundation
import Security

enum HelperInstallState: Equatable {
    case notInstalled
    case outdated
    case installed
}

enum HelperInstallerError: LocalizedError {
    case cancelled
    case missingResource(String)
    case signature(OSStatus)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: String(localized: "Installation cancelled")
        case .missingResource(let name): String(localized: "Resource \(name) not found in the app. Rebuild the project.")
        case .signature(let status): String(localized: "Could not read the app signature (code \(status))")
        case .failed(let message): String(localized: "Installation failed: \(message)")
        }
    }
}

enum HelperInstaller {
    static var bundledDirectory: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/HelperTools/\(HelperConstants.label)", isDirectory: true)
    }

    static func installState() -> HelperInstallState {
        let manager = FileManager.default
        guard manager.fileExists(atPath: HelperConstants.installedExecutablePath),
              manager.fileExists(atPath: HelperConstants.launchdPlistPath)
        else { return .notInstalled }
        let bundledExecutable = bundledDirectory.appendingPathComponent(HelperConstants.executableName)
        guard let bundled = try? Data(contentsOf: bundledExecutable),
              let installed = try? Data(contentsOf: URL(fileURLWithPath: HelperConstants.installedExecutablePath)),
              bundled == installed
        else { return .outdated }
        guard let expected = try? currentRequirement(),
              let stored = try? String(contentsOfFile: HelperConstants.clientRequirementPath, encoding: .utf8),
              stored.trimmingCharacters(in: .whitespacesAndNewlines) == expected
        else { return .outdated }
        return .installed
    }

    static func currentRequirement() throws -> String {
        var code: SecCode?
        var status = SecCodeCopySelf([], &code)
        guard status == errSecSuccess, let code else { throw HelperInstallerError.signature(status) }
        var staticCode: SecStaticCode?
        status = SecCodeCopyStaticCode(code, [], &staticCode)
        guard status == errSecSuccess, let staticCode else { throw HelperInstallerError.signature(status) }
        var requirement: SecRequirement?
        status = SecCodeCopyDesignatedRequirement(staticCode, [], &requirement)
        guard status == errSecSuccess, let requirement else { throw HelperInstallerError.signature(status) }
        var text: CFString?
        status = SecRequirementCopyString(requirement, [], &text)
        guard status == errSecSuccess, let text else { throw HelperInstallerError.signature(status) }
        return text as String
    }

    static func install() async throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: bundledDirectory.appendingPathComponent(HelperConstants.executableName).path) else {
            throw HelperInstallerError.missingResource(HelperConstants.executableName)
        }
        let requirementFile = manager.temporaryDirectory.appendingPathComponent("splitconnect-client-requirement-\(UUID().uuidString)")
        try currentRequirement().write(to: requirementFile, atomically: true, encoding: .utf8)
        defer { try? manager.removeItem(at: requirementFile) }
        try await runPrivileged(script: "install-helper", arguments: [bundledDirectory.path, requirementFile.path])
    }

    static func uninstall() async throws {
        try await runPrivileged(script: "uninstall-helper", arguments: [])
    }

    private static func runPrivileged(script: String, arguments: [String]) async throws {
        guard let scriptURL = Bundle.main.url(forResource: script, withExtension: "sh") else {
            throw HelperInstallerError.missingResource("\(script).sh")
        }
        let command = (["/bin/sh", scriptURL.path] + arguments).map(shellQuoted).joined(separator: " ")
        let prompt = String(localized: "SplitConnect is installing a helper for VPN connections.")
        let source = "do shell script \(appleScriptLiteral(command)) with prompt \(appleScriptLiteral(prompt)) with administrator privileges"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else {
            let output = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            if output.contains("-128") { throw HelperInstallerError.cancelled }
            throw HelperInstallerError.failed(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptLiteral(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
