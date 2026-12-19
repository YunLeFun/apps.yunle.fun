import CryptoKit
import Foundation
import Network
import XCTest
@testable import YunleFun

final class LocalGameServerTests: XCTestCase {
    private let entryJS = Data("console.log('offline-entry');".utf8)
    private let entryCSS = Data("body{margin:0;}".utf8)
    private let extraJS = Data("export const ok = true;".utf8)

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeStore() throws -> (NativeGameOfflineStore, URL, NativeGameResourceManifest, [String: Data]) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-game-server-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let resources: [NativeGameResourceManifest.Resource] = [
            .init(url: URL(string: "https://play.yunle.fun/_nuxt/entry.Test.js")!,
                  sha256: sha256(entryJS), byteCount: entryJS.count, contentType: "text/javascript", required: true),
            .init(url: URL(string: "https://play.yunle.fun/_nuxt/entry.Test.css")!,
                  sha256: sha256(entryCSS), byteCount: entryCSS.count, contentType: "text/css", required: true),
            .init(url: URL(string: "https://play.yunle.fun/_nuxt/chunk.Test.js")!,
                  sha256: sha256(extraJS), byteCount: extraJS.count, contentType: "text/javascript", required: true),
        ]
        let manifest = NativeGameResourceManifest(
            schemaVersion: 1,
            gameId: "chaos-athletics",
            version: String(repeating: "b", count: 64),
            generatedAt: "2026-12-19T12:00:00.000Z",
            totalBytes: resources.reduce(0) { $0 + $1.byteCount },
            resources: resources,
            offlineShell: .init(entryScript: "/_nuxt/entry.Test.js", entryStyles: ["/_nuxt/entry.Test.css"])
        )
        let files: [String: Data] = [
            "/_nuxt/entry.Test.js": entryJS,
            "/_nuxt/entry.Test.css": entryCSS,
            "/_nuxt/chunk.Test.js": extraJS,
        ]
        return (NativeGameOfflineStore(rootDirectory: dir), dir, manifest, files)
    }

    func testOfflineStorePersistsVerifiesShellAndRejectsTamperingOrTraversal() async throws {
        let (store, dir, manifest, files) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        var tampered = files
        tampered["/_nuxt/chunk.Test.js"] = Data("corrupted!".utf8)
        do {
            try await store.save(manifest: manifest, files: tampered)
            XCTFail("Expected integrity error for tampered file")
        } catch {
            // Expected
        }

        try await store.save(manifest: manifest, files: files)
        let ready = await store.readyGameIDs()
        XCTAssertEqual(ready, ["chaos-athletics"])

        let asset = await store.file(forPath: "/_nuxt/entry.Test.js", gameID: "chaos-athletics")
        XCTAssertEqual(asset?.data, entryJS)
        XCTAssertEqual(asset?.contentType, "text/javascript")

        let traversal = await store.file(forPath: "/_nuxt/../bundle-v1.json", gameID: "chaos-athletics")
        XCTAssertNil(traversal)

        let rawShellData = await store.shellHTML(for: "chaos-athletics")
        let shellData = try XCTUnwrap(rawShellData)
        let shell = String(decoding: shellData, as: UTF8.self)
        XCTAssertTrue(shell.contains("/_nuxt/entry.Test.js"))
        XCTAssertTrue(shell.contains("/_nuxt/entry.Test.css"))
        XCTAssertTrue(shell.contains("data-ssr=\"false\""))

        await store.remove(gameID: "chaos-athletics")
        let afterRemove = await store.readyGameIDs()
        XCTAssertTrue(afterRemove.isEmpty)
    }

    @MainActor
    func testLoopbackServerServesVerifiedAssetsAndRejectsLanWebSocket() async throws {
        let (store, dir, manifest, files) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await store.save(manifest: manifest, files: files)

        let server = LocalGameServer()
        defer { server.stop() }
        let session = try await server.startLoopback(gameID: "chaos-athletics", store: store)
        XCTAssertEqual(LocalGameServer.activeLoopbackOrigin, session.loopbackOrigin)

        let config = URLSessionConfiguration.ephemeral
        let urlSession = URLSession(configuration: config)
        defer { urlSession.invalidateAndCancel() }

        let (jsData, jsResp) = try await urlSession.data(from: session.loopbackOrigin.appendingPathComponent("_nuxt/entry.Test.js"))
        XCTAssertEqual((jsResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(jsData, entryJS)

        for route in ["games/chaos-athletics/local", "games/chaos-athletics/party"] {
            let (htmlData, htmlResp) = try await urlSession.data(from: session.loopbackOrigin.appendingPathComponent(route))
            XCTAssertEqual((htmlResp as? HTTPURLResponse)?.statusCode, 200, route)
            XCTAssertTrue(String(decoding: htmlData, as: UTF8.self).contains("/_nuxt/entry.Test.js"), route)
        }

        let (_, missingResp) = try await urlSession.data(from: session.loopbackOrigin.appendingPathComponent("games/chaos-athletics/lan-controller"))
        XCTAssertEqual((missingResp as? HTTPURLResponse)?.statusCode, 404)

        let (_, traversalResp) = try await urlSession.data(from: session.loopbackOrigin.appendingPathComponent("bundle-v1.json"))
        XCTAssertEqual((traversalResp as? HTTPURLResponse)?.statusCode, 404)
    }

    @MainActor
    func testLanServerWebSocketAuthAndRelay() async throws {
        let (store, dir, manifest, files) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await store.save(manifest: manifest, files: files)

        let server = LocalGameServer()
        defer { server.stop() }
        let session = try await server.startLanParty(
            gameID: "chaos-athletics",
            store: store,
            lanIPOverride: "127.0.0.1",
            bindHostOverride: "127.0.0.1",
            preferredPort: 0
        )
        let token = try XCTUnwrap(session.hostToken)

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }

        // Controller page loads cleanly over HTTP
        let (ctlHTML, ctlResp) = try await urlSession.data(from: try XCTUnwrap(session.controllerJoinURL))
        XCTAssertEqual((ctlResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: ctlHTML, as: UTF8.self).contains("/_nuxt/entry.Test.js"))

        // Unauthorized host upgrade is rejected with 403
        let unauthorized = try await rawHTTPUpgrade(port: session.port, path: "/lan-ws?role=host&token=wrong")
        XCTAssertTrue(unauthorized.contains("403 Forbidden"), unauthorized)

        // Authorized host + client relay end-to-end
        let hostWS = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(session.port)/lan-ws?role=host&token=\(token)")!)
        let clientWS = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(session.port)/lan-ws?role=client")!)
        hostWS.resume()
        try await Task.sleep(nanoseconds: 100_000_000)
        clientWS.resume()

        let peerOpen = try await receiveJSON(from: hostWS)
        XCTAssertEqual(peerOpen["kind"] as? String, "peer-open")
        let peerId = try XCTUnwrap(peerOpen["peerId"] as? String)

        // Verify Ping/Pong keeps alive
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            clientWS.sendPing { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }

        // Client -> Host
        try await clientWS.send(.string(#"{"type":"join","displayName":"测试手机"}"#))
        let forwarded = try await receiveJSON(from: hostWS)
        XCTAssertEqual(forwarded["kind"] as? String, "peer-message")
        XCTAssertEqual(forwarded["peerId"] as? String, peerId)
        XCTAssertEqual((forwarded["payload"] as? [String: Any])?["displayName"] as? String, "测试手机")

        // Host -> Client (send)
        try await hostWS.send(.string(#"{"kind":"send","peerId":"\#(peerId)","payload":{"type":"error","message":"ok"}}"#))
        let reply = try await receiveJSON(from: clientWS)
        XCTAssertEqual(reply["type"] as? String, "error")
        XCTAssertEqual(reply["message"] as? String, "ok")

        // Client disconnect -> Host receives peer-close
        clientWS.cancel(with: .normalClosure, reason: nil)
        let closed = try await receiveJSON(from: hostWS)
        XCTAssertEqual(closed["kind"] as? String, "peer-close")
        XCTAssertEqual(closed["peerId"] as? String, peerId)
        hostWS.cancel(with: .normalClosure, reason: nil)
    }

    private func receiveJSON(from task: URLSessionWebSocketTask) async throws -> [String: Any] {
        let message = try await task.receive()
        switch message {
        case .string(let text):
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        default:
            throw URLError(.cannotDecodeContentData)
        }
    }

    private func rawHTTPUpgrade(port: UInt16, path: String) async throws -> String {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { connection.cancel() }
        let queue = DispatchQueue(label: "test.raw.ws")
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let finish: (Result<String, Error>) -> Void = { result in
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }
            connection.stateUpdateHandler = { state in
                if case .ready = state {
                    let req = "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
                    connection.send(content: Data(req.utf8), completion: .contentProcessed { error in
                        if let error { finish(.failure(error)); return }
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, err in
                            if let err { finish(.failure(err)) }
                            else { finish(.success(String(decoding: data ?? Data(), as: UTF8.self))) }
                        }
                    })
                } else if case .failed(let error) = state {
                    finish(.failure(error))
                }
            }
            connection.start(queue: queue)
        }
    }
}
