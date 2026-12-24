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
        PrintService.shared.watchCable()
        NotificationCenter.default.addObserver(self, selector: #selector(showWindow), name: .showWindow, object: nil)
        if ProcessInfo.processInfo.environment["LABELLINK_SCREENSHOT"] == nil { doc.loadDraft() }
        // Shortcuts, files and services start the app too, and show the window only if they need it.
        let isNormalStart = n.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if !background, isNormalStart || window != nil { showWindow() } else if window == nil { NSApp.setActivationPolicy(.accessory) }
        if let path = ProcessInfo.processInfo.environment["LABELLINK_SCREENSHOT"], ProcessInfo.processInfo.environment["LABELLINK_SIMULATE"] == "1" { takeScreenshot(path) }
    }

    /// Pictures of the window for the docs, with sample labels. Only works with the simulated printer.
    private func takeScreenshot(_ path: String) {
        let state = ProcessInfo.processInfo.environment["LABELLINK_SCREENSHOT_STATE"] ?? "several"
        let doc = Document(), service = PrintService.shared
        func rows(_ texts: [String]) { doc.rows = texts.map { LabelRow(values: ["Text": $0]) } }
        func open(_ title: String) { doc.open(Starter.all().first { $0.title == title }!) }
        switch state {
        case "first": break
        case "flag", "wrap":
            open("Cable")
            if state == "wrap" { doc.design.shape = .wrap }
            doc.rows = [("TV", "6"), ("Lamp", "10"), ("Phone", "4")].map { LabelRow(values: ["Text": $0, "cable_mm": $1]) }
        case "tab": open("Tab"); rows(["Taxes", "Car"])
        case "typing": rows(["Freezer 1-20"])
        case "set": open("Numbered"); doc.rows = (110...121).map { LabelRow(values: ["Text": "\($0)"]) }
        case "stopped":
            rows(["Salt", "Pepper", "Thyme", "Basil", "Cumin"])
            _ = try? service.submit(doc.job())
        case "waiting":
            rows(["Kitchen"])
            _ = try? service.submit(doc.job(), waits: true)
        case "ask", "change":
            if state == "change" { rows(["Salt", "Pepper", "Flour", "Sugar"]) }
            doc.ask(state == "ask" ? "my spice rack" : "in Spanish")
            Task { while doc.isThinking { await pause(0.1) }; print(state, doc.message ?? "ok", doc.rows.map { $0.values["Text"] ?? "" }) }
        case "table":
            doc.fill(try! Imported(text: "Item\tShelf\tCode\nM4 bolts\tA1\tBIN-01\nM5 nuts\tA2\tBIN-02\nWashers\tB1\tBIN-03\nSprings\tB2\tBIN-04"))
            doc.design = LabelSpec([.qr("{{Code}}"), .text("{{Item}}", bold: true)])
        case "bin", "wifi":
            open(state == "bin" ? "Bin" : "Wi-Fi")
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
        if ProcessInfo.processInfo.environment["LABELLINK_SCREENSHOT_DARK"] == "1" { NSApp.appearance = NSAppearance(named: .darkAqua) }
        Task {
            await pause(2)
            _ = await wait(state == "waiting" ? 1 : 60) { !service.jobs.contains { !$0.isFinished } }
            await pause(1)
            guard let v = window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            NSApp.terminate(nil)
        }
    }

    func application(_ app: NSApplication, open urls: [URL]) {
        _ = doc.drop(urls)
        showWindow()
    }
    @objc func openLabels(_ sender: Any?) {
        let p = NSOpenPanel()
        showWindow()
        if p.runModal() == .OK, let u = p.url { _ = doc.drop([u]) }
    }
    @objc func saveLabels(_ sender: Any?) { doc.save() }
    func applicationDidBecomeActive(_ n: Notification) { Task { await PrintService.shared.refreshIfOld() } }
    @objc func undoLabels(_ sender: Any?) { doc.undo() }
    @objc func redoLabels(_ sender: Any?) { doc.redo() }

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
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "labellink"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentMinSize = NSSize(width: 1000, height: 640)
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
        add("File", [("Open…", "openLabels:", "o"), ("Save…", "saveLabels:", "s")])
        add("Edit", [("Undo", "undoLabels:", "z"), ("Redo", "redoLabels:", "Z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")])
        add("Window", [("Close", "performClose:", "w"), ("Minimise", "performMiniaturize:", "m")])
        return bar
    }
}
