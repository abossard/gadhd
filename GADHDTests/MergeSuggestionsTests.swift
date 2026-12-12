import Foundation
import Testing
@testable import GADHD

@Suite("Merge suggestions and agent connection snippets")
struct MergeSuggestionsTests {
    @Test(arguments: MergeSuggestionScenario.allCases)
    func calculatesVisiblePairSuggestions(_ scenario: MergeSuggestionScenario) {
        let fixtures = scenario.fixtures
        let suggestions = MergeSuggestions.calculate(
            visibleRoots: fixtures.visible,
            allTasks: fixtures.all,
            dismissedPairKeys: fixtures.dismissed
        )

        #expect(suggestions.count == scenario.expectedCount)
        if scenario.matches {
            #expect(suggestions.first?.pairKey == MergeSuggestions.pairKey("item", "lead"))
        }
    }

    @Test(arguments: AgentSnippetCase.allCases)
    func placesTokenAndURLInEverySnippet(_ testCase: AgentSnippetCase) throws {
        let snippets = AgentConnectionSnippets(
            token: testCase.token,
            url: testCase.url
        )

        #expect(
            snippets.copilotCLI
                == "copilot mcp add --transport http --header \"Authorization: Bearer \(testCase.token)\" gadhd \(testCase.url)"
        )
        #expect(
            snippets.claudeCode
                == "claude mcp add --transport http gadhd \(testCase.url) --header \"Authorization: Bearer \(testCase.token)\""
        )
        #expect(snippets.urlAndHeader == "URL: \(testCase.url)\nAuthorization: Bearer \(testCase.token)")

        let json = try #require(
            try JSONSerialization.jsonObject(with: Data(snippets.vscodeJSON.utf8)) as? [String: Any]
        )
        #expect(!snippets.vscodeJSON.contains("\\/"))
        let servers = try #require(json["servers"] as? [String: Any])
        let gadhd = try #require(servers["gadhd"] as? [String: Any])
        let headers = try #require(gadhd["headers"] as? [String: String])
        #expect(gadhd["type"] as? String == "http")
        #expect(gadhd["url"] as? String == testCase.url)
        #expect(headers["Authorization"] == "Bearer \(testCase.token)")
    }
}

enum MergeSuggestionScenario: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case sameTitleSameRepository
    case mentionNumber
    case mentionQualifiedReference
    case mentionURL
    case differentRepository
    case dismissedPair
    case alreadyMerged

    var testDescription: String { rawValue }
    var matches: Bool {
        switch self {
        case .sameTitleSameRepository, .mentionNumber, .mentionQualifiedReference, .mentionURL:
            true
        case .differentRepository, .dismissedPair, .alreadyMerged:
            false
        }
    }

    var expectedCount: Int { matches ? 1 : 0 }

    var fixtures: MergeSuggestionFixtures {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        var item = testWorkTask(
            id: "item",
            source: .github,
            kind: .pullRequest,
            owner: "acme",
            repoName: "gadhd",
            number: 75,
            title: "Record item work"
        )
        var lead = testWorkTask(
            id: "lead",
            source: .github,
            kind: .issue,
            owner: "acme",
            repoName: "gadhd",
            number: 71,
            title: "Build agent work"
        )
        var all = [item, lead]
        var dismissed: [String] = []

        switch self {
        case .sameTitleSameRepository:
            item.title = "  Build Agent Work! "
            lead.title = "Build agent work"
            all = [item, lead]
        case .mentionNumber:
            item.latestActivity = activity(preview: "Please use #71 for this follow-up.", at: base)
            all = [item, lead]
        case .mentionQualifiedReference:
            item.latestActivity = activity(preview: "This continues acme/gadhd#71.", at: base)
            all = [item, lead]
        case .mentionURL:
            item.latestActivity = activity(preview: "Read \(lead.url!.absoluteString) next.", at: base)
            all = [item, lead]
        case .differentRepository:
            item.title = lead.title
            item.repository = "other/gadhd"
            all = [item, lead]
        case .dismissedPair:
            item.title = lead.title
            all = [item, lead]
            dismissed = [MergeSuggestions.pairKey(item.id, lead.id)]
        case .alreadyMerged:
            item.title = lead.title
            item.mergedInto = "member-lead"
            let priorLead = testWorkTask(id: "member-lead", number: 90)
            all = [item, lead, priorLead]
        }
        return MergeSuggestionFixtures(visible: [item, lead], all: all, dismissed: dismissed)
    }

    private func activity(preview: String, at date: Date) -> RemoteActivity {
        RemoteActivity(
            externalEventID: "event-\(rawValue)",
            kind: .comment,
            actorLogin: "reviewer",
            actorKind: .human,
            occurredAt: date,
            deepLinkURL: URL(string: "https://example.com/activity")!,
            preview: preview
        )
    }
}

struct MergeSuggestionFixtures: Sendable {
    let visible: [WorkTask]
    let all: [WorkTask]
    let dismissed: [String]
}

enum AgentSnippetCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case standard
    case specialValues

    var testDescription: String { rawValue }

    var token: String {
        switch self {
        case .standard:
            "gadhd_test_token"
        case .specialValues:
            "gadhd_A-b_C"
        }
    }

    var url: String {
        switch self {
        case .standard:
            "http://127.0.0.1:4817/mcp"
        case .specialValues:
            "http://127.0.0.1:9/mcp?client=local"
        }
    }
}
