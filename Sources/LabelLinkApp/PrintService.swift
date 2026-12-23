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
            let link: PrinterLink
            if ProcessInfo.processInfo.environment["LABELLINK_SIMULATE"] == "1" { link = SimulatedLink() } else {
                let d = try await PrinterFinder.find()
                link = BluetoothLink(d)
                PrinterFinder.remember(d)
            }
            try await link.open()
            printerName = link.name; isConnecting = false; problem = nil
            do { let r = try await body(link); await link.close(); return r } catch { await link.close(); throw error }
        } catch { problem = error.localizedDescription; throw error }
    }

    private func read(_ link: PrinterLink) async throws -> PrinterStatus {
        let s = try await link.status()
        status = s
        if let t = s.tapeMm { UserDefaults.standard.set(t, forKey: "tapeMm") }
        return s
    }

    private func requireReady(_ link: PrinterLink) async throws -> PrinterStatus {
        var s = try await read(link)
        for _ in 0..<20 where s.isBusy { await pause(0.5); s = try await read(link) }
        if let e = s.error { throw LabelError("The printer reports: \(e).") }
        if s.tapeMm == nil { throw LabelError("No tape cartridge was recognised in the printer.") }
        if !s.isReady { throw LabelError("The printer is busy (\(s.state)).") }
        return s
    }

    func refresh() async throws -> PrinterStatus { try await exclusively { try await self.read($0) } }

    func feed(cut: Bool) async throws -> PrinterStatus {
        try await exclusively { link in
            _ = try await self.requireReady(link)
            try await link.write(LWProtocol.feed(cut: cut))
            await pause(0.6)
            var s = try await self.read(link)
            for _ in 0..<20 where s.isBusy { await pause(0.5); s = try await self.read(link) }
            if let e = s.error { throw LabelError("The printer reports: \(e).") }
            return s
        }
    }

    // MARK: Jobs

    func submit(_ job: PrintJob) throws -> Int {
        let labels = try job.expanded()
        // Catches layout mistakes before anything is queued.
        for l in Set(labels.indices).sorted() where l == 0 || labels[l] != labels[l - 1] { _ = try Renderer.render(labels[l], tapeMm: job.tapeMm ?? tapeMm) }
        let id = nextID; nextID += 1
        jobs.insert(JobRecord(id: id, total: labels.count), at: 0)
        if jobs.count > 50 { jobs.removeLast(jobs.count - 50) }
        Task { await self.run(id, job, labels) }
        return id
    }

    private func update(_ id: Int, _ f: (inout JobRecord) -> Void) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { f(&jobs[i]) }
    }
    func job(_ id: Int) -> JobRecord? { jobs.first { $0.id == id } }

    private func run(_ id: Int, _ job: PrintJob, _ labels: [LabelSpec]) async {
        do {
            try await exclusively { link in
                if self.cancelled.contains(id) { return }
                let s = try await self.requireReady(link)
                let tape = s.tapeMm!
                if let wanted = job.tapeMm, wanted != tape {
                    throw LabelError("This job is for \(wanted) mm tape, but \(tape) mm is loaded.")
                }
                var pages: [[UInt8]] = []
                for (i, l) in labels.enumerated() {
                    pages.append(i > 0 && l == labels[i - 1] ? pages[i - 1] : LWProtocol.page(try Renderer.render(l, tapeMm: tape).bitmap))
                }
                self.update(id) { $0.state = .printing; $0.tapeMm = tape }
                try await link.write(LWProtocol.jobSetup(cut: job.cut ?? .each, density: job.density ?? 0, rawCut: job.rawCut))
                for p in pages {
                    if self.cancelled.contains(id) { break }
                    try await link.write(p)
                    self.update(id) { $0.sent += 1 }
                    let now = try await self.read(link)
                    if let e = now.error { throw LabelError("The printer stopped: \(e).") }
                }
                try await link.write(LWProtocol.endJob)
                try await self.waitUntilPrinted(link, count: pages.count)
            }
            update(id) { $0.state = cancelled.contains(id) && $0.sent < $0.total ? .cancelled : .done }
        } catch {
            // Never retried: some labels may already be on tape.
            update(id) {
                $0.state = .failed
                $0.message = error.localizedDescription + ($0.sent > 0 ? " \($0.sent) of \($0.total) labels had been sent, so check the tape before printing again." : "")
            }
        }
        cancelled.remove(id)
    }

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
        if !j.isFinished { cancelled.insert(id); if j.state == .queued { update(id) { $0.state = .cancelled } } }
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
                out.job = await finish(try submit(job), r.waitSeconds)
            case .job:
                guard let id = r.id, job(id) != nil else { throw LabelError("There is no such job.") }
                out.job = await finish(id, r.waitSeconds)
            case .jobs: out.jobs = jobs
            case .cancel: out.job = try cancel(r.id ?? -1)
            case .feed: _ = try await feed(cut: r.cut ?? true)
            case .show: NotificationCenter.default.post(name: .showWindow, object: nil)
            }
        } catch { return ServiceReply(error: error.localizedDescription) }
        out.status = status; out.printer = printerName
        return out
    }

    private func finish(_ id: Int, _ seconds: Double?) async -> JobRecord? {
        _ = await wait(min(max(seconds ?? 0, 0), 3600)) { self.job(id)?.isFinished ?? true }
        return job(id)
    }
}

extension Notification.Name { static let showWindow = Notification.Name("labellinkShowWindow") }
