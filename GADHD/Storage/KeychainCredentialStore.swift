import Foundation
import Security

protocol CredentialStoring: Sendable {
    func load(accountID: String) throws -> GitHubCredential?
    func save(_ credential: GitHubCredential, accountID: String) throws
    func delete(accountID: String) throws
}

final class KeychainCredentialStore: CredentialStoring, @unchecked Sendable {
    static let githubService = "com.abossard.GADHD.github"

    private let service: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(service: String = KeychainCredentialStore.githubService) {
        self.service = service
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    func load(accountID: String) throws -> GitHubCredential? {
        switch try copyData(accountID: accountID, usesDataProtection: true) {
        case .found(let data):
            return try decode(data)
        case .missing, .unavailable:
            break
        }

        switch try copyData(accountID: accountID, usesDataProtection: false) {
        case .found(let data):
            return try decode(data)
        case .missing:
            return nil
        case .unavailable(let status):
            throw KeychainError.operationFailed("Read GitHub credential", status)
        }
    }

    func save(_ credential: GitHubCredential, accountID: String) throws {
        let data: Data
        do {
            data = try encoder.encode(credential)
        } catch {
            throw KeychainError.invalidData
        }

        let protectedStatus = upsert(
            data,
            accountID: accountID,
            usesDataProtection: true
        )
        if protectedStatus == errSecSuccess {
            _ = remove(accountID: accountID, usesDataProtection: false)
            return
        }
        guard isKeychainUnavailable(protectedStatus) else {
            throw KeychainError.operationFailed(
                "Save GitHub credential",
                protectedStatus
            )
        }

        let legacyStatus = upsert(
            data,
            accountID: accountID,
            usesDataProtection: false
        )
        guard legacyStatus == errSecSuccess else {
            throw KeychainError.operationFailed(
                "Save GitHub credential",
                legacyStatus
            )
        }
    }

    func delete(accountID: String) throws {
        let protectedStatus = remove(
            accountID: accountID,
            usesDataProtection: true
        )
        if !isDeleteSuccess(protectedStatus) {
            throw KeychainError.operationFailed(
                "Delete GitHub credential",
                protectedStatus
            )
        }

        let legacyStatus = remove(
            accountID: accountID,
            usesDataProtection: false
        )
        if !isDeleteSuccess(legacyStatus) {
            throw KeychainError.operationFailed(
                "Delete GitHub credential",
                legacyStatus
            )
        }
    }

    private func copyData(
        accountID: String,
        usesDataProtection: Bool
    ) throws -> KeychainRead {
        var query = baseQuery(
            for: accountID,
            usesDataProtection: usesDataProtection
        )
        query[kSecMatchLimit] = kSecMatchLimitOne
        query[kSecReturnData] = kCFBooleanTrue

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        if status == errSecItemNotFound || isKeychainUnavailable(status) {
            return isKeychainUnavailable(status) ? .unavailable(status) : .missing
        }
        guard status == errSecSuccess else {
            throw KeychainError.operationFailed("Read GitHub credential", status)
        }
        guard let data = item as? Data else {
            throw KeychainError.invalidData
        }
        return .found(data)
    }

    private func decode(_ data: Data) throws -> GitHubCredential {
        do {
            return try decoder.decode(GitHubCredential.self, from: data)
        } catch {
            throw KeychainError.invalidData
        }
    }

    private func upsert(
        _ data: Data,
        accountID: String,
        usesDataProtection: Bool
    ) -> OSStatus {
        let update: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(
            baseQuery(
                for: accountID,
                usesDataProtection: usesDataProtection
            ) as CFDictionary,
            update as CFDictionary
        )

        if updateStatus == errSecSuccess {
            return updateStatus
        }
        guard updateStatus == errSecItemNotFound else {
            return updateStatus
        }

        var add = baseQuery(
            for: accountID,
            usesDataProtection: usesDataProtection
        )
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil)
    }

    private func remove(accountID: String, usesDataProtection: Bool) -> OSStatus {
        SecItemDelete(
            baseQuery(
                for: accountID,
                usesDataProtection: usesDataProtection
            ) as CFDictionary
        )
    }

    private func baseQuery(
        for accountID: String,
        usesDataProtection: Bool
    ) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountID
        ]
        if usesDataProtection {
            query[kSecUseDataProtectionKeychain] = kCFBooleanTrue as Any
        }
        return query
    }

    private func isKeychainUnavailable(_ status: OSStatus) -> Bool {
        status == errSecMissingEntitlement
            || status == errSecNotAvailable
    }

    private func isDeleteSuccess(_ status: OSStatus) -> Bool {
        status == errSecSuccess
            || status == errSecItemNotFound
            || isKeychainUnavailable(status)
    }
}

private enum KeychainRead {
    case found(Data)
    case missing
    case unavailable(OSStatus)
}

