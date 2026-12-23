import Foundation
import IOBluetooth
import LabelCore

/// A connection to a printer. The simulator implements it too, so everything above can be tested without tape.
@MainActor protocol PrinterLink: AnyObject {
    var name: String { get }
    var isOpen: Bool { get }
    func open() async throws
    func write(_ bytes: [UInt8]) async throws
    func status() async throws -> PrinterStatus
    func close() async
}

func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

/// Waits for a condition fed by IOBluetooth callbacks, which arrive on the main run loop.
@MainActor func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done() { if Date() > end { return false }; await pause(0.005) }
    return true
}

/// LW-600P over Bluetooth Classic serial (RFCOMM).
@MainActor final class BluetoothLink: NSObject, PrinterLink, @preconcurrency IOBluetoothRFCOMMChannelDelegate {
    private let device: IOBluetoothDevice
    private var channel: IOBluetoothRFCOMMChannel?
    private var received: [UInt8] = []
    private var openResult: IOReturn?
    private var isClosed = false
    private var pending = 0
    private var writeError: IOReturn = kIOReturnSuccess
    var name: String { device.name ?? "LW-600P" }
    var isOpen: Bool { channel != nil && !isClosed }

    init(_ device: IOBluetoothDevice) { self.device = device }

    func open() async throws {
        for attempt in 1...3 {
            openResult = nil; isClosed = false; received = []; pending = 0; writeError = kIOReturnSuccess
            var ch: IOBluetoothRFCOMMChannel?
            let id = serialChannel()
            let r = device.openRFCOMMChannelAsync(&ch, withChannelID: id, delegate: self)
            if r == kIOReturnSuccess, await wait(12, until: { openResult != nil || isClosed }), openResult == kIOReturnSuccess {
                channel = ch
                return
            }
            _ = ch?.close(); device.closeConnection()
            if attempt < 3 { await pause(0.7) }
        }
        throw LabelError("Can't reach \(name). Check that it's switched on, close to the Mac, and not connected to a phone.")
    }

    private func serialChannel() -> BluetoothRFCOMMChannelID {
        for s in device.services as? [IOBluetoothSDPServiceRecord] ?? [] {
            var id: BluetoothRFCOMMChannelID = 0
            if let spp = IOBluetoothSDPUUID(uuid16: 0x1101), s.hasService(from: [spp]), s.getRFCOMMChannelID(&id) == kIOReturnSuccess { return id }
        }
        return 1 // what the LW-600P advertises
    }

    func write(_ bytes: [UInt8]) async throws {
        guard let channel else { throw LabelError("The printer isn't connected.") }
        let mtu = max(20, Int(channel.getMTU()))
        for start in stride(from: 0, to: bytes.count, by: mtu) {
            let part = Array(bytes[start..<min(start + mtu, bytes.count)])
            // A few writes in flight keep the link full; the printer's flow control does the rest.
            guard await wait(60, until: { pending < 4 || isClosed || writeError != kIOReturnSuccess }) else {
                throw LabelError("The printer stopped accepting data.")
            }
            try check()
            // Freed in the completion callback.
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: part.count)
            p.initialize(from: part, count: part.count)
            pending += 1
            let r = channel.writeAsync(p, length: UInt16(part.count), refcon: p)
            if r != kIOReturnSuccess { pending -= 1; p.deallocate(); throw LabelError("Sending to the printer failed (\(r)).") }
        }
        guard await wait(60, until: { pending == 0 || isClosed || writeError != kIOReturnSuccess }) else {
            throw LabelError("The printer stopped accepting data.")
        }
        try check()
    }

    private func check() throws {
        if isClosed { throw LabelError("The printer disconnected.") }
        if writeError != kIOReturnSuccess { throw LabelError("Sending to the printer failed (\(writeError)).") }
    }

    func status() async throws -> PrinterStatus {
        for _ in 0..<3 {
            received = []
            try await write(LWProtocol.requestStatus)
            var s: PrinterStatus?
            if await wait(2.5, until: { s = PrinterStatus.parseLast(in: received); return s != nil || isClosed }), let s { return s }
            try check()
        }
        throw LabelError("The printer is connected but didn't answer.")
    }

    func close() async {
        guard let ch = channel else { return }
        channel = nil
        _ = ch.close()
        _ = await wait(1, until: { isClosed })
        device.closeConnection()
    }

    func rfcommChannelOpenComplete(_ c: IOBluetoothRFCOMMChannel!, status: IOReturn) { openResult = status }
    func rfcommChannelClosed(_ c: IOBluetoothRFCOMMChannel!) { isClosed = true }
    func rfcommChannelData(_ c: IOBluetoothRFCOMMChannel!, data: UnsafeMutableRawPointer!, length: Int) {
        received += UnsafeRawBufferPointer(start: data, count: length)
        if received.count > 8192 { received.removeFirst(received.count - 8192) }
    }
    func rfcommChannelWriteComplete(_ c: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status: IOReturn) {
        refcon?.assumingMemoryBound(to: UInt8.self).deallocate()
        pending -= 1
        if status != kIOReturnSuccess { writeError = status }
    }
}

/// Finds an LW-600P among paired devices, then nearby ones.
@MainActor final class PrinterFinder: NSObject, @preconcurrency IOBluetoothDeviceInquiryDelegate {
    private var finished = false
    private var found: IOBluetoothDevice?
    private static let key = "printerAddress"

    static func isSupported(_ d: IOBluetoothDevice) -> Bool { (d.name ?? "").uppercased().contains("LW-600P") }
    static func remember(_ d: IOBluetoothDevice) { UserDefaults.standard.set(d.addressString, forKey: key) }

    static func find() async throws -> IOBluetoothDevice {
        if IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateOFF { throw LabelError("Bluetooth is off on this Mac.") }
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).filter(isSupported)
        let last = UserDefaults.standard.string(forKey: key)
        if let d = paired.first(where: { $0.addressString == last }) ?? paired.first { return d }
        guard let d = await PrinterFinder().search() else {
            throw LabelError("No LW-600P found. Switch the printer on, turn on its Bluetooth, and keep it near the Mac.")
        }
        return d
    }

    private func search() async -> IOBluetoothDevice? {
        guard let q = IOBluetoothDeviceInquiry(delegate: self) else { return nil }
        q.inquiryLength = 10; q.updateNewDeviceNames = true
        guard q.start() == kIOReturnSuccess else { return nil }
        _ = await wait(25, until: { finished || found != nil })
        q.stop()
        return found ?? (q.foundDevices() as? [IOBluetoothDevice] ?? []).first(where: Self.isSupported)
    }
    func deviceInquiryDeviceFound(_ q: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) { if Self.isSupported(device) { found = device } }
    func deviceInquiryDeviceNameUpdated(_ q: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!, devicesRemaining: UInt32) {
        if Self.isSupported(device) { found = device }
    }
    func deviceInquiryComplete(_ q: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) { finished = true }
}

/// Used with LABELLINK_SIMULATE=1. Records what would have been sent.
@MainActor final class SimulatedLink: PrinterLink {
    let name = "Simulated LW-600P"
    let isOpen = true
    static var polls = 0
    static var jobOpen = false
    func open() async throws {}
    func write(_ bytes: [UInt8]) async throws {
        let u = AppPaths.support.appendingPathComponent("simulated.bin")
        if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write(Data(bytes)); try? h.close() } else { try Data(bytes).write(to: u) }
        if bytes.last == 0x0C { Self.jobOpen = true; await pause(0.2) }
        if bytes == LWProtocol.endJob { Self.jobOpen = false; Self.polls = 2 }
    }
    func status() async throws -> PrinterStatus {
        Self.polls = max(0, Self.polls - 1)
        let tape = ProcessInfo.processInfo.environment["LABELLINK_SIMULATE_TAPE"] ?? "03"
        return PrinterStatus.parseLast(in: Array("@BDC ST\r\nST:\(Self.jobOpen || Self.polls > 0 ? "02" : "00");ER:00;TW:\(tape);".utf8) + [0xFF])!
    }
    func close() async { Self.jobOpen = false }
}
