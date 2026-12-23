import Foundation
import LabelCore
import Network

/// Streamable HTTP for clients that can't start a local program. Listens on this Mac only;
/// reaching it from outside needs a tunnel that the user sets up on purpose.
final class HTTPServer: @unchecked Sendable {
    private let token: String
    private let origins: Set<String>
    private let server = MCPServer(allowLocalFiles: false)
    private let listener: NWListener
    private let queue = DispatchQueue(label: "http", attributes: .concurrent)
    static let maxBody = 20 << 20

    init(port: UInt16, token: String, origins: [String]) throws {
        self.token = token; self.origins = Set(origins)
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        p.allowLocalEndpointReuse = true
        listener = try NWListener(using: p)
    }

    func run() -> Never {
        listener.newConnectionHandler = { [self] c in c.start(queue: queue); receive(c, Data()) }
        listener.stateUpdateHandler = { if case .failed(let e) = $0 { fail("The HTTP server stopped: \(e.localizedDescription)") } }
        listener.start(queue: queue)
        dispatchMain()
    }

    private func receive(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] d, _, done, error in
            var b = buffer
            if let d { b.append(d) }
            if let end = b.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: b[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                var h: [String: String] = [:]
                for l in head.dropFirst() { if let i = l.firstIndex(of: ":") { h[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
                let length = Int(h["content-length"] ?? "0") ?? -1
                guard length >= 0, length <= Self.maxBody, h["transfer-encoding"] == nil else { return reply(c, 413, ["error": "Send a body with Content-Length, up to 20 MB."]) }
                let body = b[end.upperBound...]
                if body.count >= length { return route(c, head[0].components(separatedBy: " "), h, Data(body.prefix(length))) }
            } else if b.count > 65536 { return reply(c, 431, nil) }
            if done || error != nil { return c.cancel() }
            receive(c, b)
        }
    }

    private func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        return x.count == y.count && zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func route(_ c: NWConnection, _ line: [String], _ h: [String: String], _ body: Data) {
        guard line.count >= 2 else { return reply(c, 400, nil) }
        if let o = h["origin"], !origins.contains(o) { return reply(c, 403, ["error": "Origin not allowed"]) }
        let path = String(line[1].prefix { $0 != "?" })
        // The token may be in the URL because some clients can't send a header.
        let bearer = h["authorization"].map { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : "" } ?? ""
        let authorised = path == "/mcp" ? same(bearer, token) : path.hasPrefix("/mcp/") && same(String(path.dropFirst(5)), token)
        guard authorised else { return reply(c, path == "/mcp" ? 401 : 404, nil) }
        guard line[0] == "POST" else { return reply(c, 405, nil, "Allow: POST\r\n") }
        guard let m = try? JSONSerialization.jsonObject(with: body) as? JSON else {
            return reply(c, 400, ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        let params = m["params"] as? JSON
        let declared = (params?["_meta"] as? JSON)?[MCPServer.versionKey] as? String
        if h["mcp-protocol-version"] == MCPServer.modern || declared != nil {
            let name = params?["name"] as? String
            guard h["mcp-protocol-version"] == declared, h["mcp-method"] == m["method"] as? String,
                  m["method"] as? String != "tools/call" || h["mcp-name"] == name else {
                return reply(c, 400, ["jsonrpc": "2.0", "id": m["id"] ?? NSNull(), "error": ["code": -32020, "message": "The MCP headers don't match the request body"]])
            }
        }
        guard let r = server.handle(m) else { return reply(c, 202, nil) }
        var status = 200
        if declared != nil, let code = (r["error"] as? JSON)?["code"] as? Int { status = code == -32601 ? 404 : 400 }
        reply(c, status, r)
    }

    private func reply(_ c: NWConnection, _ status: Int, _ body: JSON?, _ extra: String = "") {
        let d = body.map { MCPServer.encode($0) } ?? Data()
        let reason = HTTPURLResponse.localizedString(forStatusCode: status)
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(d.count)\r\nCache-Control: no-store\r\n\(extra)Connection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + d, completion: .contentProcessed { _ in c.cancel() })
    }

    /// A random secret kept in a file only this user can read.
    static func savedToken() throws -> String {
        let u = AppPaths.support.appendingPathComponent("http-token")
        if let t = try? String(contentsOf: u, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), t.count >= 32 { return t }
        try FileManager.default.createDirectory(at: AppPaths.support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let t = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        guard FileManager.default.createFile(atPath: u.path, contents: Data(t.utf8), attributes: [.posixPermissions: 0o600]) else { throw LabelError("Can't save the access token.") }
        return t
    }
}
