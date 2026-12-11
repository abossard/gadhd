import Foundation

struct AzureDevOpsIdentity: Equatable, Sendable {
    let id: String
    let displayName: String
    let uniqueName: String?
}

protocol AzureDevOpsClientProtocol: Sendable {
    func discoverTenantID(organization: String) async throws -> String?
    func connectionIdentity(organization: String, accessToken: String) async throws -> AzureDevOpsIdentity
    func syncPullRequests(
        orgConfig: AzureDevOpsOrgConfig,
        userIdentity: AzureDevOpsIdentity,
        accessToken: String,
        state: AssignedItemState
    ) async throws -> RemoteSyncBatch
}

/// Deep module for Azure DevOps REST API v7.1:
/// - Resolves org Entra tenant via `X-VSS-ResourceTenant` / `WWW-Authenticate`
/// - Resolves org-scoped user GUID via `_apis/connectionData` (rejecting anonymous/203 HTML traps)
/// - Queries org-wide authored (`creatorId`) and reviewer (`reviewerId`) PRs in parallel
/// - Optionally expands ADO Teams (`_apis/teams?$mine=true`)
/// - Marks the batch incomplete when a PR list fills its page or a team query is capped or skipped
/// - Fetches active PR comment threads with bounded concurrency, strips system/PR-Assistant noise,
///   and constructs standard direct comment deep-link URLs.
struct AzureDevOpsClient: AzureDevOpsClientProtocol {
    private static let anonymousUserIDs: Set<String> = [
        "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
        "00000000-0000-0000-0000-000000000000"
    ]
    private static let maxConcurrentThreadFetches = 4
    private static let pullRequestPageSize = 100
    private static let maxTeamReviewQueries = 10

    private let transport: any HTTPTransporting
    private let decoder = JSONDecoder()

    init(transport: any HTTPTransporting = URLSessionHTTPTransport.noRedirect()) {
        self.transport = transport
    }

    // MARK: - Tenant & Identity Resolution

    func discoverTenantID(organization: String) async throws -> String? {
        let org = AzureDevOpsOrgConfig.normalizeOrganization(organization)
        guard !org.isEmpty else {
            throw AzureDevOpsError.invalidOrganization(organization)
        }

        // Probe 1: Standard `HEAD https://vssps.dev.azure.com/{org}` tenant discovery pattern
        if let vsspsURL = URL(string: "https://vssps.dev.azure.com/\(Self.percentEncodePathSegment(org))") {
            var request = URLRequest(url: vsspsURL)
            request.httpMethod = "HEAD"
            if let response = try? await transport.send(request),
               let tenant = extractTenantID(from: response) {
                return tenant
            }
        }

        // Probe 2: Unauthenticated `GET https://dev.azure.com/{org}/_apis/connectionData` (no redirect)
        if let connURL = URL(string: "https://dev.azure.com/\(Self.percentEncodePathSegment(org))/_apis/connectionData?api-version=7.1-preview") {
            var request = URLRequest(url: connURL)
            request.httpMethod = "GET"
            if let response = try? await transport.send(request),
               let tenant = extractTenantID(from: response) {
                return tenant
            }
        }

        return nil
    }

    func connectionIdentity(
        organization: String,
        accessToken: String
    ) async throws -> AzureDevOpsIdentity {
        let org = AzureDevOpsOrgConfig.normalizeOrganization(organization)
        guard !org.isEmpty,
              let url = URL(string: "https://dev.azure.com/\(Self.percentEncodePathSegment(org))/_apis/connectionData?api-version=7.1-preview")
        else {
            throw AzureDevOpsError.invalidOrganization(organization)
        }

        let response = try await sendAuthorized(url: url, accessToken: accessToken)
        let payload: ADOConnectionDataResponse
        do {
            payload = try decoder.decode(ADOConnectionDataResponse.self, from: response.dataWithoutUTF8BOM)
        } catch {
            throw AzureDevOpsError.invalidResponse
        }

        let user = payload.authenticatedUser
        let lowerID = user.id.lowercased()
        guard !lowerID.isEmpty, !Self.anonymousUserIDs.contains(lowerID) else {
            throw AzureDevOpsError.authenticationRequired(tenantID: extractTenantID(from: response))
        }

        return AzureDevOpsIdentity(
            id: user.id,
            displayName: user.customDisplayName ?? user.providerDisplayName ?? "Azure DevOps User",
            uniqueName: user.properties?.account?.value
        )
    }

    // MARK: - Pull Requests + Comment Threads

    func syncPullRequests(
        orgConfig: AzureDevOpsOrgConfig,
        userIdentity: AzureDevOpsIdentity,
        accessToken: String,
        state: AssignedItemState
    ) async throws -> RemoteSyncBatch {
        let org = orgConfig.organization
        let adoStatuses = adoStatusParameters(for: state)

        // Fetch authored PRs and direct-reviewer PRs in parallel across the entire organization
        var authoredPRs: [ADOPullRequest] = []
        var directReviewerPRs: [ADOPullRequest] = []
        var teamReviewerPRs: [ADOPullRequest] = []
        var isCompleteSnapshot = true

        try await withThrowingTaskGroup(of: (RoleBucket, [ADOPullRequest], Bool).self) { group in
            for statusParam in adoStatuses {
                group.addTask {
                    let prs = try await fetchPRList(
                        organization: org,
                        criteriaKey: "searchCriteria.creatorId",
                        criteriaValue: userIdentity.id,
                        status: statusParam,
                        accessToken: accessToken
                    )
                    return (.authored, prs, Self.isCompletePage(prs))
                }
                group.addTask {
                    let prs = try await fetchPRList(
                        organization: org,
                        criteriaKey: "searchCriteria.reviewerId",
                        criteriaValue: userIdentity.id,
                        status: statusParam,
                        accessToken: accessToken
                    )
                    return (.directReviewer, prs, Self.isCompletePage(prs))
                }
            }

            if orgConfig.includeTeamReviews && state != .closed {
                group.addTask {
                    let teamIDs = try await fetchMyTeamIDs(organization: org, accessToken: accessToken)
                    var collected: [ADOPullRequest] = []
                    // A team beyond the query cap, or a skipped team, leaves the snapshot incomplete.
                    var isComplete = teamIDs.count <= Self.maxTeamReviewQueries
                    for teamID in teamIDs.prefix(Self.maxTeamReviewQueries) {
                        do {
                            let prs = try await fetchPRList(
                                organization: org,
                                criteriaKey: "searchCriteria.reviewerId",
                                criteriaValue: teamID,
                                status: "active",
                                accessToken: accessToken
                            )
                            collected.append(contentsOf: prs)
                            isComplete = isComplete && Self.isCompletePage(prs)
                        } catch AzureDevOpsError.authenticationRequired(let tenant) {
                            throw AzureDevOpsError.authenticationRequired(tenantID: tenant)
                        } catch AzureDevOpsError.rateLimited(let retry) {
                            throw AzureDevOpsError.rateLimited(retryAfterSeconds: retry)
                        } catch {
                            isComplete = false
                            continue
                        }
                    }
                    return (.teamReviewer, collected, isComplete)
                }
            }

            for try await (bucket, prs, isComplete) in group {
                isCompleteSnapshot = isCompleteSnapshot && isComplete
                switch bucket {
                case .authored:
                    authoredPRs.append(contentsOf: prs)
                case .directReviewer:
                    directReviewerPRs.append(contentsOf: prs)
                case .teamReviewer:
                    teamReviewerPRs.append(contentsOf: prs)
                }
            }
        }

        // Merge & deduplicate by (repository.id, pullRequestId)
        struct MergedPR {
            let pr: ADOPullRequest
            var roles: Set<ParticipationRole>
            var isTeamReview: Bool
        }

        var mergedByKey: [String: MergedPR] = [:]
        func merge(_ list: [ADOPullRequest], role: ParticipationRole, isTeam: Bool) {
            for pr in list {
                let key = "\(pr.repository.id.lowercased())#\(pr.pullRequestId)"
                if var existing = mergedByKey[key] {
                    existing.roles.insert(role)
                    if !isTeam && role == .reviewer {
                        existing.isTeamReview = false
                    }
                    mergedByKey[key] = existing
                } else {
                    mergedByKey[key] = MergedPR(pr: pr, roles: [role], isTeamReview: isTeam)
                }
            }
        }

        merge(authoredPRs, role: .authored, isTeam: false)
        merge(directReviewerPRs, role: .reviewer, isTeam: false)
        merge(teamReviewerPRs, role: .reviewer, isTeam: true)

        // Filter out PRs where the user explicitly declined and is not the author
        let activeMerged = mergedByKey.values.filter { entry in
            if entry.roles.contains(.authored) { return true }
            if let myReviewer = entry.pr.reviewers?.first(where: {
                $0.id.caseInsensitiveCompare(userIdentity.id) == .orderedSame
            }), myReviewer.hasDeclined == true {
                return false
            }
            return true
        }

        // Sort active PRs deterministically (most recently created first, then PR ID desc) before bounded thread fetches
        let activeEntries = activeMerged
            .filter { $0.pr.status.lowercased() == "active" }
            .sorted { lhs, rhs in
                let ld = Self.parseADODate(lhs.pr.creationDate) ?? .distantPast
                let rd = Self.parseADODate(rhs.pr.creationDate) ?? .distantPast
                if ld != rd { return ld > rd }
                return lhs.pr.pullRequestId > rhs.pr.pullRequestId
            }
        let threadsByPRKey = try await fetchThreadsConcurrently(
            organization: org,
            prs: activeEntries.map(\.pr),
            userIdentity: userIdentity,
            accessToken: accessToken
        )

        let items = activeMerged.compactMap { entry -> RemoteWorkItem? in
            let pr = entry.pr
            let projectName = pr.repository.project.name
            let repoName = pr.repository.name
            guard let prURL = Self.buildPullRequestWebURL(
                organization: org,
                project: projectName,
                repository: repoName,
                pullRequestID: pr.pullRequestId
            ) else {
                return nil
            }

            let prKey = "\(pr.repository.id.lowercased())#\(pr.pullRequestId)"
            let creationDate = Self.parseADODate(pr.creationDate) ?? .distantPast
            let closedDate = pr.closedDate.flatMap(Self.parseADODate)
            let activities = threadsByPRKey[prKey] ?? []
            let latestActivityDate = activities.map(\.occurredAt).max()
            let effectiveUpdatedAt = max(creationDate, max(closedDate ?? .distantPast, latestActivityDate ?? .distantPast))

            let myReviewerEntry = pr.reviewers?.first {
                $0.id.caseInsensitiveCompare(userIdentity.id) == .orderedSame
            }
            let reviewStatus = ReviewerStatus(
                userVote: myReviewerEntry?.vote,
                isRequired: myReviewerEntry?.isRequired ?? false,
                hasDeclined: myReviewerEntry?.hasDeclined ?? false,
                isDraft: pr.isDraft ?? false,
                teamReview: entry.isTeamReview && myReviewerEntry == nil
            )

            var people = Set<String>()
            if let creatorName = pr.createdBy?.displayName, !creatorName.isEmpty {
                people.insert(creatorName)
            }
            for activity in activities where !activity.actorLogin.isEmpty {
                people.insert(activity.actorLogin)
            }

            let canonicalID = "ado:pr:\(org.lowercased())/\(projectName.lowercased())/\(repoName.lowercased())#\(pr.pullRequestId)"
            let remoteState = Self.mapPRState(pr.status)
            let orderedRoles = Array(entry.roles).sorted { $0.rawValue < $1.rawValue }
            let fingerprint = Self.computeHeaderFingerprint(pr: pr)

            return RemoteWorkItem(
                canonicalID: canonicalID,
                source: .azureDevOps,
                kind: .pullRequest,
                remoteState: remoteState,
                number: pr.pullRequestId,
                title: pr.title,
                url: prURL,
                repository: "\(org)/\(projectName)/\(repoName)",
                organization: org,
                project: projectName,
                repositoryOwnerKind: .organization,
                roles: orderedRoles,
                reviewStatus: reviewStatus,
                labels: (pr.labels ?? []).compactMap { $0.active == false ? nil : $0.name },
                people: Array(people).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending },
                issueType: nil,
                parent: nil,
                remoteUpdatedAt: effectiveUpdatedAt,
                createdAt: creationDate,
                headerFingerprint: fingerprint,
                activities: activities
            )
        }
        .sorted { $0.remoteUpdatedAt > $1.remoteUpdatedAt }
        return RemoteSyncBatch(items: items, isCompleteSnapshot: isCompleteSnapshot)
    }

    // MARK: - Static URL, Date, Thread & Status Helpers (Pure, Unit-Testable)

    static func buildPullRequestWebURL(
        organization: String,
        project: String,
        repository: String,
        pullRequestID: Int
    ) -> URL? {
        let orgEnc = percentEncodePathSegment(organization)
        let projEnc = percentEncodePathSegment(project)
        let repoEnc = percentEncodePathSegment(repository)
        return URL(string: "https://dev.azure.com/\(orgEnc)/\(projEnc)/_git/\(repoEnc)/pullrequest/\(pullRequestID)")
    }

    /// Builds standard ADO PR comment deep-link URLs:
    /// - Inline diff comment (`filePath != nil`): `?_a=files&path=<encoded>&discussionId=<threadId>`
    /// - General overview comment: `?_a=overview&discussionId=<threadId>&commentId=<commentId>`
    static func buildCommentDeepLinkURL(
        organization: String,
        project: String,
        repository: String,
        pullRequestID: Int,
        threadID: Int,
        commentID: Int?,
        filePath: String?
    ) -> URL? {
        guard let base = buildPullRequestWebURL(
            organization: organization,
            project: project,
            repository: repository,
            pullRequestID: pullRequestID
        ) else {
            return nil
        }

        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        if let filePath, !filePath.isEmpty {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "/?&=#+")
            let encodedPath = filePath.addingPercentEncoding(withAllowedCharacters: allowed) ?? filePath
            components?.percentEncodedQuery = "_a=files&path=\(encodedPath)&discussionId=\(threadID)"
        } else {
            var items = [
                URLQueryItem(name: "_a", value: "overview"),
                URLQueryItem(name: "discussionId", value: String(threadID))
            ]
            if let commentID {
                items.append(URLQueryItem(name: "commentId", value: String(commentID)))
            }
            components?.queryItems = items
        }
        return components?.url ?? base
    }

    /// Parses ADO 7-digit fractional ISO-8601 timestamps (e.g., `2026-12-09T16:30:31.6655471Z`).
    static func parseADODate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Normalize fractional seconds beyond 3 digits down to 3 digits for Foundation's ISO8601DateFormatter
        let normalized = trimmed.replacingOccurrences(
            of: #"(\.\d{3})\d+(Z|[+-]\d{2}:?\d{2})$"#,
            with: "$1$2",
            options: .regularExpression
        )

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: normalized) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: normalized)
    }

    static func extractHumanActivities(
        from threads: [ADOPullRequestThread],
        organization: String,
        project: String,
        repositoryID: String,
        repositoryName: String,
        pullRequestID: Int,
        userIdentity: AzureDevOpsIdentity
    ) -> [RemoteActivity] {
        var activities: [RemoteActivity] = []

        for thread in threads {
            guard thread.isDeleted != true else { continue }
            let comments = (thread.comments ?? []).filter { $0.isDeleted != true }
            guard !comments.isEmpty else { continue }

            // Skip platform system/timeline threads (VoteUpdate, RefUpdate, PR Assistant system notes)
            let isSystemThread = thread.threadContext == nil
                && thread.properties?["CodeReviewThreadType"] != nil
                && comments.allSatisfy { !$0.isHumanTextComment }
            if isSystemThread { continue }

            let filePath = thread.threadContext?.filePath

            for comment in comments {
                guard comment.isHumanTextComment else { continue }
                let authorName = comment.author?.displayName ?? "Unknown"
                if Self.isAutomatedAuthor(comment.author) {
                    continue
                }

                let content = (comment.content ?? "")
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !content.isEmpty else { continue }

                guard let publishedAt = (comment.publishedDate ?? comment.lastUpdatedDate ?? thread.lastUpdatedDate)
                    .flatMap(parseADODate)
                else {
                    continue
                }

                let isSelf: Bool = {
                    if let authorID = comment.author?.id,
                       authorID.caseInsensitiveCompare(userIdentity.id) == .orderedSame {
                        return true
                    }
                    if let unique = comment.author?.uniqueName,
                       let myUnique = userIdentity.uniqueName,
                       unique.caseInsensitiveCompare(myUnique) == .orderedSame {
                        return true
                    }
                    return false
                }()

                guard let deepLink = buildCommentDeepLinkURL(
                    organization: organization,
                    project: project,
                    repository: repositoryName,
                    pullRequestID: pullRequestID,
                    threadID: thread.id,
                    commentID: comment.id,
                    filePath: filePath
                ) else {
                    continue
                }

                let preview = content.count <= 110 ? content : String(content.prefix(107)) + "…"
                let externalID = "ado:\(organization.lowercased()):\(project.lowercased()):\(repositoryID.lowercased()):pr:\(pullRequestID):thread:\(thread.id):comment:\(comment.id)"

                activities.append(RemoteActivity(
                    externalEventID: externalID,
                    kind: filePath == nil ? .comment : .reviewComment,
                    actorLogin: authorName,
                    actorKind: isSelf ? .viewer : .human,
                    occurredAt: publishedAt,
                    deepLinkURL: deepLink,
                    preview: preview
                ))
            }
        }

        return activities.sorted { $0.occurredAt < $1.occurredAt }
    }

    static func mapPRState(_ rawStatus: String) -> WorkItemState {
        switch rawStatus.lowercased() {
        case "active":
            return .open
        case "completed":
            return .merged
        default:
            return .closed
        }
    }

    // MARK: - Private Network Calls

    private enum RoleBucket: Sendable {
        case authored
        case directReviewer
        case teamReviewer
    }

    private func adoStatusParameters(for state: AssignedItemState) -> [String] {
        switch state {
        case .open:
            return ["active"]
        case .closed:
            return ["completed", "abandoned"]
        case .all:
            return ["all"]
        }
    }

    /// A full page means that more pull requests can exist than the query returned.
    private static func isCompletePage(_ prs: [ADOPullRequest]) -> Bool {
        prs.count < pullRequestPageSize
    }

    private func fetchPRList(
        organization: String,
        criteriaKey: String,
        criteriaValue: String,
        status: String,
        accessToken: String
    ) async throws -> [ADOPullRequest] {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "dev.azure.com"
        components.percentEncodedPath = "/\(Self.percentEncodePathSegment(organization))/_apis/git/pullrequests"
        components.queryItems = [
            URLQueryItem(name: "api-version", value: "7.1"),
            URLQueryItem(name: "searchCriteria.status", value: status),
            URLQueryItem(name: criteriaKey, value: criteriaValue),
            URLQueryItem(name: "$top", value: String(Self.pullRequestPageSize))
        ]
        guard let url = components.url else {
            throw AzureDevOpsError.invalidOrganization(organization)
        }

        let response = try await sendAuthorized(url: url, accessToken: accessToken)
        let listResponse: ADOListResponse<ADOPullRequest>
        do {
            listResponse = try decoder.decode(
                ADOListResponse<ADOPullRequest>.self,
                from: response.dataWithoutUTF8BOM
            )
        } catch {
            throw AzureDevOpsError.invalidResponse
        }
        return listResponse.value
    }

    private func fetchMyTeamIDs(
        organization: String,
        accessToken: String
    ) async throws -> [String] {
        guard let url = URL(string: "https://dev.azure.com/\(Self.percentEncodePathSegment(organization))/_apis/teams?$mine=true&api-version=7.1-preview.3") else {
            return []
        }
        let response = try await sendAuthorized(url: url, accessToken: accessToken)
        let payload = try decoder.decode(ADOListResponse<ADOTeam>.self, from: response.dataWithoutUTF8BOM)
        return payload.value.map(\.id)
    }

    private func fetchThreadsConcurrently(
        organization: String,
        prs: [ADOPullRequest],
        userIdentity: AzureDevOpsIdentity,
        accessToken: String
    ) async throws -> [String: [RemoteActivity]] {
        guard !prs.isEmpty else { return [:] }

        var results: [String: [RemoteActivity]] = [:]
        let cappedPRs = Array(prs.prefix(40))

        try await withThrowingTaskGroup(of: (String, [RemoteActivity]).self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < cappedPRs.count else { return }
                let pr = cappedPRs[nextIndex]
                nextIndex += 1
                let prKey = "\(pr.repository.id.lowercased())#\(pr.pullRequestId)"
                group.addTask {
                    let threads: [ADOPullRequestThread]
                    do {
                        threads = try await fetchPRThreads(
                            organization: organization,
                            project: pr.repository.project.name,
                            repositoryID: pr.repository.id,
                            pullRequestID: pr.pullRequestId,
                            accessToken: accessToken
                        )
                    } catch AzureDevOpsError.authenticationRequired(let tenant) {
                        throw AzureDevOpsError.authenticationRequired(tenantID: tenant)
                    } catch AzureDevOpsError.rateLimited(let retry) {
                        throw AzureDevOpsError.rateLimited(retryAfterSeconds: retry)
                    } catch {
                        threads = []
                    }
                    let activities = Self.extractHumanActivities(
                        from: threads,
                        organization: organization,
                        project: pr.repository.project.name,
                        repositoryID: pr.repository.id,
                        repositoryName: pr.repository.name,
                        pullRequestID: pr.pullRequestId,
                        userIdentity: userIdentity
                    )
                    return (prKey, activities)
                }
            }

            for _ in 0..<min(Self.maxConcurrentThreadFetches, cappedPRs.count) {
                enqueueNext()
            }

            while let (prKey, activities) = try await group.next() {
                results[prKey] = activities
                enqueueNext()
            }
        }

        return results
    }

    private func fetchPRThreads(
        organization: String,
        project: String,
        repositoryID: String,
        pullRequestID: Int,
        accessToken: String
    ) async throws -> [ADOPullRequestThread] {
        let orgEnc = Self.percentEncodePathSegment(organization)
        let projEnc = Self.percentEncodePathSegment(project)
        let repoEnc = Self.percentEncodePathSegment(repositoryID)
        guard let url = URL(string: "https://dev.azure.com/\(orgEnc)/\(projEnc)/_apis/git/repositories/\(repoEnc)/pullRequests/\(pullRequestID)/threads?api-version=7.1") else {
            return []
        }

        let response = try await sendAuthorized(url: url, accessToken: accessToken)
        let payload = try decoder.decode(
            ADOListResponse<ADOPullRequestThread>.self,
            from: response.dataWithoutUTF8BOM
        )
        return payload.value
    }

    private func sendAuthorized(
        url: URL,
        accessToken: String
    ) async throws -> HTTPResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Suppress", forHTTPHeaderField: "X-TFS-FedAuthRedirect")

        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch is HTTPTransportError {
            throw AzureDevOpsError.invalidResponse
        }

        try validateADOResponse(response)
        return response
    }

    private func validateADOResponse(_ response: HTTPResponse) throws {
        // Guard against ADO's HTTP 203 Non-Authoritative Information + HTML sign-in page trap
        if response.statusCode == 203 || (300..<400).contains(response.statusCode) || response.statusCode == 401 {
            throw AzureDevOpsError.authenticationRequired(tenantID: extractTenantID(from: response))
        }

        if response.statusCode == 429 {
            let retryAfter = response.header("retry-after").flatMap(Int.init)
            throw AzureDevOpsError.rateLimited(retryAfterSeconds: retryAfter)
        }

        if response.statusCode == 403 {
            let detail = extractADOErrorMessage(from: response)
            throw AzureDevOpsError.forbidden(detail ?? "")
        }

        guard (200..<300).contains(response.statusCode) else {
            let detail = extractADOErrorMessage(from: response)
            throw AzureDevOpsError.httpStatus(response.statusCode, detail)
        }

        // Reject HTML login pages returned with HTTP 200
        if !response.isJSONContentType {
            let prefix = String(data: response.data.prefix(256), encoding: .utf8)?.lowercased() ?? ""
            if prefix.contains("<!doctype html") || prefix.contains("<html") {
                throw AzureDevOpsError.authenticationRequired(tenantID: extractTenantID(from: response))
            }
        }
    }

    private func extractTenantID(from response: HTTPResponse) -> String? {
        if let header = response.header("x-vss-resourcetenant"),
           let guid = AzureDevOpsOrgConfig.extractTenantGUID(fromAuthority: header) {
            return guid
        }
        if let wwwAuth = response.header("www-authenticate"),
           let guid = AzureDevOpsOrgConfig.extractTenantGUID(fromAuthority: wwwAuth) {
            return guid
        }
        return nil
    }

    private static func isAutomatedAuthor(_ author: ADOCommentAuthor?) -> Bool {
        guard let author else { return false }
        if author.isContainer == true { return true }
        let name = (author.displayName ?? "").lowercased()
        let unique = (author.uniqueName ?? "").lowercased()
        let botTokens = [
            "project collection service accounts",
            "visualstudio.services",
            "azure pipelines",
            "pr assistant",
            "pull request assistant",
            "[bot]"
        ]
        return botTokens.contains { name.contains($0) || unique.contains($0) }
    }

    private func extractADOErrorMessage(from response: HTTPResponse) -> String? {
        struct ErrorEnvelope: Decodable {
            let message: String?
            let typeKey: String?
        }
        if let error = try? decoder.decode(ErrorEnvelope.self, from: response.dataWithoutUTF8BOM) {
            return error.message ?? error.typeKey
        }
        return nil
    }

    private static func computeHeaderFingerprint(pr: ADOPullRequest) -> String {
        let commit = pr.lastMergeSourceCommit?.commitId ?? ""
        let votes = (pr.reviewers ?? [])
            .sorted { $0.id < $1.id }
            .map { "\($0.id):\($0.vote)" }
            .joined(separator: ",")
        return "\(pr.status)|\(pr.isDraft ?? false)|\(commit)|\(votes)|\(pr.title)"
    }

    private static func percentEncodePathSegment(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?&=#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - Azure DevOps REST Wire DTOs

private struct ADOConnectionDataResponse: Decodable {
    let authenticatedUser: ADOAuthenticatedUser
}

private struct ADOAuthenticatedUser: Decodable {
    let id: String
    let providerDisplayName: String?
    let customDisplayName: String?
    let properties: ADOUserProperties?
}

private struct ADOUserProperties: Decodable {
    let account: ADOStringProperty?

    enum CodingKeys: String, CodingKey {
        case account = "Account"
    }
}

private struct ADOStringProperty: Decodable {
    let value: String?

    enum CodingKeys: String, CodingKey {
        case value = "$value"
    }
}

private struct ADOListResponse<Element: Decodable>: Decodable {
    let value: [Element]
}

private struct ADOTeam: Decodable {
    let id: String
    let name: String
}

private struct ADOPullRequest: Decodable {
    let pullRequestId: Int
    let title: String
    let status: String
    let isDraft: Bool?
    let creationDate: String
    let closedDate: String?
    let createdBy: ADOIdentityRef?
    let repository: ADORepositoryRef
    let reviewers: [ADOReviewerRef]?
    let labels: [ADOLabelRef]?
    let lastMergeSourceCommit: ADOCommitRef?
}

private struct ADOIdentityRef: Decodable {
    let id: String?
    let displayName: String?
    let uniqueName: String?
    let isContainer: Bool?
}

private struct ADORepositoryRef: Decodable {
    let id: String
    let name: String
    let project: ADOProjectRef
}

private struct ADOProjectRef: Decodable {
    let id: String?
    let name: String
}

private struct ADOReviewerRef: Decodable {
    let id: String
    let displayName: String?
    let uniqueName: String?
    let vote: Int
    let isRequired: Bool?
    let isFlagged: Bool?
    let hasDeclined: Bool?
    let isContainer: Bool?
}

private struct ADOLabelRef: Decodable {
    let name: String
    let active: Bool?
}

private struct ADOCommitRef: Decodable {
    let commitId: String?
}

struct ADOPullRequestThread: Decodable, Sendable {
    let id: Int
    let publishedDate: String?
    let lastUpdatedDate: String?
    let isDeleted: Bool?
    let status: ADOFlexibleString?
    let threadContext: ADOThreadContext?
    let properties: [String: ADOAnyProperty]?
    let comments: [ADOPullRequestComment]?
}

struct ADOThreadContext: Decodable, Sendable {
    let filePath: String?
}

struct ADOAnyProperty: Decodable, Sendable {
    init(from decoder: Decoder) throws {
        _ = try? decoder.singleValueContainer()
    }
}

struct ADOPullRequestComment: Decodable, Sendable {
    let id: Int
    let author: ADOCommentAuthor?
    let content: String?
    let publishedDate: String?
    let lastUpdatedDate: String?
    let isDeleted: Bool?
    let commentType: ADOFlexibleString?

    var isHumanTextComment: Bool {
        guard let raw = commentType?.rawValue.lowercased() else {
            return true
        }
        return raw == "text" || raw == "1"
    }
}

struct ADOCommentAuthor: Decodable, Sendable {
    let id: String?
    let displayName: String?
    let uniqueName: String?
    let isContainer: Bool?
}

struct ADOFlexibleString: Decodable, Sendable {
    let rawValue: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            rawValue = string
        } else if let int = try? container.decode(Int.self) {
            rawValue = String(int)
        } else {
            rawValue = ""
        }
    }
}
