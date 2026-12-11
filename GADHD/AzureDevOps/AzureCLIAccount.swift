import Foundation

protocol AzureCLIProviding: Sendable {
    func accessToken(tenantID: String?) async throws -> AzureCLIToken
    func invalidateCache(tenantID: String?) async
    func discoverLocalOrgTenants() async -> [String: String]
}

/// Deep module encapsulating `az account get-access-token` for Azure DevOps
/// (`499b84ac-1321-427f-aa17-267ca6975798`). Caches Entra JWTs per tenant with a
/// 300-second expiry margin, coalesces concurrent token refreshes with epoch-safe
/// invalidation, uses deadlock-free `ProcessRunner`, and discovers per-org Entra
/// authorities from `~/.gitconfig` without ever mutating `az account set`.
actor AzureCLIAccount: AzureCLIProviding {
    static let azureDevOpsResourceID = "499b84ac-1321-427f-aa17-267ca6975798"
    private static let expiryMargin: TimeInterval = 300

    private var cachedTokens: [String: AzureCLIToken] = [:]
    private var inFlight: [String: (epoch: Int, task: Task<AzureCLIToken, Error>)] = [:]
    private var invalidationEpoch: [String: Int] = [:]

    func accessToken(tenantID: String?) async throws -> AzureCLIToken {
        let key = (tenantID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "__default__"

        if let cached = cachedTokens[key],
           cached.expiresAt.timeIntervalSinceNow > Self.expiryMargin {
            return cached
        }

        let currentEpoch = invalidationEpoch[key, default: 0]
        if let existing = inFlight[key], existing.epoch == currentEpoch {
            return try await existing.task.value
        }

        guard let executableURL = Self.locateAzureCLI() else {
            throw AzureCLIError.notInstalled
        }

        let normalizedTenant = key == "__default__" ? nil : tenantID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = Task<AzureCLIToken, Error> {
            try await Self.runAccessToken(executableURL: executableURL, tenantID: normalizedTenant)
        }
        inFlight[key] = (epoch: currentEpoch, task: task)

        do {
            let token = try await task.value
            // Only populate cache if nobody invalidated this key while the subprocess was running
            if invalidationEpoch[key, default: 0] == currentEpoch {
                cachedTokens[key] = token
                if !token.tenantID.isEmpty {
                    let tenantKey = token.tenantID.lowercased()
                    if invalidationEpoch[tenantKey, default: 0] == currentEpoch || tenantKey == key {
                        cachedTokens[tenantKey] = token
                    }
                }
                if inFlight[key]?.epoch == currentEpoch {
                    inFlight[key] = nil
                }
            }
            return token
        } catch {
            if inFlight[key]?.epoch == currentEpoch {
                inFlight[key] = nil
            }
            throw error
        }
    }

    func invalidateCache(tenantID: String?) {
        if let tenantID, !tenantID.isEmpty {
            let normalized = tenantID.lowercased()
            // Evict the requested tenant, any alias storing that tenant (including "__default__"), and bump epochs
            var keysToEvict: Set<String> = [normalized, "__default__"]
            for (cacheKey, token) in cachedTokens where token.tenantID.lowercased() == normalized {
                keysToEvict.insert(cacheKey)
            }
            for key in keysToEvict {
                invalidationEpoch[key, default: 0] += 1
                cachedTokens[key] = nil
                inFlight[key]?.task.cancel()
                inFlight[key] = nil
            }
        } else {
            for key in Set(cachedTokens.keys).union(inFlight.keys).union(["__default__"]) {
                invalidationEpoch[key, default: 0] += 1
                inFlight[key]?.task.cancel()
            }
            cachedTokens.removeAll()
            inFlight.removeAll()
        }
    }

    func discoverLocalOrgTenants() -> [String: String] {
        let gitConfigURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gitconfig")
        guard let content = try? String(contentsOf: gitConfigURL, encoding: .utf8) else {
            return [:]
        }
        return Self.parseGitConfigOrgTenants(content)
    }

    static func parseGitConfigOrgTenants(_ content: String) -> [String: String] {
        var result: [String: String] = [:]
        var currentOrg: String?

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                currentOrg = nil
                if let range = line.range(of: #"azrepos:org/([^"\]]+)"#, options: .regularExpression) {
                    let match = String(line[range])
                    let org = match.replacingOccurrences(of: "azrepos:org/", with: "")
                    if !org.isEmpty {
                        currentOrg = org.lowercased()
                    }
                }
                continue
            }

            if let org = currentOrg,
               line.lowercased().hasPrefix("azureauthority"),
               let eqIndex = line.firstIndex(of: "=") {
                let value = line[line.index(after: eqIndex)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let tenantID = AzureDevOpsOrgConfig.extractTenantGUID(fromAuthority: value) {
                    result[org] = tenantID
                }
            }
        }

        return result
    }

    static func decodeRawTokenOutput(_ data: Data, fallbackTenantID: String?) throws -> AzureCLIToken {
        struct RawTokenPayload: Decodable {
            let accessToken: String
            let expiresOnEpoch: TimeInterval?
            let tenant: String?

            enum CodingKeys: String, CodingKey {
                case accessToken
                case expiresOnEpoch = "expires_on"
                case tenant
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                accessToken = try container.decode(String.self, forKey: .accessToken)
                tenant = try container.decodeIfPresent(String.self, forKey: .tenant)
                if let doubleVal = try? container.decodeIfPresent(Double.self, forKey: .expiresOnEpoch) {
                    expiresOnEpoch = doubleVal
                } else if let intVal = try? container.decodeIfPresent(Int.self, forKey: .expiresOnEpoch) {
                    expiresOnEpoch = TimeInterval(intVal)
                } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .expiresOnEpoch),
                          let parsed = Double(strVal) {
                    expiresOnEpoch = parsed
                } else {
                    expiresOnEpoch = nil
                }
            }
        }

        guard let payload = try? JSONDecoder().decode(RawTokenPayload.self, from: data),
              !payload.accessToken.isEmpty
        else {
            throw AzureCLIError.invalidTokenOutput
        }

        let expiresAt: Date
        if let epoch = payload.expiresOnEpoch {
            expiresAt = Date(timeIntervalSince1970: epoch)
        } else {
            expiresAt = Date().addingTimeInterval(45 * 60)
        }

        return AzureCLIToken(
            accessToken: payload.accessToken,
            expiresAt: expiresAt,
            tenantID: payload.tenant ?? fallbackTenantID ?? ""
        )
    }

    private static func locateAzureCLI() -> URL? {
        let environmentPaths = ProcessInfo.processInfo.environment["PATH"]?
            .split(separator: ":")
            .map(String.init) ?? []
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = environmentPaths + [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/opt/local/bin",
            "\(home)/.local/bin"
        ]

        for directory in candidates {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("az")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private static func runAccessToken(
        executableURL: URL,
        tenantID: String?
    ) async throws -> AzureCLIToken {
        var arguments = [
            "account", "get-access-token",
            "--resource", azureDevOpsResourceID,
            "--output", "json"
        ]
        if let tenantID, !tenantID.isEmpty {
            arguments += ["--tenant", tenantID]
        }

        var env = ProcessInfo.processInfo.environment
        let defaultPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = env["PATH"].map { "\($0):\(defaultPath)" } ?? defaultPath
        env["AZURE_CORE_COLLECT_TELEMETRY"] = "false"
        env["AZURE_CORE_ONLY_SHOW_ERRORS"] = "true"
        env["AZURE_CORE_NO_COLOR"] = "true"

        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(
                executableURL: executableURL,
                arguments: arguments,
                environment: env,
                timeoutSeconds: 25
            )
        } catch ProcessRunnerError.launchFailed {
            throw AzureCLIError.notInstalled
        } catch ProcessRunnerError.timedOut(let seconds) {
            throw AzureCLIError.notAuthenticated(
                tenantID: tenantID,
                detail: "Azure CLI timed out after \(seconds) seconds."
            )
        }

        let errorText = String(data: output.stderr, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard output.status == 0 else {
            throw AzureCLIError.notAuthenticated(tenantID: tenantID, detail: errorText)
        }

        return try decodeRawTokenOutput(output.stdout, fallbackTenantID: tenantID)
    }
}
