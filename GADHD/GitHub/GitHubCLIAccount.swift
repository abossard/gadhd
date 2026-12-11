import Foundation

protocol GitHubCLIProviding: Sendable {
    func activeToken() async throws -> String
}

struct GitHubCLIAccount: GitHubCLIProviding, Sendable {
    func activeToken() async throws -> String {
        guard let executableURL = executableURL() else {
            throw GitHubCLIError.notInstalled
        }

        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(
                executableURL: executableURL,
                arguments: ["auth", "token", "--hostname", "github.com"],
                timeoutSeconds: 20
            )
        } catch ProcessRunnerError.launchFailed {
            throw GitHubCLIError.notInstalled
        } catch ProcessRunnerError.timedOut(let seconds) {
            throw GitHubCLIError.notAuthenticated("GitHub CLI timed out after \(seconds) seconds.")
        }

        let token = String(data: output.stdout, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let detail = String(data: output.stderr, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard output.status == 0 else {
            throw GitHubCLIError.notAuthenticated(detail)
        }
        guard !token.isEmpty else {
            throw GitHubCLIError.emptyToken
        }
        return token
    }

    private func executableURL() -> URL? {
        let environmentPaths = ProcessInfo.processInfo.environment["PATH"]?
            .split(separator: ":")
            .map(String.init) ?? []
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = environmentPaths + [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "\(home)/.local/bin"
        ]

        for directory in candidates {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("gh")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }
}

