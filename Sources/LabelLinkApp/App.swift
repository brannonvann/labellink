import AppKit
import LabelCore
import SwiftUI

/// A normal app with a Dock icon and a window. Started by the command line tool or an AI client, it
/// stays in the menu bar until someone opens it, so background prints don't steal the screen.
@main @MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private let doc = Document()
    private var item: NSStatusItem?
    private var server: ServiceServer?

    static func main() {
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(CommandLine.arguments.contains("--background") ? .accessory : .regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let background = CommandLine.arguments.contains("--background")
        let s = ServiceServer { await PrintService.shared.handle($0) }
        do {
            guard try s.start() else {
                // Another copy is already running: hand over to it.
                if !background { _ = try? ServiceClient.send(ServiceRequest(.show)) }
                return NSApp.terminate(nil)
            }
            server = s
        } catch { NSAlert(error: error).runModal() }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "tag", accessibilityDescription: "labellink")
        let menu = NSMenu()
        menu.addItem(withTitle: "Open labellink", action: #selector(showWindow), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        self.item = item
        NSApp.mainMenu = mainMenu()
        NSApp.servicesProvider = self
        NotificationCenter.default.addObserver(self, selector: #selector(showWindow), name: .showWindow, object: nil)
        if !background { showWindow() }
        if let path = ProcessInfo.processInfo.environment["LABELLINK_SCREENSHOT"], ProcessInfo.processInfo.environment["LABELLINK_SIMULATE"] == "1" { takeScreenshot(path) }
    }

    /// Pictures of the window for the docs, with sample labels. Only works with the simulated printer.
    private func takeScreenshot(_ path: String) {
        let state = ProcessInfo.processInfo.environment["LABELLINK_SCREENSHOT_STATE"] ?? "several"
        let doc = Document(), service = PrintService.shared
        func rows(_ texts: [String]) { doc.rows = texts.map { LabelRow(values: ["Text": $0]) } }
        switch state {
        case "first": break
        case "typing": rows(["Bin 1-20", "https://example.com"]); doc.selected = nil
        case "bin", "wifi":
            doc.open(Starter.all()[state == "bin" ? 1 : 4])
            if state == "bin" { doc.rows = [("Cables", "BIN-01"), ("M4 bolts", "BIN-02")].map { LabelRow(values: ["Text": $0, "QR code": $1]) }; doc.remember() }
        case "strip": rows(["R1", "R2", "C1", "C2"]); doc.finish = .strip
        case "held":
            rows(["Kitchen"]); doc.finish = .hold
            _ = try? service.submit(doc.job())
            rows(["Garage"])
        default:
            doc.design = LabelSpec([.qr("{{QR code}}"), .text("{{Text}}")])
            doc.rows = [("Cables\nUSB-C", "BIN-01"), ("M4 bolts", "BIN-02"), ("Batteries 🔋", "BIN-03")].map { LabelRow(values: ["Text": $0, "QR code": $1]) }
        }
        window?.contentView = NSHostingView(rootView: MainView(service: service, doc: doc, showStyle: state == "style"))
        Task {
            await pause(2)
            _ = await wait(60) { !service.jobs.contains { !$0.isFinished } }
            await pause(1)
            guard let v = window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            NSApp.terminate(nil)
        }
    }

    /// Text selected in any app, from its Services menu: one label per line.
    @objc func makeLabels(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let s = board.string(forType: .string) else { return }
        doc.addPasted(s)
        showWindow()
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return false }

    @objc func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "labellink"
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentMinSize = NSSize(width: 960, height: 520)
            w.contentView = NSHostingView(rootView: MainView(service: .shared, doc: doc))
            w.center()
            w.setFrameAutosaveName("main")
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func mainMenu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, String, String)]) {
            let m = NSMenu(title: title), i = NSMenuItem()
            for (t, a, k) in items { m.addItem(withTitle: t, action: Selector(a), keyEquivalent: k) }
            i.submenu = m; bar.addItem(i)
        }
        add("labellink", [("Hide labellink", "hide:", "h"), ("Quit labellink", "terminate:", "q")])
        add("Edit", [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")])
        add("Window", [("Close", "performClose:", "w"), ("Minimise", "performMiniaturize:", "m")])
        return bar
    }
}
