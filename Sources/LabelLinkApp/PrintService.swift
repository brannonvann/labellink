import Foundation
import LabelCore
import SwiftUI

/// Owns the printer and the queue. One job at a time; the connection is only held while it's needed
/// so the phone app can still use the printer.
@MainActor final class PrintService: ObservableObject {
    static let shared = PrintService()

    @Published private(set) var status: PrinterStatus?
    @Published private(set) var printerName: String?
    @Published private(set) var problem: String?
    @Published private(set) var isConnecting = false
    @Published private(set) var jobs: [JobRecord] = []

    /// How the printer was last reached; nil when it wasn't.
    @Published private(set) var connection: ConnectionKind?
    private var lastSeen = Date.distantPast
    /// A print from the window that starts by itself once the printer is back.
    @Published private(set) var isWaitingForPrinter = false

    /// Watches the cable, which costs the printer nothing. Bluetooth is only used when there is a reason to,
    /// so the app doesn't drain batteries or keep a phone from connecting.
    func watchCable() {
        guard !isSimulated else { return }
        Task {
            var had = USBLink.isPresent
            while true {
                await pause(1.5)
                let has = USBLink.isPresent
                if has != had {
                    had = has
                    if !has, connection == .usb { connection = nil }
                    if !busy { _ = try? await refresh() }
                }
            }
        }
    }
    /// When someone comes back to the window.
    func refreshIfOld() async { if !busy, openJob == nil, Date().timeIntervalSince(lastSeen) > 60 { _ = try? await refresh() } }
    private var isSimulated: Bool { ProcessInfo.processInfo.environment["LABELLINK_SIMULATE"] == "1" }

    /// Setup bytes of a job left open so its last label can wait in the printer.
    /// The printer ends an open job when the connection drops, so the connection is kept too.
    @Published private(set) var openJob: [UInt8]?
    /// The label waiting in the printer, for the picture in the window.
    @Published private(set) var heldLabel: RenderedLabel?
    private var heldLink: PrinterLink?
    @Published private(set) var releaseAt: Date?
    private var holdCount = 0
    /// A forgotten label comes out by itself after this long.
    static let holdSeconds = 600.0

    /// A print that stopped after it started, to carry on from the label the person picks.
    struct Stopped { var job: PrintJob; var labels: [LabelSpec]; var pieces: [RenderedLabel]; var sent: Int; var reason: String }
    @Published private(set) var stopped: Stopped?

    private var cancelled: Set<Int> = []
    private var nextID = 1
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// The tape to design for: what the printer last reported, else 12 mm.
    var tapeMm: Int { status?.tapeMm ?? (UserDefaults.standard.object(forKey: "tapeMm") as? Int) ?? 12 }

    // MARK: Exclusive use of the printer

    private func exclusively<T>(_ body: (PrinterLink) async throws -> T) async throws -> T {
        while busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer { busy = false; if !waiters.isEmpty { waiters.removeFirst().resume() } }
        isConnecting = true
        defer { isConnecting = false }
        do {
            if let held = heldLink {
                heldLink = nil
                if held.isOpen { return try await use(held, body) }
                openJob = nil // switched off meanwhile
            }
            let link = try await connect()
            printerName = link.name; connection = link.kind; lastSeen = Date()
            return try await use(link, body)
        } catch {
            if error is PrinterUnreachable { connection = nil; problem = nil } else { problem = error.localizedDescription }
            throw error
        }
    }

    /// The cable if there is one, else Bluetooth.
    private func connect() async throws -> PrinterLink {
        if isSimulated { let l = SimulatedLink(); try await l.open(); return l }
        if USBLink.isPresent, PrinterFinder.trying == nil {
            let l = USBLink()
            if (try? await l.open()) != nil { return l }
        }
        let d = try await PrinterFinder.find()
        let l = BluetoothLink(d)
        try await l.open()
        PrinterFinder.remember(d)
        return l
    }

    private func use<T>(_ link: PrinterLink, _ body: (PrinterLink) async throws -> T) async throws -> T {
        isConnecting = false; problem = nil
        do {
            let r = try await body(link)
            if openJob == nil { await link.close() } else { heldLink = link; releaseLater() }
            return r
        } catch { openJob = nil; await link.close(); throw error }
    }

    private func releaseLater() {
        holdCount += 1
        releaseAt = Date().addingTimeInterval(Self.holdSeconds)
        let mine = holdCount
        Task {
            await pause(Self.holdSeconds)
            if mine == holdCount, openJob != nil { _ = try? await release() }
        }
    }

    /// Pushes out the label waiting in the printer.
    func release() async throws -> PrinterStatus {
        guard openJob != nil else { throw LabelError("No label is waiting in the printer.") }
        return try await feed(cut: true)
    }

    private func read(_ link: PrinterLink) async throws -> PrinterStatus {
        let s = try await link.status()
        if UserDefaults.standard.bool(forKey: "debugLog"), s != status { log(s.raw) }
        status = s
        if let t = s.tapeMm { UserDefaults.standard.set(t, forKey: "tapeMm") }
        return s
    }

    private func log(_ text: String) {
        let u = AppPaths.support.appendingPathComponent("debug.log")
        if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
        if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write(Data("\(Date().ISO8601Format()) \(text)\n".utf8)); try? h.close() }
    }

    private func requireReady(_ link: PrinterLink) async throws -> PrinterStatus {
        var s = try await read(link)
        // An open job always counts as "printing".
        for _ in 0..<20 where s.isBusy && openJob == nil { await pause(0.5); s = try await read(link) }
        if let e = s.error { throw LabelError("The printer reports: \(e).") }
        if s.tapeMm == nil { throw LabelError("No tape cartridge was recognised in the printer.") }
        if !s.isReady && openJob == nil { throw LabelError("The printer is busy (\(s.state)).") }
        return s
    }

    func refresh() async throws -> PrinterStatus { try await exclusively { try await self.read($0) } }

    func feed(cut: Bool) async throws -> PrinterStatus {
        try await exclusively { link in
            _ = try await self.requireReady(link)
            // Ending an open job pushes out the label that was waiting, and cuts it.
            try await link.write(self.openJob != nil ? LWProtocol.endJob : LWProtocol.feed(cut: cut))
            self.openJob = nil
            await pause(0.6)
            var s = try await self.read(link)
            for _ in 0..<20 where s.isBusy { await pause(0.5); s = try await self.read(link) }
            if let e = s.error { throw LabelError("The printer reports: \(e).") }
            return s
        }
    }

    /// Describes any printer in reach, known to work or not.
    func probe(_ name: String?) async throws -> String {
        guard !busy, openJob == nil else { throw LabelError("The printer is in use. Try again when it's done.") }
        busy = true
        defer { busy = false; if !waiters.isEmpty { waiters.removeFirst().resume() } }
        if ProcessInfo.processInfo.environment["LABELLINK_SIMULATE"] == "1" { return "Name: Simulated LW-600P\nStatus: \(try await SimulatedLink().status().raw)" }
        if name == nil, PrinterFinder.trying == nil, USBLink.isPresent {
            let l = USBLink()
            try await l.open()
            let s = try await l.status()
            await l.close()
            return "Name: \(l.name)\nConnection: USB\nStatus: \(s.raw)"
        }
        return await BluetoothLink(try await PrinterFinder.find([name ?? PrinterFinder.trying ?? "LW-"])).report()
    }

    // MARK: Jobs

    private static func setup(_ job: PrintJob) -> [UInt8] {
        LWProtocol.jobSetup(cut: job.cut ?? .each, density: job.density ?? 0, trimLead: job.lead == .cut, rawCut: job.rawCut)
    }
    /// True if this job would follow the held label directly, without blank tape between.
    func continues(_ job: PrintJob) -> Bool { openJob != nil && openJob == Self.setup(job) }

    /// With `waits`, a printer that is off or away is waited for instead of failing.
    func submit(_ job: PrintJob, waits: Bool = false) throws -> Int {
        let labels = try job.expanded()
        // Catches layout mistakes before anything is queued.
        _ = try PrintPlan(job, tapeMm: job.tapeMm ?? tapeMm, continuing: continues(job))
        stopped = nil
        let id = nextID; nextID += 1
        jobs.insert(JobRecord(id: id, total: labels.count), at: 0)
        if jobs.count > 50 { jobs.removeLast(jobs.count - 50) }
        Task { await self.run(id, job, labels, until: Date().addingTimeInterval(waits ? 1800 : 0)) }
        return id
    }

    /// Prints the labels of a stopped job from this one on.
    func resume(from i: Int) throws {
        guard let s = stopped, s.labels.indices.contains(i) else { return }
        var job = s.job
        job.labels = s.labels[i...].map { var l = $0; l.copies = nil; return l }
        _ = try submit(job, waits: true)
    }
    func forgetStopped() {
        stopped = nil; problem = nil
        jobs.removeAll { $0.state == .failed }
    }

    private func update(_ id: Int, _ f: (inout JobRecord) -> Void) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { f(&jobs[i]) }
    }
    func job(_ id: Int) -> JobRecord? { jobs.first { $0.id == id } }

    private func run(_ id: Int, _ job: PrintJob, _ labels: [LabelSpec], until deadline: Date) async {
        var started: PrintPlan?
        func attempt() async throws {
            try await exclusively { link in
                if self.cancelled.contains(id) { return }
                let s = try await self.requireReady(link)
                let tape = s.tapeMm!
                if let wanted = job.tapeMm, wanted != tape {
                    throw LabelError("This job is for \(wanted) mm tape, but \(tape) mm is loaded.")
                }
                let setup = Self.setup(job)
                let continues = self.openJob == setup
                let plan = try PrintPlan(job, tapeMm: tape, continuing: continues)
                let pages = plan.pages.map(LWProtocol.page)
                // In a strip one page holds many labels.
                let perPage = pages.count == labels.count ? 1 : 0
                self.update(id) { $0.state = .printing; $0.tapeMm = tape }
                started = plan
                // Otherwise the setup ends the open job first, which pushes its label out.
                if !continues { try await link.write(setup) }
                self.openJob = setup
                for p in pages {
                    if self.cancelled.contains(id) { break }
                    try await link.write(p)
                    self.update(id) { $0.sent += perPage }
                    let now = try await self.read(link)
                    if let e = now.error { throw LabelError("The printer stopped: \(e).") }
                }
                if perPage == 0, !self.cancelled.contains(id) { self.update(id) { $0.sent = $0.total } }
                self.heldLabel = plan.pieces.last
                if job.hold == true {
                    // The printer won't say when it's done while the job is open, so allow for its speed.
                    await pause(1 + plan.tapeUsedMm / 6)
                    if let e = try await self.read(link).error { throw LabelError("The printer stopped: \(e).") }
                    self.update(id) { $0.message = "The last label is waiting in the printer." }
                } else {
                    try await link.write(LWProtocol.endJob)
                    self.openJob = nil
                    try await self.waitUntilPrinted(link, count: labels.count)
                }
            }
        }
        do {
            while true {
                do { try await attempt(); break } catch let e as PrinterUnreachable {
                    guard Date() < deadline, started == nil else { throw e }
                    if cancelled.contains(id) { break }
                    isWaitingForPrinter = true
                    await pause(2)
                }
            }
            isWaitingForPrinter = false
            update(id) { $0.state = cancelled.contains(id) && $0.sent < $0.total ? .cancelled : .done }
        } catch {
            isWaitingForPrinter = false
            // Never retried by itself: some labels may already be on tape.
            if let p = started, p.pieces.count == labels.count { stopped = Stopped(job: job, labels: labels, pieces: p.pieces, sent: sentCount(id), reason: error.localizedDescription) }
            update(id) {
                $0.state = .failed
                $0.message = error.localizedDescription + ($0.sent > 0 ? " \($0.sent) of \($0.total) labels had been sent, so check the tape before printing again." : "")
            }
        }
        cancelled.remove(id)
    }

    private func sentCount(_ id: Int) -> Int { job(id)?.sent ?? 0 }

    private func waitUntilPrinted(_ link: PrinterLink, count: Int) async throws {
        var sawBusy = false, quiet = 0
        let end = Date().addingTimeInterval(60 + Double(count) * 30)
        while Date() < end {
            await pause(0.5)
            let s = try await read(link)
            if let e = s.error { throw LabelError("The printer stopped: \(e).") }
            if s.isBusy { sawBusy = true; quiet = 0; continue }
            // "Print finished" is reliable. Plain idle is only believed after activity, or once it persists.
            quiet += 1
            if s.stateCode == 0x05 || sawBusy || quiet >= 8 { return }
        }
        throw LabelError("The printer didn't report that it finished.")
    }

    func cancel(_ id: Int) throws -> JobRecord {
        guard let j = job(id) else { throw LabelError("There is no job \(id).") }
        if !j.isFinished { cancelled.insert(id); if j.state == .queued { isWaitingForPrinter = false; update(id) { $0.state = .cancelled } } }
        return job(id)!
    }

    // MARK: Requests from the command line tool and MCP server

    func handle(_ r: ServiceRequest) async -> ServiceReply {
        var out = ServiceReply()
        do {
            switch r.method {
            case .ping: break
            case .status: _ = try await refresh()
            case .print:
                guard let job = r.job else { throw LabelError("There is no job in the request.") }
                let id = try submit(job)
                Library.shared.addPrinted(r.sets ?? Recent.sets(from: job.labels))
                out.job = await finish(id, r.waitSeconds)
            case .job:
                guard let id = r.id, job(id) != nil else { throw LabelError("There is no such job.") }
                out.job = await finish(id, r.waitSeconds)
            case .jobs: out.jobs = jobs
            case .cancel: out.job = try cancel(r.id ?? -1)
            case .feed: _ = try await feed(cut: r.cut ?? true)
            case .probe: return ServiceReply(text: try await probe(r.name))
            case .use:
                PrinterFinder.trying = r.name
                return ServiceReply(text: r.name.map { "Now looking for a printer with \"\($0)\" in its name. Go back with: labellink use default" } ?? "Back to \(Printers.supported.joined(separator: ", ")).")
            case .show: NotificationCenter.default.post(name: .showWindow, object: nil)
            }
        } catch { return ServiceReply(error: error.localizedDescription) }
        out.status = status; out.printer = printerName; out.holding = openJob != nil
        return out
    }

    private func finish(_ id: Int, _ seconds: Double?) async -> JobRecord? {
        _ = await wait(min(max(seconds ?? 0, 0), 3600)) { self.job(id)?.isFinished ?? true }
        return job(id)
    }
}

extension Notification.Name { static let showWindow = Notification.Name("labellinkShowWindow") }
