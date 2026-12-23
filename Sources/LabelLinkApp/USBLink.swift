import Foundation
import IOKit
import IOUSBHost
import LabelCore

/// The printer couldn't be reached at all: switched off, out of range or not plugged in.
struct PrinterUnreachable: LocalizedError {
    var errorDescription: String?
}

/// The printer on a USB cable. The job is the same as over Bluetooth; status has its own request.
@MainActor final class USBLink: PrinterLink {
    /// Epson's vendor number, and the product numbers its driver uses for this family.
    private static let vendor = 0x04B8, products = [0x0705, 0x0704]
    let name = "LW-600P"
    let kind = ConnectionKind.usb
    private var device: Device?
    var isOpen: Bool { device != nil && Self.isPresent }

    static var isPresent: Bool {
        let s = service()
        if s != 0 { IOObjectRelease(s) }
        return s != 0
    }

    private static func service() -> io_service_t {
        for p in products {
            guard let m = IOServiceMatching("IOUSBHostInterface") as NSMutableDictionary? else { continue }
            m["idVendor"] = vendor; m["idProduct"] = p; m["bConfigurationValue"] = 1; m["bInterfaceNumber"] = 0
            let s = IOServiceGetMatchingService(kIOMainPortDefault, m)
            if s != 0 { return s }
        }
        return 0
    }

    func open() async throws {
        let s = Self.service()
        guard s != 0 else { throw PrinterUnreachable(errorDescription: "The printer isn't plugged in.") }
        defer { IOObjectRelease(s) }
        do { device = try Device(s) } catch { throw LabelError("Another app is using the printer over USB. Close it and try again.") }
    }
    func write(_ bytes: [UInt8]) async throws { try await call { try $0.write(bytes) } }
    func status() async throws -> PrinterStatus {
        let b = try await call { try $0.status() }
        guard let s = PrinterStatus(usb: b) else { throw LabelError("The printer is connected but didn't answer.") }
        return s
    }
    func close() async { device?.destroy(); device = nil }

    private func call<T: Sendable>(_ f: @escaping @Sendable (Device) throws -> T) async throws -> T {
        guard let device else { throw LabelError("The printer isn't connected.") }
        do {
            return try await withCheckedThrowingContinuation { c in device.queue.async { c.resume(with: Result { try f(device) }) } }
        } catch { throw LabelError(Self.isPresent ? "The printer stopped accepting data." : "The USB cable was unplugged.") }
    }

    /// Everything on it runs on its own queue, because USB calls block.
    private final class Device: @unchecked Sendable {
        let queue = DispatchQueue(label: "labellink.usb")
        private let interface: IOUSBHostInterface
        private let out: IOUSBHostPipe

        init(_ s: io_service_t) throws {
            interface = try IOUSBHostInterface(__ioService: s, options: [], queue: nil, interestHandler: nil)
            var header: UnsafePointer<IOUSBDescriptorHeader>?, address: Int?
            while let e = IOUSBGetNextEndpointDescriptor(interface.configurationDescriptor, interface.interfaceDescriptor, header) {
                // Bulk, towards the printer.
                if e.pointee.bEndpointAddress < 0x80, e.pointee.bmAttributes & 3 == 2 { address = Int(e.pointee.bEndpointAddress) }
                header = UnsafeRawPointer(e).assumingMemoryBound(to: IOUSBDescriptorHeader.self)
            }
            guard let address else { interface.destroy(); throw LabelError("No way to send data.") }
            do { out = try interface.copyPipe(withAddress: address) } catch { interface.destroy(); throw error }
        }
        func write(_ bytes: [UInt8]) throws {
            for start in stride(from: 0, to: bytes.count, by: 4096) {
                let part = Array(bytes[start..<min(start + 4096, bytes.count)])
                var sent = 0
                try out.__sendIORequest(with: NSMutableData(bytes: part, length: part.count), bytesTransferred: &sent, completionTimeout: 60)
                guard sent == part.count else { throw LabelError("Not everything was sent.") }
            }
        }
        func status() throws -> [UInt8] {
            let d = NSMutableData(length: 8)!
            var n = 0
            try interface.__send(IOUSBDeviceRequest(bmRequestType: 0xC1, bRequest: 1, wValue: 0, wIndex: 0, wLength: 8), data: d, bytesTransferred: &n, completionTimeout: 3)
            return Array((d as Data).prefix(n))
        }
        func destroy() { queue.async { self.interface.destroy() } }
    }
}
