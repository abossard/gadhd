import Foundation
import Testing
@testable import GADHD

@Suite("Agent grants and tool catalog")
@MainActor
struct AgentCatalogAndRegistryTests {
    @Test(arguments: AgentOperationCase.allCases)
    func enforcesScopeAndRevocationForEveryOperation(_ testCase: AgentOperationCase) async {
        let port = StubAgentCommandPort()
        let operations = AgentOperations(port: port)
        let deniedGrant = agentGrant(scopes: [])

        await expectAgentError(
            .scopeDenied(testCase.operation.scope)
        ) {
            try await operations.perform(
                testCase.operation,
                as: deniedGrant
            )
        }

        let allowedGrant = agentGrant(scopes: [testCase.operation.scope])
        do {
            _ = try await operations.perform(
                testCase.operation,
                as: allowedGrant
            )
        } catch {
            Issue.record("Allowed operation failed: \(error)")
        }

        var revoked = allowedGrant
        revoked.revokedAt = Date(timeIntervalSince1970: 1_780_000_000)
        await expectAgentError(.grantRevoked) {
            try await operations.perform(
                testCase.operation,
                as: revoked
            )
        }
    }

    @Test
    func mintsHashesLooksUpTouchesAndRevokesTokens() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let registry = AgentRegistry(randomBytes: { count in
            (0..<count).map { UInt8($0) }
        })
        let minted = try registry.mint(
            name: "Claude",
            scopes: [.read, .lifecycle, .merge],
            confirmScopes: [.read, .lifecycle, .work],
            now: now
        )

        #expect(minted.token.hasPrefix("gadhd_"))
        #expect(minted.token.dropFirst("gadhd_".count).count == 43)
        #expect(minted.grant.tokenHash == AgentRegistry.hash(minted.token))
        #expect(minted.grant.confirmScopes == [.lifecycle])
        #expect(registry.grant(for: minted.token, in: [minted.grant]) == minted.grant)
        #expect(registry.grant(for: "wrong", in: [minted.grant]) == nil)

        let touched = registry.touch(minted.grant, at: now.addingTimeInterval(30))
        #expect(touched.lastUsedAt == now.addingTimeInterval(30))
        let updated = registry.update(
            touched,
            scopes: [.read, .merge],
            confirmScopes: [.lifecycle, .merge]
        )
        #expect(updated.scopes == [.read, .merge])
        #expect(updated.confirmScopes == [.merge])

        let revoked = registry.revoke(updated, at: now.addingTimeInterval(60))
        #expect(revoked.revokedAt == now.addingTimeInterval(60))
        #expect(registry.grant(for: minted.token, in: [revoked]) == nil)
    }

    @Test
    func manifestStoresOnlyGrantHashAndLoadsOldJSONWithoutAgents() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let registry = AgentRegistry(randomBytes: { _ in
            Array(repeating: 7, count: 32)
        })
        let minted = try registry.mint(
            name: "Claude",
            scopes: [.read],
            confirmScopes: [],
            now: now
        )
        let manifest = AppManifest(agents: [minted.grant])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let json = String(
            data: try encoder.encode(manifest),
            encoding: .utf8
        ) ?? ""

        #expect(json.contains(minted.grant.tokenHash))
        #expect(!json.contains(minted.token))
        #expect(!json.contains("\"token\""))

        let oldJSON = """
        {
          "version": 3,
          "githubAccount": null,
          "adoOrganizations": [],
          "filters": {
            "source": "all",
            "state": "open",
            "labels": [],
            "kind": "all",
            "role": "all"
          },
          "preferences": {},
          "pinnedItemIDs": [],
          "adoOrgLastSyncAt": {},
          "baselineSeededScopes": []
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(
            AppManifest.self,
            from: Data(oldJSON.utf8)
        )
        #expect(old.agents.isEmpty)
    }

    @Test
    func catalogHasUniqueSaneSchemasAndFiltersToolsByGrant() {
        let names = AgentToolCatalog.tools.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(names.count == 19)
        #expect(Set(names) == Set(AgentToolCase.allCases.map { $0.operation.toolName }))

        for tool in AgentToolCatalog.tools {
            #expect(!tool.description.isEmpty)
            #expect(tool.description.split(separator: " ").count <= 25)
            #expect(!tool.annotations.destructiveHint)
            #expect(!tool.annotations.openWorldHint)
            #expect(
                tool.annotations.idempotentHint
                    == (tool.scope != .read)
            )
            guard case .object(let schema) = tool.inputSchema,
                  case .string("object")? = schema["type"],
                  case .object(let properties)? = schema["properties"],
                  case .array? = schema["required"],
                  case .bool(false)? = schema["additionalProperties"]
            else {
                Issue.record("Invalid schema for \(tool.name)")
                continue
            }
            #expect(!properties.isEmpty || tool.scope == .undo)
        }

        let grant = agentGrant(scopes: [.read, .work], id: "read-work")
        #expect(
            Set(AgentToolCatalog.visibleTools(for: grant).map(\.name))
                == [
                    "gadhd_list_items",
                    "gadhd_get_item",
                    "gadhd_read_counts",
                    "gadhd_record_work"
                ]
        )
        var revoked = grant
        revoked.revokedAt = Date()
        #expect(AgentToolCatalog.visibleTools(for: revoked).isEmpty)
    }

    @Test(arguments: AgentToolCase.allCases)
    func decodesEveryToolIntoTheExactOperation(_ testCase: AgentToolCase) throws {
        let decoded = try AgentToolCatalog.decode(
            toolName: testCase.operation.toolName,
            arguments: testCase.arguments
        )
        #expect(decoded == testCase.operation)
    }
}

struct AgentOperationCase: Sendable, CustomTestStringConvertible {
    let operation: AgentOperation

    var testDescription: String { operation.toolName }

    static var allCases: [AgentOperationCase] {
        [
            AgentOperationCase(operation: .listItems(
                query: nil,
                state: .all,
                source: .all,
                tag: nil,
                folder: nil,
                limit: 50
            )),
            AgentOperationCase(operation: .getItem(id: "item-1")),
            AgentOperationCase(operation: .readCounts(id: nil)),
            AgentOperationCase(operation: .recordWork(
                itemId: "item-1",
                key: "work-1",
                bundle: ItemMetadataBundle(summary: "Work")
            )),
            AgentOperationCase(operation: .attachMetadata(
                itemId: "item-1",
                key: "meta-1",
                bundle: ItemMetadataBundle(tags: ["agent"])
            )),
            AgentOperationCase(operation: .act(itemId: "item-1", key: "act-1")),
            AgentOperationCase(operation: .unAct(itemId: "item-1", key: "unact-1")),
            AgentOperationCase(operation: .defer(itemId: "item-1", key: "defer-1")),
            AgentOperationCase(operation: .forget(itemId: "item-1", key: "forget-1")),
            AgentOperationCase(operation: .unforget(itemId: "item-1", key: "unforget-1")),
            AgentOperationCase(operation: .done(itemId: "item-1", key: "done-1")),
            AgentOperationCase(operation: .reopen(itemId: "item-1", key: "reopen-1")),
            AgentOperationCase(operation: .pin(itemId: "item-1", key: "pin-1")),
            AgentOperationCase(operation: .unpin(itemId: "item-1", key: "unpin-1")),
            AgentOperationCase(operation: .merge(
                itemId: "item-1",
                leadId: "lead",
                key: "merge-1"
            )),
            AgentOperationCase(operation: .release(
                itemId: "member",
                key: "release-1"
            )),
            AgentOperationCase(operation: .makeLead(
                itemId: "member",
                key: "lead-1"
            )),
            AgentOperationCase(operation: .undo(key: "undo-1")),
            AgentOperationCase(operation: .redo(key: "redo-1"))
        ]
    }
}

struct AgentToolCase: Sendable, CustomTestStringConvertible {
    let operation: AgentOperation
    let arguments: JSONValue

    var testDescription: String { operation.toolName }

    static var allCases: [AgentToolCase] {
        [
            AgentToolCase(
                operation: .listItems(
                    query: "needle",
                    state: .open,
                    source: .local,
                    tag: "swift",
                    folder: "/work",
                    limit: 10
                ),
                arguments: .object([
                    "query": .string("needle"),
                    "state": .string("open"),
                    "source": .string("local"),
                    "tag": .string("swift"),
                    "folder": .string("/work"),
                    "limit": .integer(10)
                ])
            ),
            AgentToolCase(
                operation: .getItem(id: "item-1"),
                arguments: .object(["id": .string("item-1")])
            ),
            AgentToolCase(
                operation: .readCounts(id: "item-1"),
                arguments: .object(["id": .string("item-1")])
            ),
            AgentToolCase(
                operation: .recordWork(
                    itemId: "item-1",
                    key: "work-1",
                    bundle: ItemMetadataBundle(
                        sessionId: "session-1",
                        tags: ["swift"],
                        folder: "/work",
                        tokens: ["input": 2],
                        fields: ["branch": "main"],
                        summary: "Worked"
                    )
                ),
                arguments: .object([
                    "itemId": .string("item-1"),
                    "idempotencyKey": .string("work-1"),
                    "sessionId": .string("session-1"),
                    "tags": .array([.string("swift")]),
                    "folder": .string("/work"),
                    "tokens": .object(["input": .integer(2)]),
                    "fields": .object(["branch": .string("main")]),
                    "summary": .string("Worked")
                ])
            ),
            AgentToolCase(
                operation: .attachMetadata(
                    itemId: "item-1",
                    key: "meta-1",
                    bundle: ItemMetadataBundle(tags: ["agent"])
                ),
                arguments: .object([
                    "itemId": .string("item-1"),
                    "idempotencyKey": .string("meta-1"),
                    "tags": .array([.string("agent")])
                ])
            ),
            keyedToolCase(.act(itemId: "item-1", key: "act-1"), item: "item-1", key: "act-1"),
            keyedToolCase(.unAct(itemId: "item-1", key: "un-act-1"), item: "item-1", key: "un-act-1"),
            keyedToolCase(.defer(itemId: "item-1", key: "defer-1"), item: "item-1", key: "defer-1"),
            keyedToolCase(.forget(itemId: "item-1", key: "forget-1"), item: "item-1", key: "forget-1"),
            keyedToolCase(.unforget(itemId: "item-1", key: "unforget-1"), item: "item-1", key: "unforget-1"),
            keyedToolCase(.done(itemId: "item-1", key: "done-1"), item: "item-1", key: "done-1"),
            keyedToolCase(.reopen(itemId: "item-1", key: "reopen-1"), item: "item-1", key: "reopen-1"),
            keyedToolCase(.pin(itemId: "item-1", key: "pin-1"), item: "item-1", key: "pin-1"),
            keyedToolCase(.unpin(itemId: "item-1", key: "unpin-1"), item: "item-1", key: "unpin-1"),
            AgentToolCase(
                operation: .merge(
                    itemId: "item-1",
                    leadId: "lead",
                    key: "merge-1"
                ),
                arguments: .object([
                    "itemId": .string("item-1"),
                    "leadId": .string("lead"),
                    "idempotencyKey": .string("merge-1")
                ])
            ),
            keyedToolCase(.release(itemId: "member", key: "release-1"), item: "member", key: "release-1"),
            keyedToolCase(.makeLead(itemId: "member", key: "lead-1"), item: "member", key: "lead-1"),
            AgentToolCase(
                operation: .undo(key: "undo-1"),
                arguments: .object(["idempotencyKey": .string("undo-1")])
            ),
            AgentToolCase(
                operation: .redo(key: "redo-1"),
                arguments: .object(["idempotencyKey": .string("redo-1")])
            )
        ]
    }

    static func keyedToolCase(
        _ operation: AgentOperation,
        item: String,
        key: String
    ) -> AgentToolCase {
        AgentToolCase(
            operation: operation,
            arguments: .object([
                "itemId": .string(item),
                "idempotencyKey": .string(key)
            ])
        )
    }
}

@MainActor
private final class StubAgentCommandPort: AgentCommandPort {
    var tasks = [
        testWorkTask(id: "item-1"),
        testWorkTask(id: "lead"),
        mergedTask(id: "member", into: "lead")
    ]
    var counts: [String: ItemCounts] = [:]
    var keys = Set<String>()
    var pending: [PendingAgentAction] = []

    var agentTasks: [WorkTask] { tasks }
    var agentCounts: [String: ItemCounts] { counts }

    func agentMetadata(
        forTaskIDs taskIDs: [String]
    ) async throws -> [String: ItemMetadataBundle] {
        Dictionary(
            uniqueKeysWithValues: taskIDs.map { ($0, ItemMetadataBundle.empty) }
        )
    }

    func agentLines(
        forTaskID taskID: String
    ) async throws -> [AutodoLine] { [] }

    func agentRecentEvents(
        forTaskID taskID: String,
        limit: Int
    ) async throws -> [AgentRecentEvent] { [] }

    func agentEventExists(
        agentID: String,
        key: String
    ) async throws -> Bool {
        keys.contains("\(agentID):\(key)")
    }

    func executeAgentOperation(
        _ operation: AgentOperation,
        agentID: String,
        at now: Date
    ) async throws -> GraphEventAppendResult {
        guard let key = operation.idempotencyKey else {
            return .appended
        }
        let value = "\(agentID):\(key)"
        if keys.contains(value) { return .duplicate }
        keys.insert(value)
        if let itemID = operation.itemID {
            counts[itemID] = (counts[itemID] ?? .zero).adding(
                ItemCounts(agent: 1)
            )
        }
        return .appended
    }

    func agentPendingAction(
        agentID: String,
        operation: AgentOperation,
        at now: Date
    ) -> PendingAgentAction? {
        pending.first {
            $0.agentID == agentID
                && $0.operation == operation
                && now.timeIntervalSince($0.createdAt) < 600
        }
    }

    func queueAgentPendingAction(
        _ action: PendingAgentAction
    ) -> PendingAgentAction {
        pending.append(action)
        return action
    }
}

private func mergedTask(id: String, into leadID: String) -> WorkTask {
    var task = testWorkTask(id: id)
    task.mergedInto = leadID
    return task
}

private func agentGrant(
    scopes: Set<AgentScope>,
    id: String = UUID().uuidString
) -> AgentGrant {
    AgentGrant(
        id: id,
        name: "Test agent",
        tokenHash: String(repeating: "a", count: 64),
        scopes: scopes,
        createdAt: Date(timeIntervalSince1970: 1_780_000_000)
    )
}

@MainActor
private func expectAgentError(
    _ expected: AgentOperationError,
    operation: @MainActor () async throws -> AgentOutcome
) async {
    do {
        _ = try await operation()
        Issue.record("Expected \(expected), but the operation succeeded.")
    } catch let error as AgentOperationError {
        #expect(error == expected)
    } catch {
        Issue.record("Expected AgentOperationError, got \(error)")
    }
}

