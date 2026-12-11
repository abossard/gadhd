import Foundation

enum AppStateError: LocalizedError, Equatable {
    case stateReadFailed(String)
    case stateWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .stateReadFailed(let detail):
            return "Cannot read saved settings. \(detail)"
        case .stateWriteFailed(let detail):
            return "Cannot save settings. \(detail)"
        }
    }
}

enum KeychainError: LocalizedError, Equatable {
    case operationFailed(String, OSStatus)
    case invalidData

    var errorDescription: String? {
        switch self {
        case .operationFailed(let operation, let status):
            return "\(operation) failed. Keychain status: \(status)."
        case .invalidData:
            return "The saved credential is invalid."
        }
    }
}

enum GitHubCLIError: LocalizedError, Equatable, Sendable {
    case notInstalled
    case notAuthenticated(String)
    case emptyToken

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "GitHub CLI is not installed. Install gh, then connect again."
        case .notAuthenticated(let detail):
            return "GitHub CLI is not signed in. Run gh auth login. \(detail)"
        case .emptyToken:
            return "GitHub CLI did not return an active token."
        }
    }
}

enum GitHubServiceError: LocalizedError, Equatable, Sendable {
    case invalidResponse
    case httpStatus(Int, String?)
    case graphQL(String)
    case authenticationRequired
    case ssoRequired(URL?)
    case rateLimited(Date?)
    case accountChanged(String, String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "GitHub returned an invalid response."
        case .httpStatus(let status, let detail):
            return detail.map { "GitHub request failed with status \(status). \($0)" }
                ?? "GitHub request failed with status \(status)."
        case .graphQL(let detail):
            return "GitHub could not finish the request. \(detail)"
        case .authenticationRequired:
            return "The GitHub token expired. Connect the GitHub CLI account again."
        case .ssoRequired(let url):
            return url == nil
                ? "Authorize the organization for SAML single sign-on."
                : "Authorize the organization for SAML single sign-on, then refresh."
        case .rateLimited(let resetAt):
            guard let resetAt else {
                return "GitHub rate limit reached. Try again later."
            }
            let time = resetAt.formatted(date: .omitted, time: .shortened)
            return "GitHub rate limit reached. Try again after \(time)."
        case .accountChanged(let expected, let actual):
            return "GitHub CLI is signed in as \(actual), not \(expected). Switch accounts, then reconnect."
        }
    }
}

enum AzureCLIError: LocalizedError, Equatable, Sendable {
    case notInstalled
    case notAuthenticated(tenantID: String?, detail: String)
    case invalidTokenOutput

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "Azure CLI is not installed. Install az, then connect again."
        case .notAuthenticated(let tenantID, let detail):
            if let tenantID, !tenantID.isEmpty {
                return "Azure CLI needs sign-in for tenant \(tenantID). Run az login --tenant \(tenantID)."
            }
            let clean = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty
                ? "Azure CLI is not signed in. Run az login."
                : "Azure CLI is not signed in. Run az login. \(clean)"
        case .invalidTokenOutput:
            return "Azure CLI did not return a valid access token."
        }
    }
}

enum AzureDevOpsError: LocalizedError, Equatable, Sendable {
    case invalidOrganization(String)
    case invalidResponse
    case authenticationRequired(tenantID: String?)
    case forbidden(String)
    case rateLimited(retryAfterSeconds: Int?)
    case httpStatus(Int, String?)

    var errorDescription: String? {
        switch self {
        case .invalidOrganization(let value):
            return "Enter a valid Azure DevOps organization name (for example, my-org), not '\(value)'."
        case .invalidResponse:
            return "Azure DevOps returned an unexpected response."
        case .authenticationRequired(let tenantID):
            if let tenantID, !tenantID.isEmpty {
                return "Azure DevOps sign-in expired. Run az login --tenant \(tenantID)."
            }
            return "Azure DevOps sign-in expired. Run az login and refresh."
        case .forbidden(let detail):
            return detail.isEmpty
                ? "Azure DevOps denied access to this organization. Check your Entra tenant."
                : "Azure DevOps denied access: \(detail)"
        case .rateLimited(let seconds):
            if let seconds {
                return "Azure DevOps rate limit reached. Wait \(seconds) seconds and retry."
            }
            return "Azure DevOps rate limit reached. Try again shortly."
        case .httpStatus(let status, let detail):
            return detail.map { "Azure DevOps request failed (\(status)): \($0)" }
                ?? "Azure DevOps request failed with status \(status)."
        }
    }
}

enum GraphStoreError: LocalizedError, Equatable, Sendable {
    case openFailed(String)
    case executionFailed(String)
    case migrationFailed(String)

    var errorDescription: String? {
        switch self {
        case .openFailed(let detail):
            return "Cannot open local graph database. \(detail)"
        case .executionFailed(let detail):
            return "Local graph database error. \(detail)"
        case .migrationFailed(let detail):
            return "Cannot migrate local graph database. \(detail)"
        }
    }
}

