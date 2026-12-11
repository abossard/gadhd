import Foundation

@MainActor
protocol AzureDevOpsSessionManaging: AnyObject {
    func discoverLocalOrgTenants() async -> [String: String]
    func connectOrganization(
        _ organization: String,
        explicitTenantID: String?,
        includeTeamReviews: Bool
    ) async throws -> AzureDevOpsOrgConfig
    func syncPullRequests(
        orgConfig: AzureDevOpsOrgConfig,
        state: AssignedItemState
    ) async throws -> (updatedConfig: AzureDevOpsOrgConfig, batch: RemoteSyncBatch)
}

@MainActor
final class AzureDevOpsSession: AzureDevOpsSessionManaging {
    private let cliAccount: any AzureCLIProviding
    private let client: any AzureDevOpsClientProtocol
    /// Tracks which access token was already verified for each org so switching `az login` accounts
    /// automatically refreshes `connectionIdentity` without making redundant network calls on every poll.
    private var verifiedIdentityByOrgAndToken: [String: (tokenSignature: String, identity: AzureDevOpsIdentity)] = [:]

    init(
        cliAccount: any AzureCLIProviding = AzureCLIAccount(),
        client: any AzureDevOpsClientProtocol = AzureDevOpsClient()
    ) {
        self.cliAccount = cliAccount
        self.client = client
    }

    func discoverLocalOrgTenants() async -> [String: String] {
        await cliAccount.discoverLocalOrgTenants()
    }

    func connectOrganization(
        _ organization: String,
        explicitTenantID: String?,
        includeTeamReviews: Bool
    ) async throws -> AzureDevOpsOrgConfig {
        let normalized = AzureDevOpsOrgConfig.normalizeOrganization(organization)
        guard !normalized.isEmpty else {
            throw AzureDevOpsError.invalidOrganization(organization)
        }

        let tenantID = try await resolveTenantID(
            for: normalized,
            preferred: explicitTenantID
        )

        let (finalTenantID, identity, token) = try await resolveIdentityWithRetry(
            organization: normalized,
            tenantID: tenantID
        )
        verifiedIdentityByOrgAndToken[normalized.lowercased()] = (token.accessToken, identity)

        return AzureDevOpsOrgConfig(
            organization: normalized,
            tenantID: finalTenantID,
            includeTeamReviews: includeTeamReviews,
            userID: identity.id,
            displayName: identity.displayName,
            uniqueName: identity.uniqueName
        )
    }

    func syncPullRequests(
        orgConfig: AzureDevOpsOrgConfig,
        state: AssignedItemState
    ) async throws -> (updatedConfig: AzureDevOpsOrgConfig, batch: RemoteSyncBatch) {
        var config = orgConfig
        let tenantID = try await resolveTenantID(
            for: config.organization,
            preferred: config.tenantID
        )
        config.tenantID = tenantID

        var token = try await cliAccount.accessToken(tenantID: config.tenantID)
        let orgKey = config.organization.lowercased()

        let identity: AzureDevOpsIdentity
        if let verified = verifiedIdentityByOrgAndToken[orgKey],
           verified.tokenSignature == token.accessToken {
            identity = verified.identity
        } else {
            let (resolvedTenant, fetchedIdentity, freshToken) = try await resolveIdentityWithRetry(
                organization: config.organization,
                tenantID: config.tenantID
            )
            config.tenantID = resolvedTenant
            config.userID = fetchedIdentity.id
            config.displayName = fetchedIdentity.displayName
            config.uniqueName = fetchedIdentity.uniqueName
            token = freshToken
            identity = fetchedIdentity
            verifiedIdentityByOrgAndToken[orgKey] = (freshToken.accessToken, fetchedIdentity)
        }

        do {
            let batch = try await client.syncPullRequests(
                orgConfig: config,
                userIdentity: identity,
                accessToken: token.accessToken,
                state: state
            )
            return (config, batch)
        } catch AzureDevOpsError.authenticationRequired(let hintedTenant) {
            let retryTenant = hintedTenant ?? config.tenantID
            await cliAccount.invalidateCache(tenantID: retryTenant)
            config.tenantID = retryTenant
            let refreshedToken = try await cliAccount.accessToken(tenantID: retryTenant)
            let refreshedIdentity = try await client.connectionIdentity(
                organization: config.organization,
                accessToken: refreshedToken.accessToken
            )
            config.userID = refreshedIdentity.id
            config.displayName = refreshedIdentity.displayName
            config.uniqueName = refreshedIdentity.uniqueName
            verifiedIdentityByOrgAndToken[orgKey] = (refreshedToken.accessToken, refreshedIdentity)
            let batch = try await client.syncPullRequests(
                orgConfig: config,
                userIdentity: refreshedIdentity,
                accessToken: refreshedToken.accessToken,
                state: state
            )
            return (config, batch)
        }
    }

    // MARK: - Private Helpers

    private func resolveTenantID(
        for organization: String,
        preferred: String?
    ) async throws -> String? {
        if let preferred, !preferred.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let localMap = await cliAccount.discoverLocalOrgTenants()
        if let mapped = localMap[organization.lowercased()] {
            return mapped
        }
        return try await client.discoverTenantID(organization: organization)
    }

    /// Resolves `connectionData` identity and allows ONE cache-invalidated retry (whether the server
    /// hints a different Entra tenant OR the cached token for the SAME tenant was revoked/expired).
    private func resolveIdentityWithRetry(
        organization: String,
        tenantID: String?
    ) async throws -> (tenantID: String?, identity: AzureDevOpsIdentity, token: AzureCLIToken) {
        let token = try await cliAccount.accessToken(tenantID: tenantID)
        do {
            let identity = try await client.connectionIdentity(
                organization: organization,
                accessToken: token.accessToken
            )
            let resolvedTenant = tenantID ?? (token.tenantID.isEmpty ? nil : token.tenantID)
            return (resolvedTenant, identity, token)
        } catch AzureDevOpsError.authenticationRequired(let hintedTenant) {
            let nextTenant: String?
            if let hintedTenant {
                nextTenant = hintedTenant
            } else if let tenantID {
                nextTenant = tenantID
            } else {
                nextTenant = try? await client.discoverTenantID(organization: organization)
            }
            await cliAccount.invalidateCache(tenantID: nextTenant)
            let retryToken = try await cliAccount.accessToken(tenantID: nextTenant)
            let identity = try await client.connectionIdentity(
                organization: organization,
                accessToken: retryToken.accessToken
            )
            let resolvedTenant = nextTenant ?? (retryToken.tenantID.isEmpty ? nil : retryToken.tenantID)
            return (resolvedTenant, identity, retryToken)
        }
    }
}
