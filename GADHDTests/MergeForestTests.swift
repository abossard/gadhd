import Foundation
import Testing
@testable import GADHD

@Suite("Merge forest, counts, and presentation")
struct MergeForestTests {
    @Test(arguments: [1, 7, 42, 99, 2026])
    func fixedSeedSequencesPreserveForestAndCountInvariants(_ seed: UInt64) throws {
        let ids = (0..<8).map { "item-\($0)" }
        var generator = SeededGenerator(seed: seed)
        var incremental = MergeForest()
        var accepted: [ForestOperation] = []

        for _ in 0..<100 {
            let operation = randomOperation(ids: ids, using: &generator)
            let next: MergeForest
            do {
                next = try operation.apply(to: incremental)
            } catch {
                continue
            }

            switch operation {
            case .merge(let lower, _):
                #expect(try next.release(lower: lower) == incremental)
            case .promote(let member, let lead):
                #expect(try next.promote(member: lead, lead: member) == incremental)
            case .release:
                break
            }

            incremental = next
            accepted.append(operation)
            for id in ids {
                let root = incremental.root(of: id)
                #expect(!incremental.isHidden(root))
            }
        }

        var replayed = MergeForest()
        for operation in accepted {
            replayed = try operation.apply(to: replayed)
        }
        #expect(replayed == incremental)

        let counts = Dictionary(
            uniqueKeysWithValues: ids.enumerated().map { index, id in
                (
                    id,
                    ItemCounts(
                        act: index + 1,
                        unAct: index + 2,
                        defer: index + 3,
                        forget: index + 4,
                        unforget: index + 5,
                        done: index + 6,
                        reopen: index + 7,
                        agent: index + 8
                    )
                )
            }
        )
        let rolled = QueuePresentation.rolledUpCounts(counts, in: incremental)
        #expect(
            rolled.values.reduce(ItemCounts.zero) { $0.adding($1) }
                == counts.values.reduce(ItemCounts.zero) { $0.adding($1) }
        )
        #expect(rolled.keys.allSatisfy { !incremental.isHidden($0) })
    }

    @Test(arguments: MergeRejectionCase.allCases)
    func rejectsInvalidForestChanges(_ testCase: MergeRejectionCase) {
        #expect(throws: testCase.expectedError) {
            _ = try testCase.operation.apply(to: MergeForest(mergedInto: testCase.edges))
        }
    }

    @Test
    func listsAllAndDirectDescendantsInStableOrder() {
        let forest = MergeForest(
            mergedInto: [
                "child-b": "member",
                "child-a": "member",
                "member": "lead"
            ]
        )
        #expect(forest.members(of: "lead") == ["child-a", "child-b", "member"])
        #expect(forest.directMembers(of: "lead") == ["member"])
        #expect(forest.members(of: "member") == ["child-a", "child-b"])
        #expect(forest.directMembers(of: "member") == ["child-a", "child-b"])
    }

    @Test(arguments: MergeLifecycleAction.allCases)
    func rejectsLifecycleActionsOnHiddenMembers(_ action: MergeLifecycleAction) {
        let forest = MergeForest(mergedInto: ["member": "lead"])
        #expect(throws: MergeLifecycleError.hiddenMember(action)) {
            try forest.validate(action, on: "member")
        }
    }

    @Test(arguments: [AutodoLifecycleState.idle, .acting, .deferred, .forgotten, .done])
    func rejectsOnlyActingItemsAsMergeMembers(_ lifecycle: AutodoLifecycleState) throws {
        var task = testWorkTask(id: "member")
        task.lifecycle = lifecycle

        if lifecycle == .acting {
            #expect(throws: MergeLifecycleError.mergeWhileActing) {
                try MergeForest.validateMerge(of: task)
            }
        } else {
            try MergeForest.validateMerge(of: task)
        }
    }

    @Test(arguments: [false, true])
    func hidesMembersAndUsesMemberAttentionForLead(_ leadHasAttention: Bool) throws {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        var lead = testWorkTask(id: "lead", title: "Lead")
        var member = testWorkTask(id: "member", title: "Member needle")
        member.mergedInto = lead.id

        let ownAttention = AttentionSignal(
            externalEventID: "lead-alert",
            kind: .newComment,
            actorLogin: "lead",
            preview: "Lead alert",
            deepLinkURL: URL(string: "https://example.com/lead")!,
            occurredAt: base.addingTimeInterval(60)
        )
        let memberAttention = AttentionSignal(
            externalEventID: "member-alert",
            kind: .changesRequested,
            actorLogin: "member",
            preview: "Member alert",
            deepLinkURL: URL(string: "https://example.com/member")!,
            occurredAt: base
        )
        lead.attention = leadHasAttention ? ownAttention : nil
        member.attention = memberAttention

        let presentation = QueuePresentation(items: [lead, member])
        let shown = try #require(presentation.displayedItems.first)
        #expect(shown.id == lead.id)
        #expect(
            shown.attention?.externalEventID
                == (leadHasAttention ? ownAttention.externalEventID : memberAttention.externalEventID)
        )
        #expect(presentation.displayedItems.count == 1)
        #expect(presentation.memberItems(of: lead.id).map(\.id) == [member.id])
        #expect(presentation.surgedItems().map(\.id) == [lead.id])
        #expect(presentation.streamItems(pinnedIDs: []).isEmpty)

        let match = try #require(
            QueuePresentation.searchMatches(in: [lead, member], query: "needle").first
        )
        #expect(match.matchedTaskID == member.id)
        #expect(match.leadID == lead.id)
        #expect(
            QueuePresentation.visibleItems(
                from: [lead, member],
                filters: .initial,
                query: "needle"
            ).map(\.id) == [lead.id]
        )
    }
}

enum ForestOperation: Equatable {
    case merge(lower: String, lead: String)
    case release(lower: String)
    case promote(member: String, lead: String)

    func apply(to forest: MergeForest) throws -> MergeForest {
        switch self {
        case .merge(let lower, let lead):
            return try forest.merge(lower: lower, lead: lead)
        case .release(let lower):
            return try forest.release(lower: lower)
        case .promote(let member, let lead):
            return try forest.promote(member: member, lead: lead)
        }
    }
}

struct MergeRejectionCase: Sendable, CustomTestStringConvertible {
    let name: String
    let edges: [String: String]
    let operation: ForestOperation
    let expectedError: MergeError

    var testDescription: String { name }

    static var allCases: [MergeRejectionCase] {
        [
            MergeRejectionCase(
                name: "self merge",
                edges: [:],
                operation: .merge(lower: "a", lead: "a"),
                expectedError: .selfMerge
            ),
            MergeRejectionCase(
                name: "already merged",
                edges: ["a": "b"],
                operation: .merge(lower: "a", lead: "c"),
                expectedError: .alreadyMerged
            ),
            MergeRejectionCase(
                name: "cycle",
                edges: ["a": "b"],
                operation: .merge(lower: "b", lead: "a"),
                expectedError: .cycle
            ),
            MergeRejectionCase(
                name: "release root",
                edges: [:],
                operation: .release(lower: "a"),
                expectedError: .notAMember
            ),
            MergeRejectionCase(
                name: "promote wrong direct lead",
                edges: ["a": "b", "b": "c"],
                operation: .promote(member: "a", lead: "c"),
                expectedError: .notAMember
            ),
            MergeRejectionCase(
                name: "promote over hidden lead",
                edges: ["a": "b", "b": "c"],
                operation: .promote(member: "a", lead: "b"),
                expectedError: .leadIsNotRoot
            )
        ]
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

private func randomOperation(
    ids: [String],
    using generator: inout SeededGenerator
) -> ForestOperation {
    let first = Int(generator.next() % UInt64(ids.count))
    var second = Int(generator.next() % UInt64(ids.count))
    if second == first {
        second = (second + 1) % ids.count
    }

    switch generator.next() % 3 {
    case 0:
        return .merge(lower: ids[first], lead: ids[second])
    case 1:
        return .release(lower: ids[first])
    default:
        return .promote(member: ids[first], lead: ids[second])
    }
}
