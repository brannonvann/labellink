import Foundation

/// The app is the only process allowed to use Bluetooth; everything else asks it over a
/// Unix socket that only this user can open. One JSON line each way per connection.
public struct JobRecord: Codable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case queued, printing, done, failed, cancelled }
    public var id: Int
    public var state: State
    public var total: Int
    /// Labels fully sent to the printer.
    public var sent: Int
    public var message: String?
    public var tapeMm: Int?
    public var createdAt: Date
    public var isFinished: Bool { state == .done || state == .failed || state == .cancelled }
    public init(id: Int, total: Int) { self.id = id; self.total = total; state = .queued; sent = 0; createdAt = Date() }
}

public struct ServiceRequest: Codable, Sendable {
    public enum Method: String, Codable, Sendable { case ping, status, print, job, jobs, cancel, feed, show, probe, use }
    public var method: Method
    public var job: PrintJob?
    /// The labels of the job as they can be edited, for the app's list.
    public var sets: [Recent]?
    public var id: Int?
    public var cut: Bool?
    /// Part of a printer's Bluetooth name, for `probe` and `use`.
    public var name: String?
    /// How long `print` and `job` may wait for the job to finish.
    public var waitSeconds: Double?
    public init(_ method: Method) { self.method = method }
}

public struct ServiceReply: Codable, Sendable {
    public var error: String?
    public var status: PrinterStatus?
    public var printer: String?
    /// A printed label is still inside the printer.
    public var holding: Bool?
    public var job: JobRecord?
    public var jobs: [JobRecord]?
    public init() {}
    /// Answer to `probe` and `use`.
    public var text: String?
    public init(error: String) { self.error = error }
    public init(text: String) { self.text = text }
}

public enum ServiceSocket {
    static func address() throws -> sockaddr_un {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let path = Array(AppPaths.socket.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: a.sun_path) else { throw LabelError("The path to the app's socket is too long.") }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: path) }
        return a
    }
    static func withAddress<T>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var a = try address()
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }
    static func setTimeout(_ fd: Int32, _ seconds: Double) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: 0), one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }
    static func readLine(_ fd: Int32, limit: Int = 64 << 20) -> Data? {
        var out = Data(), buf = [UInt8](repeating: 0, count: 65536)
        while out.count < limit {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return nil }
            out.append(contentsOf: buf[0..<n])
            if buf[n - 1] == 0x0A { return out.dropLast() }
        }
        return nil
    }
    static func writeLine(_ fd: Int32, _ data: Data) -> Bool {
        let all = [UInt8](data + [0x0A])
        var i = 0
        while i < all.count {
            let n = all[i...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n <= 0 { return false }
            i += n
        }
        return true
    }
}

public final class ServiceServer: @unchecked Sendable {
    private let handler: @Sendable (ServiceRequest) async -> ServiceReply
    private var fd: Int32 = -1

    public init(handler: @escaping @Sendable (ServiceRequest) async -> ServiceReply) { self.handler = handler }

    /// Returns false if another copy of the app already owns the socket.
    public func start() throws -> Bool {
        try FileManager.default.createDirectory(at: AppPaths.support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if ServiceClient.connect() != nil { return false }
        unlink(AppPaths.socket.path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        let old = umask(0o077)
        defer { umask(old) }
        guard fd >= 0, try ServiceSocket.withAddress({ Darwin.bind(fd, $0, $1) }) == 0, listen(fd, 16) == 0 else {
            throw LabelError("The app couldn't open its local socket (\(String(cString: strerror(errno)))).")
        }
        let listener = fd
        Thread.detachNewThread { [handler] in
            while true {
                let c = accept(listener, nil, nil)
                if c < 0 { if errno == EINTR { continue }; return }
                Thread.detachNewThread {
                    defer { close(c) }
                    ServiceSocket.setTimeout(c, 10)
                    guard let line = ServiceSocket.readLine(c) else { return }
                    let done = DispatchSemaphore(value: 0)
                    nonisolated(unsafe) var reply = ServiceReply()
                    Task {
                        do { reply = await handler(try LabelJSON.decode(ServiceRequest.self, from: line)) }
                        catch { reply = ServiceReply(error: error.localizedDescription) }
                        done.signal()
                    }
                    done.wait()
                    if let d = try? LabelJSON.encoder().encode(reply) { _ = ServiceSocket.writeLine(c, d) }
                }
            }
        }
        return true
    }
}

public enum ServiceClient {
    static func connect() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        if (try? ServiceSocket.withAddress { Darwin.connect(fd, $0, $1) }) == 0 { return fd }
        close(fd)
        return nil
    }

    /// Sends one request, starting the app in the background if it isn't running.
    public static func send(_ request: ServiceRequest) throws -> ServiceReply {
        var fd = connect()
        if fd == nil {
            try launchApp()
            let end = Date().addingTimeInterval(15)
            while fd == nil && Date() < end { usleep(100_000); fd = connect() }
        }
        guard let fd else { throw LabelError("The labellink app didn't start. Open it once from Applications and try again.") }
        defer { close(fd) }
        ServiceSocket.setTimeout(fd, (request.waitSeconds ?? 0) + 90)
        guard ServiceSocket.writeLine(fd, try LabelJSON.encoder().encode(request)), let line = ServiceSocket.readLine(fd) else {
            throw LabelError("The labellink app stopped answering.")
        }
        let reply = try LabelJSON.decode(ServiceReply.self, from: line)
        if let e = reply.error { throw LabelError(e) }
        return reply
    }

    /// Goes through `open` so macOS treats the app, not the AI client, as the one using Bluetooth.
    static func launchApp() throws {
        var args = ["-g", "-b", AppPaths.bundleID]
        // Prefer the app this tool is packaged in.
        let me = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() ?? me
        if let r = exe.path.range(of: ".app/Contents/") { args = ["-g", String(exe.path[..<r.lowerBound]) + ".app"] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = args + ["--args", "--background"]
        p.standardError = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw LabelError("The labellink app isn't installed. Put labellink.app in Applications and open it once.") }
    }
}
