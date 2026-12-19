import CryptoKit
import Darwin
import Foundation
import Network
import os
import UIKit

enum LocalGameServerError: LocalizedError {
    case bundleMissing
    case noLanInterface
    case startFailed(String)

    var errorDescription: String? {
        switch self {
        case .bundleMissing:
            return "请先下载离线游戏包，再开启断网或局域网游玩。"
        case .noLanInterface:
            return "未检测到可用的局域网 IP。请将 iPad 连接到同一 Wi-Fi 或开启个人热点后重试。"
        case .startFailed(let detail):
            return "本地游戏服务启动失败：\(detail)"
        }
    }
}

/// Unified loopback offline HTTP server and LAN Party HTTP + RFC 6455 WebSocket relay.
/// Swift carries zero game rules — it strictly serves verified static files and relays JSON frames.
@MainActor
final class LocalGameServer {
    enum Mode: Equatable {
        case loopback(gameID: String)
        case lanParty(gameID: String)
    }

    struct ActiveSession: Equatable {
        let mode: Mode
        let gameID: String
        let port: UInt16
        let loopbackOrigin: URL
        let lanOrigin: URL?
        let hostToken: String?
        let controllerJoinURL: URL?
    }

    static let shared = LocalGameServer()
    static let preferredPort: UInt16 = 18148
    private nonisolated static let activeOriginLock = OSAllocatedUnfairLock<URL?>(initialState: nil)
    nonisolated static var activeLoopbackOrigin: URL? {
        get { activeOriginLock.withLock { $0 } }
        set { activeOriginLock.withLock { $0 = newValue } }
    }

    private(set) var session: ActiveSession?
    private let queue = DispatchQueue(label: "fun.yunle.apps.local-game-server")
    private var core: ServerCore?
    private var managesIdleTimer = false

    init() {}

    @discardableResult
    func startLoopback(gameID: String, store: NativeGameOfflineStore) async throws -> ActiveSession {
        if let existing = session, existing.mode == .loopback(gameID: gameID) {
            return existing
        }
        stop()
        guard await store.metadata(for: gameID) != nil else {
            throw LocalGameServerError.bundleMissing
        }
        let result = try await startCore(
            mode: .loopback(gameID: gameID),
            bindHost: "127.0.0.1",
            preferredPort: Self.preferredPort,
            store: store,
            lanIP: nil,
            hostToken: nil
        )
        session = result
        Self.activeLoopbackOrigin = result.loopbackOrigin
        return result
    }

    @discardableResult
    func startLanParty(
        gameID: String,
        store: NativeGameOfflineStore,
        lanIPOverride: String? = nil,
        bindHostOverride: String? = nil,
        preferredPort: UInt16 = LocalGameServer.preferredPort
    ) async throws -> ActiveSession {
        stop()
        guard await store.metadata(for: gameID) != nil else {
            throw LocalGameServerError.bundleMissing
        }
        guard let lanIP = lanIPOverride ?? Self.discoverLanIPv4() else {
            throw LocalGameServerError.noLanInterface
        }
        let hostToken = Self.generateHexToken(byteCount: 32)
        let result = try await startCore(
            mode: .lanParty(gameID: gameID),
            bindHost: bindHostOverride ?? "0.0.0.0",
            preferredPort: preferredPort,
            store: store,
            lanIP: lanIP,
            hostToken: hostToken
        )
        session = result
        Self.activeLoopbackOrigin = result.loopbackOrigin
        if bindHostOverride == nil {
            UIApplication.shared.isIdleTimerDisabled = true
            managesIdleTimer = true
        }
        return result
    }

    func stop() {
        core?.stop()
        core = nil
        session = nil
        Self.activeLoopbackOrigin = nil
        if managesIdleTimer {
            UIApplication.shared.isIdleTimerDisabled = false
            managesIdleTimer = false
        }
    }

    private func startCore(
        mode: Mode,
        bindHost: String,
        preferredPort: UInt16,
        store: NativeGameOfflineStore,
        lanIP: String?,
        hostToken: String?
    ) async throws -> ActiveSession {
        let gameID: String
        let lanEnabled: Bool
        switch mode {
        case .loopback(let id):
            gameID = id
            lanEnabled = false
        case .lanParty(let id):
            gameID = id
            lanEnabled = true
        }

        let coreInstance = ServerCore(
            gameID: gameID,
            lanEnabled: lanEnabled,
            store: store,
            hostToken: hostToken,
            queue: queue
        )
        let port: UInt16
        do {
            port = try await coreInstance.start(bindHost: bindHost, port: preferredPort)
        } catch {
            port = try await coreInstance.start(bindHost: bindHost, port: 0)
        }
        self.core = coreInstance

        let loopbackOrigin = URL(string: "http://127.0.0.1:\(port)/")!
        let lanOrigin = lanIP.flatMap { URL(string: "http://\($0):\(port)/") }
        let joinURL = lanOrigin.map { $0.appendingPathComponent("games/\(gameID)/lan-controller") }
        return ActiveSession(
            mode: mode,
            gameID: gameID,
            port: port,
            loopbackOrigin: loopbackOrigin,
            lanOrigin: lanOrigin,
            hostToken: hostToken,
            controllerJoinURL: joinURL
        )
    }

    static func discoverLanIPv4() -> String? {
        var addresses: [(priority: Int, ip: String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(first) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }

            let name = String(cString: current.pointee.ifa_name)
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST)
            guard result == 0 else { continue }
            let ip = String(cString: buffer)
            guard isPrivateIPv4(ip) else { continue }

            let priority: Int
            if name == "en0" {
                priority = 0
            } else if name == "bridge100" || name == "ap1" {
                priority = 1
            } else if name.hasPrefix("en") {
                priority = 2
            } else {
                priority = 3
            }
            addresses.append((priority, ip))
        }
        return addresses.sorted { $0.priority < $1.priority }.first?.ip
    }

    private static func isPrivateIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 172, (16...31).contains(parts[1]) { return true }
        if parts[0] == 192, parts[1] == 168 { return true }
        return false
    }

    private static func generateHexToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Internal NWListener HTTP + RFC 6455 Hub

private final class ServerCore: @unchecked Sendable {
    private let gameID: String
    private let lanEnabled: Bool
    private let store: NativeGameOfflineStore
    private let hostToken: String?
    private let queue: DispatchQueue
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: ConnectionHandler] = [:]
    private weak var hostSocket: ConnectionHandler?
    private var clientSockets: [String: ConnectionHandler] = [:]
    private static let maxClients = 24

    init(
        gameID: String,
        lanEnabled: Bool,
        store: NativeGameOfflineStore,
        hostToken: String?,
        queue: DispatchQueue
    ) {
        self.gameID = gameID
        self.lanEnabled = lanEnabled
        self.store = store
        self.hostToken = hostToken
        self.queue = queue
    }

    func start(bindHost: String, port: UInt16) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort = port == 0 ? NWEndpoint.Port.any : (NWEndpoint.Port(rawValue: port) ?? .any)
        if bindHost == "127.0.0.1" {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        } else {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.any), port: nwPort)
        }
        let listener = try NWListener(using: params)
        self.listener = listener

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let finish: (Result<UInt16, Error>) -> Void = { result in
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    if let assigned = listener?.port?.rawValue {
                        finish(.success(assigned))
                    } else {
                        finish(.failure(LocalGameServerError.startFailed("端口分配失败")))
                    }
                case .failed(let error):
                    finish(.failure(LocalGameServerError.startFailed(error.localizedDescription)))
                case .cancelled:
                    finish(.failure(LocalGameServerError.startFailed("服务已取消")))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] nwConnection in
                self?.accept(nwConnection)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            let all = Array(self.connections.values)
            self.connections.removeAll()
            self.clientSockets.removeAll()
            self.hostSocket = nil
            for handler in all {
                handler.close()
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        let handler = ConnectionHandler(connection: connection, core: self, queue: queue)
        connections[ObjectIdentifier(handler)] = handler
        handler.start()
    }

    fileprivate func unregister(_ handler: ConnectionHandler) {
        connections.removeValue(forKey: ObjectIdentifier(handler))
        if hostSocket === handler {
            hostSocket = nil
        }
        if let peerId = handler.peerId {
            clientSockets.removeValue(forKey: peerId)
            notifyHost(json: ["kind": "peer-close", "peerId": peerId])
        }
    }

    fileprivate func handleHTTP(
        handler: ConnectionHandler,
        method: String,
        target: String,
        headers: [String: String]
    ) {
        let parts = URLComponents(string: "http://local\(target.hasPrefix("/") ? target : "/\(target)")")
        let path = parts?.percentEncodedPath ?? "/"
        let queryItems = parts?.queryItems ?? []

        if path == "/lan-ws", lanEnabled, headers["upgrade"]?.lowercased() == "websocket" {
            handleWebSocketUpgrade(handler: handler, queryItems: queryItems, headers: headers)
            return
        }

        guard method == "GET" || method == "HEAD" else {
            handler.sendHTTP(status: "405 Method Not Allowed", contentType: "text/plain; charset=utf-8", body: Data("Method Not Allowed".utf8), headOnly: method == "HEAD")
            return
        }

        if path == "/" {
            if lanEnabled {
                handler.sendRedirect(location: "/games/\(gameID)/lan-controller")
            } else {
                handler.sendRedirect(location: "/games/\(gameID)/local")
            }
            return
        }

        if path == "/favicon.svg" || path == "/favicon.ico" {
            handler.sendHTTP(status: "204 No Content", contentType: "image/svg+xml", body: Data(), headOnly: true)
            return
        }

        let isHead = method == "HEAD"
        if isAllowedSPARoute(path) {
            Task {
                if let html = await store.shellHTML(for: gameID) {
                    queue.async {
                        handler.sendHTTP(
                            status: "200 OK",
                            contentType: "text/html; charset=utf-8",
                            body: html,
                            extraHeaders: ["Cache-Control": "no-store"],
                            headOnly: isHead
                        )
                    }
                } else {
                    queue.async {
                        handler.sendHTTP(status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8), headOnly: isHead)
                    }
                }
            }
            return
        }

        guard NativeGameOfflineStore.isSafeRequestPath(path),
              path.hasPrefix("/_nuxt/") || path.hasPrefix("/games/\(gameID)/") else {
            handler.sendHTTP(status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8), headOnly: isHead)
            return
        }

        Task {
            if let asset = await store.file(forPath: path, gameID: gameID) {
                queue.async {
                    handler.sendHTTP(
                        status: "200 OK",
                        contentType: asset.contentType,
                        body: asset.data,
                        extraHeaders: [
                            "Cache-Control": "public, max-age=31536000, immutable",
                            "Access-Control-Allow-Origin": "*",
                        ],
                        headOnly: isHead
                    )
                }
            } else {
                queue.async {
                    handler.sendHTTP(status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8), headOnly: isHead)
                }
            }
        }
    }

    private func isAllowedSPARoute(_ rawPath: String) -> Bool {
        let path = rawPath.count > 1 && rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
        let allowed = Set([
            "/games/\(gameID)",
            "/games/\(gameID)/local",
            "/games/\(gameID)/party",
            "/games/\(gameID)/computer",
            "/games/\(gameID)/tutorial",
            "/games/\(gameID)/pve",
            "/games/chaos-athletics/lan",
            "/games/chaos-athletics/lan-controller",
        ])
        if allowed.contains(path) {
            if path.hasSuffix("/lan") || path.hasSuffix("/lan-controller") {
                return lanEnabled && gameID == "chaos-athletics"
            }
            return true
        }
        return false
    }

    private func handleWebSocketUpgrade(
        handler: ConnectionHandler,
        queryItems: [URLQueryItem],
        headers: [String: String]
    ) {
        guard let key = headers["sec-websocket-key"], !key.isEmpty else {
            handler.sendHTTP(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Missing Sec-WebSocket-Key".utf8))
            return
        }
        let role = queryItems.first(where: { $0.name == "role" })?.value ?? "client"
        if role == "host" {
            let token = queryItems.first(where: { $0.name == "token" })?.value ?? ""
            guard handler.isLoopbackPeer(),
                  let expected = hostToken,
                  Self.constantTimeEquals(token, expected) else {
                handler.sendHTTP(status: "403 Forbidden", contentType: "text/plain; charset=utf-8", body: Data("Forbidden".utf8))
                return
            }
            let accept = Self.webSocketAccept(for: key)
            hostSocket?.close()
            hostSocket = handler
            handler.upgradeToWebSocket(role: .host, acceptKey: accept)
            // Replay open events for already connected clients if host reconnected.
            for existingPeerId in clientSockets.keys.sorted() {
                notifyHost(json: ["kind": "peer-open", "peerId": existingPeerId])
            }
        } else if role == "client" {
            guard clientSockets.count < Self.maxClients else {
                handler.sendHTTP(status: "503 Service Unavailable", contentType: "text/plain; charset=utf-8", body: Data("Room Full".utf8))
                return
            }
            let accept = Self.webSocketAccept(for: key)
            let peerId = "p_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased())"
            handler.peerId = peerId
            clientSockets[peerId] = handler
            handler.upgradeToWebSocket(role: .client, acceptKey: accept)
            notifyHost(json: ["kind": "peer-open", "peerId": peerId])
        } else {
            handler.sendHTTP(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Invalid role".utf8))
        }
    }

    fileprivate func handleWebSocketText(from handler: ConnectionHandler, text: String) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        if handler === hostSocket {
            guard let kind = object["kind"] as? String,
                  let payload = object["payload"],
                  JSONSerialization.isValidJSONObject(payload),
                  let payloadData = try? JSONSerialization.data(withJSONObject: payload),
                  let payloadText = String(data: payloadData, encoding: .utf8) else {
                return
            }
            if kind == "send", let targetPeerId = object["peerId"] as? String {
                clientSockets[targetPeerId]?.sendWebSocketText(payloadText)
            } else if kind == "broadcast" {
                for client in clientSockets.values {
                    client.sendWebSocketText(payloadText)
                }
            }
        } else if let peerId = handler.peerId, data.count <= 16_384 {
            notifyHost(json: [
                "kind": "peer-message",
                "peerId": peerId,
                "payload": object,
            ])
        }
    }

    private func notifyHost(json: [String: Any]) {
        guard let hostSocket,
              JSONSerialization.isValidJSONObject(json),
              let data = try? JSONSerialization.data(withJSONObject: json),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        hostSocket.sendWebSocketText(text)
    }

    private static func webSocketAccept(for key: String) -> String {
        let input = key.trimmingCharacters(in: .whitespacesAndNewlines) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        return Data(digest).base64EncodedString()
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let lhs = Array(a.utf8)
        let rhs = Array(b.utf8)
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for i in lhs.indices {
            diff |= lhs[i] ^ rhs[i]
        }
        return diff == 0
    }
}

private final class ConnectionHandler: @unchecked Sendable {
    enum Role { case http, host, client }

    private let connection: NWConnection
    private weak var core: ServerCore?
    private let queue: DispatchQueue
    private var buffer = Data()
    private var role: Role = .http
    private var closed = false
    private var fragmentedOpcode: UInt8?
    private var fragmentedPayload = Data()
    var peerId: String?

    private static let maxHeaderBytes = 16_384
    private static let maxFramePayloadBytes = 65_536

    init(connection: NWConnection, core: ServerCore, queue: DispatchQueue) {
        self.connection = connection
        self.core = core
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.close()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveLoop()
    }

    func isLoopbackPeer() -> Bool {
        guard case .hostPort(let host, _) = connection.endpoint else { return false }
        switch host {
        case .ipv4(let addr):
            return addr == .loopback
        case .ipv6(let addr):
            let text = addr.debugDescription.lowercased()
            return addr == .loopback || text == "::1" || text == "::ffff:127.0.0.1" || text.hasPrefix("::ffff:127.0.0.1")
        default:
            let text = host.debugDescription.lowercased()
            return text == "127.0.0.1" || text == "::1" || text == "localhost"
        }
    }

    func upgradeToWebSocket(role: Role, acceptKey: String) {
        self.role = role
        let response = [
            "HTTP/1.1 101 Switching Protocols",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Accept: \(acceptKey)",
            "\r\n",
        ].joined(separator: "\r\n")
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil { self?.close() }
        })
        drainWebSocketFrames()
    }

    func sendHTTP(
        status: String,
        contentType: String,
        body: Data,
        extraHeaders: [String: String] = [:],
        headOnly: Bool = false
    ) {
        guard !closed else { return }
        var lines = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Connection: close",
            "X-Content-Type-Options: nosniff",
        ]
        for (key, value) in extraHeaders {
            lines.append("\(key): \(value)")
        }
        let head = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        let payload = headOnly ? head : head + body
        connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
    }

    func sendRedirect(location: String) {
        sendHTTP(
            status: "302 Found",
            contentType: "text/plain; charset=utf-8",
            body: Data(),
            extraHeaders: ["Location": location, "Cache-Control": "no-store"]
        )
    }

    func sendWebSocketText(_ text: String) {
        sendWebSocketFrame(opcode: 0x01, payload: Data(text.utf8))
    }

    private func sendWebSocketFrame(opcode: UInt8, payload: Data) {
        guard !closed, role != .http else { return }
        var frame = Data()
        frame.append(0x80 | (opcode & 0x0F))
        let count = payload.count
        if count < 126 {
            frame.append(UInt8(count))
        } else if count <= 0xFFFF {
            frame.append(126)
            frame.append(UInt8((count >> 8) & 0xFF))
            frame.append(UInt8(count & 0xFF))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(count) >> shift) & 0xFF))
            }
        }
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.close() }
        })
    }

    func close() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        core?.unregister(self)
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                switch self.role {
                case .http:
                    self.drainHTTPRequest()
                case .host, .client:
                    self.drainWebSocketFrames()
                }
            }
            if isComplete || error != nil {
                self.close()
                return
            }
            if !self.closed {
                self.receiveLoop()
            }
        }
    }

    private func drainHTTPRequest() {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = buffer.range(of: separator) else {
            if buffer.count > Self.maxHeaderBytes {
                sendHTTP(status: "431 Request Header Fields Too Large", contentType: "text/plain; charset=utf-8", body: Data())
            }
            return
        }
        let headerData = buffer.subdata(in: 0..<range.lowerBound)
        buffer.removeSubrange(0..<range.upperBound)
        guard headerData.count <= Self.maxHeaderBytes,
              let headerText = String(data: headerData, encoding: .utf8) else {
            sendHTTP(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data())
            return
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendHTTP(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data())
            return
        }
        let tokens = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard tokens.count >= 2 else {
            sendHTTP(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data())
            return
        }
        let method = String(tokens[0]).uppercased()
        let target = String(tokens[1])
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        core?.handleHTTP(handler: self, method: method, target: target, headers: headers)
    }

    private func drainWebSocketFrames() {
        while !closed, buffer.count >= 2 {
            let b0 = buffer[buffer.startIndex]
            let b1 = buffer[buffer.index(buffer.startIndex, offsetBy: 1)]
            let fin = (b0 & 0x80) != 0
            let opcode = b0 & 0x0F
            let masked = (b1 & 0x80) != 0
            var length = UInt64(b1 & 0x7F)
            var offset = 2

            if length == 126 {
                guard buffer.count >= 4 else { return }
                length = (UInt64(buffer[buffer.startIndex + 2]) << 8) | UInt64(buffer[buffer.startIndex + 3])
                offset = 4
            } else if length == 127 {
                guard buffer.count >= 10 else { return }
                length = 0
                for i in 0..<8 {
                    length = (length << 8) | UInt64(buffer[buffer.startIndex + 2 + i])
                }
                offset = 10
            }

            guard length <= UInt64(Self.maxFramePayloadBytes) else {
                close()
                return
            }

            let maskLength = masked ? 4 : 0
            let frameLength = offset + maskLength + Int(length)
            guard buffer.count >= frameLength else { return }

            let base = buffer.startIndex
            var payload = Data(buffer[(base + offset + maskLength)..<(base + frameLength)])
            if masked {
                let mask = Array(buffer[(base + offset)..<(base + offset + 4)])
                for i in payload.indices {
                    let relative = i - payload.startIndex
                    payload[i] ^= mask[relative % 4]
                }
            }
            buffer.removeSubrange(base..<(base + frameLength))

            switch opcode {
            case 0x08: // Close
                sendWebSocketFrame(opcode: 0x08, payload: Data())
                close()
                return
            case 0x09: // Ping
                sendWebSocketFrame(opcode: 0x0A, payload: payload)
            case 0x0A: // Pong
                break
            case 0x01: // Text
                if fin {
                    if let text = String(data: payload, encoding: .utf8) {
                        core?.handleWebSocketText(from: self, text: text)
                    }
                } else {
                    fragmentedOpcode = opcode
                    fragmentedPayload = payload
                }
            case 0x00: // Continuation
                guard let activeOpcode = fragmentedOpcode else { continue }
                guard fragmentedPayload.count + payload.count <= Self.maxFramePayloadBytes else {
                    close()
                    return
                }
                fragmentedPayload.append(payload)
                if fin {
                    let assembled = fragmentedPayload
                    fragmentedOpcode = nil
                    fragmentedPayload = Data()
                    if activeOpcode == 0x01, let text = String(data: assembled, encoding: .utf8) {
                        core?.handleWebSocketText(from: self, text: text)
                    }
                }
            default:
                break
            }
        }
    }
}
