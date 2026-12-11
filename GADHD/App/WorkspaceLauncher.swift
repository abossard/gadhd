import AppKit
import Foundation

/// Opens the work context of one task on `ACT`.
/// Returns `nil` after a clean launch, or one warning text. It never throws and never changes the task state.
protocol WorkspaceLaunching: Sendable {
    func launch(task: WorkTask, preferCommentURL: Bool, binding: WorkspaceBinding?) async -> String?
}

struct MacWorkspaceLauncher: WorkspaceLaunching {
    private static let vscodeAppPath = "/Applications/Visual Studio Code.app"

    func launch(task: WorkTask, preferCommentURL: Bool, binding: WorkspaceBinding?) async -> String? {
        var warnings: [String] = []

        let pageURL = (preferCommentURL ? task.directCommentURL : nil) ?? binding?.webpageURL ?? task.url
        if let pageURL, !NSWorkspace.shared.open(pageURL) {
            warnings.append("Cannot open the link. Copy it and open it in a browser.")
        }

        if let folder = binding?.workspaceFolderURL {
            if FileManager.default.fileExists(atPath: folder.path) {
                if !(await openInVSCode(folder)) {
                    warnings.append("Cannot open VS Code. Install it, then open \(folder.path) by hand.")
                }
                // The user confirmed this command when the binding was saved. No other command runs.
                if let command = binding?.terminalCommand?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !command.isEmpty,
                   let warning = await openTerminal(at: folder, running: command) {
                    warnings.append(warning)
                }
            } else {
                warnings.append("Bound folder not found: \(folder.path).")
            }
        }

        return warnings.isEmpty ? nil : warnings.joined(separator: " ")
    }

    // MARK: - VS Code

    /// Tries the `vscode://` link, then the app bundle, then the `code` command.
    /// VS Code opens the folder in its own window. It never replaces a window that shows another project.
    private func openInVSCode(_ folder: URL) async -> Bool {
        var components = URLComponents()
        components.scheme = "vscode"
        components.host = "file"
        components.path = folder.standardizedFileURL.path
        if let url = components.url, NSWorkspace.shared.open(url) {
            return true
        }

        let appURL = URL(fileURLWithPath: Self.vscodeAppPath)
        if FileManager.default.fileExists(atPath: appURL.path),
           (try? await NSWorkspace.shared.open(
               [folder],
               withApplicationAt: appURL,
               configuration: NSWorkspace.OpenConfiguration()
           )) != nil {
            return true
        }

        guard let codeURL = Self.codeExecutableURL(),
              let output = try? await ProcessRunner.run(
                  executableURL: codeURL,
                  arguments: [folder.path],
                  timeoutSeconds: 10
              )
        else {
            return false
        }
        return output.status == 0
    }

    private static func codeExecutableURL() -> URL? {
        let environmentPaths = ProcessInfo.processInfo.environment["PATH"]?
            .split(separator: ":")
            .map(String.init) ?? []
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = environmentPaths + [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(vscodeAppPath)/Contents/Resources/app/bin",
            "\(home)/.local/bin"
        ]
        return candidates
            .map { URL(fileURLWithPath: $0).appendingPathComponent("code") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    // MARK: - Terminal

    /// Terminal runs a `.command` file in a new window. This needs no Automation permission.
    private func openTerminal(at folder: URL, running command: String) async -> String? {
        guard let terminalURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            return "Cannot find Terminal."
        }
        do {
            let scriptURL = try Self.writeTerminalScript(folder: folder, command: command)
            _ = try await NSWorkspace.shared.open(
                [scriptURL],
                withApplicationAt: terminalURL,
                configuration: NSWorkspace.OpenConfiguration()
            )
            return nil
        } catch {
            return "Cannot open Terminal at \(folder.path)."
        }
    }

    /// The script deletes itself, then runs the confirmed command in the folder and keeps the shell open.
    private static func writeTerminalScript(folder: URL, command: String) throws -> URL {
        let directory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("com.abossard.GADHD", isDirectory: true)
            .appendingPathComponent("terminal", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let quotedFolder = "'" + folder.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = """
        #!/bin/zsh
        rm -f -- "$0"
        cd -- \(quotedFolder) || exit 1
        \(command)
        exec "${SHELL:-/bin/zsh}" -l
        """
        let scriptURL = directory.appendingPathComponent("\(UUID().uuidString).command")
        guard FileManager.default.createFile(
            atPath: scriptURL.path,
            contents: Data(script.utf8),
            attributes: [.posixPermissions: 0o700]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return scriptURL
    }
}
