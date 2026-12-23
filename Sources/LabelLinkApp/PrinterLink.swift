import CoreBluetooth
import Foundation
import IOBluetooth
import LabelCore

enum ConnectionKind: String { case usb = "USB", bluetooth = "Bluetooth" }

/// A connection to a printer. The simulator implements it too, so everything above can be tested without tape.
@MainActor protocol PrinterLink: AnyObject {
    var name: String { get }
    var kind: ConnectionKind { get }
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
    let kind = ConnectionKind.bluetooth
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
        throw PrinterUnreachable(errorDescription: "Can't reach \(name). Check that it's switched on, close to the Mac, and not connected to a phone. Or plug it in with a USB cable.")
    }

    /// What someone adding a model needs to know. Leaves out the Bluetooth address, so it can be posted in public.
    /// Only asks for status: nothing is fed or printed.
    func report() async -> String {
        _ = device.performSDPQuery(nil)
        await pause(3)
        var out = ["Name: \(name)"]
        for s in device.services as? [IOBluetoothSDPServiceRecord] ?? [] {
            var ch: BluetoothRFCOMMChannelID = 0
            let hasChannel = s.getRFCOMMChannelID(&ch) == kIOReturnSuccess
            func number(_ id: BluetoothSDPServiceAttributeID) -> String? { s.getAttributeDataElement(id)?.getNumberValue().map { String(format: "0x%04X", $0.intValue) } }
            if let v = number(0x0201), let p = number(0x0202) { out.append("Device ID: vendor \(v), product \(p)") }
            if hasChannel { out.append("Service: \(s.getServiceName() ?? "unnamed"), RFCOMM channel \(ch)") }
        }
        do {
            try await open()
            out.append("Connection: opened channel \(serialChannel())")
            do { out.append("Status: \(try await status().raw)") } catch {
                out.append("Status: not understood. Bytes received: \(received.isEmpty ? "none" : received.prefix(256).map { String(format: "%02X", $0) }.joined(separator: " "))")
            }
        } catch { out.append("Connection: \(error.localizedDescription)") }
        await close()
        return out.joined(separator: "\n")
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

/// macOS asks once whether the app may use Bluetooth. Asking first means nothing hangs while the question is open.
@MainActor enum BluetoothAccess {
    private static var asker: CBCentralManager?
    static var isDenied: Bool { [.denied, .restricted].contains(CBCentralManager.authorization) }
    static let deniedMessage = "labellink isn't allowed to use Bluetooth."

    static func check() async throws {
        if CBCentralManager.authorization == .notDetermined {
            if asker == nil { asker = CBCentralManager(delegate: nil, queue: nil) }
            _ = await wait(40) { CBCentralManager.authorization != .notDetermined }
        }
        if CBCentralManager.authorization == .notDetermined { throw LabelError("macOS is asking whether labellink may use Bluetooth. Click Allow on the Mac.") }
        if isDenied { throw LabelError(deniedMessage + " Allow it in System Settings, under Privacy & Security, Bluetooth.") }
    }
}

/// Finds an LW-600P among paired devices, then nearby ones.
@MainActor final class PrinterFinder: NSObject, @preconcurrency IOBluetoothDeviceInquiryDelegate {
    private var finished = false
    private var found: IOBluetoothDevice?
    private static let key = "printerAddress"

    /// A model someone is trying out with `labellink use`.
    static var trying: String? {
        get { UserDefaults.standard.string(forKey: "tryPrinter") }
        set { UserDefaults.standard.set(newValue, forKey: "tryPrinter"); UserDefaults.standard.removeObject(forKey: key) }
    }
    private let names: [String]
    init(names: [String]) { self.names = names.map { $0.uppercased() } }
    private static func matches(_ d: IOBluetoothDevice, _ names: [String]) -> Bool { names.contains { (d.name ?? "").uppercased().contains($0.uppercased()) } }
    private func isWanted(_ d: IOBluetoothDevice) -> Bool { Self.matches(d, names) }
    static func remember(_ d: IOBluetoothDevice) { UserDefaults.standard.set(d.addressString, forKey: key) }

    static func find(_ wanted: [String]? = nil) async throws -> IOBluetoothDevice {
        try await BluetoothAccess.check()
        let names = wanted ?? trying.map { [$0] } ?? Printers.supported
        if IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateOFF { throw LabelError("Bluetooth is off on this Mac.") }
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).filter { matches($0, names) }
        let last = UserDefaults.standard.string(forKey: key)
        if let d = paired.first(where: { $0.addressString == last }) ?? paired.first { return d }
        guard let d = await PrinterFinder(names: names).search() else {
            throw PrinterUnreachable(errorDescription: "No \(names[0]) found. Switch the printer on and turn on its Bluetooth, or plug it in with a USB cable.")
        }
        return d
    }

    private func search() async -> IOBluetoothDevice? {
        guard let q = IOBluetoothDeviceInquiry(delegate: self) else { return nil }
        q.inquiryLength = 10; q.updateNewDeviceNames = true
        guard q.start() == kIOReturnSuccess else { return nil }
        _ = await wait(25, until: { finished || found != nil })
        q.stop()
        return found ?? (q.foundDevices() as? [IOBluetoothDevice] ?? []).first(where: isWanted)
    }
    func deviceInquiryDeviceFound(_ q: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) { if isWanted(device) { found = device } }
    func deviceInquiryDeviceNameUpdated(_ q: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!, devicesRemaining: UInt32) {
        if isWanted(device) { found = device }
    }
    func deviceInquiryComplete(_ q: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) { finished = true }
}

/// Used with LABELLINK_SIMULATE=1. Records what would have been sent.
@MainActor final class SimulatedLink: PrinterLink {
    let name = "Simulated LW-600P"
    let kind = ConnectionKind.usb
    /// LABELLINK_SIMULATE_OFF=5 is switched off for the first five seconds.
    static let onAt = Date().addingTimeInterval(ProcessInfo.processInfo.environment["LABELLINK_SIMULATE_OFF"].flatMap(Double.init) ?? 0)
    let isOpen = true
    static var polls = 0
    /// LABELLINK_SIMULATE_STOP=2 opens the cover after two labels, once.
    static var stopAfter = ProcessInfo.processInfo.environment["LABELLINK_SIMULATE_STOP"].flatMap(Int.init)
    static var isStopped = false
    static var jobOpen = false
    func open() async throws { let on = Self.onAt; if Date() < on { throw PrinterUnreachable(errorDescription: "Can't reach the simulated printer.") } }
    func write(_ bytes: [UInt8]) async throws {
        let u = AppPaths.support.appendingPathComponent("simulated.bin")
        if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write(Data(bytes)); try? h.close() } else { try Data(bytes).write(to: u) }
        if bytes.last == 0x0C {
            Self.jobOpen = true; await pause(0.2)
            if let n = Self.stopAfter { Self.stopAfter = n > 1 ? n - 1 : nil; Self.isStopped = n <= 1 }
        }
        if bytes == LWProtocol.endJob { Self.jobOpen = false; Self.polls = 2 }
    }
    func status() async throws -> PrinterStatus {
        Self.polls = max(0, Self.polls - 1)
        let tape = ProcessInfo.processInfo.environment["LABELLINK_SIMULATE_TAPE"] ?? "03"
        if Self.isStopped {
            Self.isStopped = false
            return PrinterStatus.parseLast(in: Array("@BDC ST\r\nST:00;ER:21;TW:\(tape);".utf8) + [0xFF])!
        }
        return PrinterStatus.parseLast(in: Array("@BDC ST\r\nST:\(Self.jobOpen || Self.polls > 0 ? "02" : "00");ER:00;TW:\(tape);".utf8) + [0xFF])!
    }
    func close() async { Self.jobOpen = false }
}
