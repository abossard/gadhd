import Foundation
import Testing
@testable import GADHD

@Suite("Local HTTP Event Ingestion API (loopback E2E)")
@MainActor
struct LocalEventAPITests {
    @Test
    func ingestsSignalsWakesDeferredKeepsForgottenSilentAndBlocksBrowserOriginCSRF() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gadhd-api-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("api-e2e.sqlite").path
        let graphStore = try SQLiteGraphStore(path: dbPath)
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: graphStore,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            deferDelayProvider: FixedDeferDelayProvider(seconds: 86_400),
            workspaceLauncher: StubWorkspaceLauncher()
        )

        let server = LocalEventAPIServer(handler: model)
        let port = try await server.start(port: 0)
        defer { server.stop() }
        #expect(port > 0)

        let baseURL = URL(string: "http://127.0.0.1:\(port)")!
        let session = URLSession(configuration: .ephemeral)

        // 1. Health endpoint reports bound port and exchangeable dbPath
        let (healthData, healthResp) = try await session.data(from: baseURL.appendingPathComponent("v1/health"))
        #expect((healthResp as? HTTPURLResponse)?.statusCode == 200)
        let healthObj = try JSONSerialization.jsonObject(with: healthData) as? [String: Any]
        #expect(healthObj?["status"] as? String == "ok")
        #expect(healthObj?["dbPath"] as? String == dbPath)

        // 2. Push two external items via POST /v1/signals (mail + local file)
        let batchPayload = """
        [
          {
            "type": "upsert",
            "id": "ext:mail:100",
            "sourceID": "mail:graph",
            "title": "Review security questionnaire from Finance",
            "url": "https://outlook.office.com/mail/100",
            "labels": ["mail", "finance"]
          },
          {
            "type": "upsert",
            "id": "ext:file:200",
            "sourceID": "files:fsevents",
            "title": "Finish RFC draft notes.md",
            "labels": ["docs"]
          }
        ]
        """
        var upsertReq = URLRequest(url: baseURL.appendingPathComponent("v1/signals"))
        upsertReq.httpMethod = "POST"
        upsertReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        upsertReq.httpBody = Data(batchPayload.utf8)

        let (upsertData, upsertResp) = try await session.data(for: upsertReq)
        #expect((upsertResp as? HTTPURLResponse)?.statusCode == 200)
        let upsertObj = try JSONSerialization.jsonObject(with: upsertData) as? [String: Any]
        #expect(upsertObj?["ingested"] as? Int == 2)
        #expect(model.tasks.count == 2)

        // 3. Defer mail:100 and Forget file:200
        model.deferTask(taskID: "ext:mail:100")
        model.forgetTask(taskID: "ext:file:200")
        #expect(model.deferredTasks.map(\.id) == ["ext:mail:100"])
        #expect(model.forgottenTasks.map(\.id) == ["ext:file:200"])

        // 4. Push incoming comments via alias POST /v1/events to BOTH items:
        //    - mail:100 (Deferred) MUST wake up into Idle/Surged with direct comment link!
        //    - file:200 (Forgotten) MUST stay completely silent in Forgotten!
        let commentPayload = """
        [
          {
            "type": "comment",
            "taskID": "ext:mail:100",
            "eventID": "mail-reply-1",
            "author": "CFO Office",
            "authorKind": "human",
            "preview": "Updated answers attached",
            "url": "https://outlook.office.com/mail/100#reply-1"
          },
          {
            "type": "comment",
            "taskID": "ext:file:200",
            "eventID": "file-comment-1",
            "author": "Peer",
            "authorKind": "human",
            "preview": "Edited section 2",
            "url": "file:///tmp/notes.md"
          }
        ]
        """
        var eventReq = URLRequest(url: baseURL.appendingPathComponent("v1/events"))
        eventReq.httpMethod = "POST"
        eventReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        eventReq.httpBody = Data(commentPayload.utf8)

        let (_, eventResp) = try await session.data(for: eventReq)
        #expect((eventResp as? HTTPURLResponse)?.statusCode == 200)

        let mailTask = try #require(model.tasks.first { $0.id == "ext:mail:100" })
        #expect(mailTask.lifecycle == .idle)
        #expect(mailTask.deferUntil == nil)
        #expect(mailTask.attention?.deepLinkURL.absoluteString == "https://outlook.office.com/mail/100#reply-1")

        let fileTask = try #require(model.tasks.first { $0.id == "ext:file:200" })
        #expect(fileTask.lifecycle == .forgotten)
        #expect(fileTask.attention == nil)

        // 5. Cross-origin browser CSRF POST MUST be rejected with 403 Forbidden
        var csrfReq = URLRequest(url: baseURL.appendingPathComponent("v1/signals"))
        csrfReq.httpMethod = "POST"
        csrfReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        csrfReq.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        csrfReq.httpBody = Data(#"{"type":"upsert","id":"ext:evil:1","title":"Should not ingest"}"#.utf8)

        let (_, csrfResp) = try await session.data(for: csrfReq)
        #expect((csrfResp as? HTTPURLResponse)?.statusCode == 403)
        #expect(!model.tasks.contains { $0.id == "ext:evil:1" })

        // 6. GET /v1/tasks?state=idle returns only mail:100
        let (tasksData, tasksResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/v1/tasks?state=idle")!)
        #expect((tasksResp as? HTTPURLResponse)?.statusCode == 200)
        let tasksObj = try JSONSerialization.jsonObject(with: tasksData) as? [String: Any]
        #expect(tasksObj?["count"] as? Int == 1)

        // 7. Malformed JSON returns 400; unknown route returns 404
        var badReq = URLRequest(url: baseURL.appendingPathComponent("v1/signals"))
        badReq.httpMethod = "POST"
        badReq.httpBody = Data("{not-json".utf8)
        let (_, badResp) = try await session.data(for: badReq)
        #expect((badResp as? HTTPURLResponse)?.statusCode == 400)

        let (_, notFoundResp) = try await session.data(from: baseURL.appendingPathComponent("v1/unknown"))
        #expect((notFoundResp as? HTTPURLResponse)?.statusCode == 404)
    }

    @Test
    func ingestsBurstOf250ExternalSignalsOverHTTPIntoExchangeableDB() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gadhd-api-burst-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("burst-250.sqlite").path
        let graphStore = try SQLiteGraphStore(path: dbPath)
        let model = GADHDAppModel(
            manifestStore: MemoryManifestStore(manifest: .initial),
            graphStore: graphStore,
            accountSession: StubAccountSession(),
            githubClient: DelayedGitHubClient(items: []),
            adoSession: StubAzureDevOpsSession(),
            workspaceLauncher: StubWorkspaceLauncher()
        )

        let server = LocalEventAPIServer(handler: model)
        let port = try await server.start(port: 0)
        defer { server.stop() }

        let items: [[String: Any]] = (0..<250).map { idx in
            [
                "type": "upsert",
                "id": "ext:burst:\(idx)",
                "sourceID": "webhook:ci",
                "title": "Burst event \(idx)",
                "labels": ["ci"]
            ]
        }
        let body = try JSONSerialization.data(withJSONObject: items)
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/signals")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (respData, resp) = try await URLSession(configuration: .ephemeral).data(for: req)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        let obj = try JSONSerialization.jsonObject(with: respData) as? [String: Any]
        #expect(obj?["ingested"] as? Int == 250)
        #expect(model.tasks.count == 250)

        await model.flushPendingWrites()
        let reopened = try SQLiteGraphStore(path: dbPath)
        #expect(try await reopened.loadTasks().count == 250)
    }
}
