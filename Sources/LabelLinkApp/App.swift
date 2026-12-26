import AppKit
import LabelCore
import SwiftUI

/// A normal app with a Dock icon and a window. Started by the command line tool or an AI client, it
/// stays in the menu bar until someone opens it, so background prints don't steal the screen.
@main @MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var window: NSWindow?
    private let doc = Document(library: ProcessInfo.processInfo.environment["LABELLINK_SCREENSHOT"] == nil ? .shared : AppDelegate.sampleLibrary)
    private var hasOpened = false
    private let recentMenu = NSMenu(title: "Open Recent")
    /// Pictures for the docs never touch the real labels.
    private static let sampleLibrary = Library(LabelLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent("labellink-\(UUID().uuidString)/Labels")))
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
        // A file that started the app is already open.
        if !hasOpened, ProcessInfo.processInfo.environment["LABELLINK_SCREENSHOT"] == nil { doc.openLast() }
        // Shortcuts, files and services start the app too, and show the window only if they need it.
        let isNormalStart = n.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if !background, isNormalStart || window != nil { showWindow() } else if window == nil { NSApp.setActivationPolicy(.accessory) }
        if let path = ProcessInfo.processInfo.environment["LABELLINK_SCREENSHOT"], ProcessInfo.processInfo.environment["LABELLINK_SIMULATE"] == "1" { takeScreenshot(path) }
    }

    /// Pictures of the window for the docs, with sample labels. Only works with the simulated printer.
    private func takeScreenshot(_ path: String) {
        let state = ProcessInfo.processInfo.environment["LABELLINK_SCREENSHOT_STATE"] ?? "several"
        let doc = doc, service = PrintService.shared
        func rows(_ texts: [String]) { doc.rows = texts.map { LabelRow(values: ["Text": $0]) } }
        func open(_ title: String) { doc.open(Starter.named(title)!) }
        switch state {
        case "first": break
        case "flag", "wrap":
            open("Cable")
            if state == "wrap" { doc.design.shape = .wrap }
            doc.rows = [("TV", "6"), ("Lamp", "10"), ("Phone", "4")].map { LabelRow(values: ["Text": $0, "cable_mm": $1]) }
        case "tab": open("Tab"); rows(["Taxes", "Car"])
        case "typing": rows(["Freezer 1-20"])
        case "set": open("Numbered"); doc.rows = (1...12).map { LabelRow(values: ["Text": "Box \($0)"]) }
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
        case "kept", "deleted", "search":
            let l = doc.library
            func add(_ title: String, _ t: [String], days: Double, name: String? = nil, pinned: Bool = false) {
                let s = Starter.named(title)!
                var k = Kept(name: name, content: .init(design: s.design, rows: t.map { v in .init(values: Dictionary(s.design.fields.map { ($0, v) }, uniquingKeysWith: { a, _ in a }), copies: 1) }), date: Date().addingTimeInterval(-days * 86400))
                k.isPinned = pinned ? true : nil
                l.put(k)
            }
            add("Text", ["Salt", "Pepper", "Thyme", "Basil", "Cumin"], days: 0.01, name: "Spice rack", pinned: true)
            add("Cable", ["TV", "Lamp", "Router"], days: 0.02)
            add("Numbered", (1...12).map { "Box \($0)" }, days: 1)
            add("Folder", ["Taxes"], days: 2); add("Warning", ["Hot"], days: 40); add("Tab", ["2026"], days: 41); add("Barcode", ["A-0042"], days: 42)
            doc.open(l.list[0])
            doc.flush()
            doc.flush()
            if state == "deleted" { doc.delete(l.list[2]) }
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
        hasOpened = true
        _ = doc.drop(urls)
        showWindow()
    }
    @objc func openLabels(_ sender: Any?) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        showWindow()
        if p.runModal() == .OK { _ = doc.drop(p.urls) }
    }
    @objc func newLabels(_ sender: Any?) { showWindow(); doc.startNew() }
    @objc func openRecent(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let k = doc.library[id] else { return }
        showWindow(); doc.open(k)
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        for k in doc.library.list.sorted(by: { $0.lastUsed > $1.lastUsed }).prefix(25) {
            let t = k.title.isEmpty ? "Labels" : String(k.title.prefix(50)), n = k.content.rows.count
            let i = menu.addItem(withTitle: n > 1 ? "\(t)  (\(n))" : t, action: #selector(openRecent), keyEquivalent: "")
            i.target = self; i.representedObject = k.id; i.state = k.id == doc.openID ? .on : .off
        }
    }
    @objc func saveLabels(_ sender: Any?) { showWindow(); doc.save() }
    @objc func saveLabelsAs(_ sender: Any?) { showWindow(); doc.saveAs() }
    @objc func duplicateLabels(_ sender: Any?) { showWindow(); doc.duplicateOpen() }
    @objc func deleteLabels(_ sender: Any?) { showWindow(); doc.deleteOpen() }
    @objc func findLabels(_ sender: Any?) { showWindow(); NotificationCenter.default.post(name: .findLabels, object: nil) }
    func applicationWillTerminate(_ n: Notification) { doc.flush() }
    func applicationDidResignActive(_ n: Notification) { doc.flush() }
    func applicationDidBecomeActive(_ n: Notification) { Task { await PrintService.shared.refreshIfOld() } }
    @objc func undoLabels(_ sender: Any?) { doc.undo() }
    @objc func redoLabels(_ sender: Any?) { doc.redo() }

    /// Text selected in any app, from its Services menu: one label per line.
    @objc func makeLabels(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let s = board.string(forType: .string) else { return }
        hasOpened = true
        doc.startNew()
        doc.addPasted(s)
        showWindow()
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { show(inFront: false); return false }

    @objc func showWindow() { show(inFront: true) }
    /// A click in the Dock already brings the app to the front. When something else opens it, the person may be typing elsewhere.
    private func show(inFront: Bool) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "labellink"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentMinSize = NSSize(width: 1050, height: 640)
            w.contentView = NSHostingView(rootView: MainView(service: .shared, doc: doc))
            w.center()
            w.setFrameAutosaveName("main")
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        if inFront { NSApp.activate(ignoringOtherApps: true) }
    }

    private func mainMenu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, String, String)]) {
            let m = NSMenu(title: title), i = NSMenuItem()
            for (t, a, k) in items { m.addItem(withTitle: t, action: Selector(a), keyEquivalent: k) }
            i.submenu = m; bar.addItem(i)
        }
        add("labellink", [("Hide labellink", "hide:", "h"), ("Quit labellink", "terminate:", "q")])
        add("File", [("New", "newLabels:", "n"), ("Open…", "openLabels:", "o"), ("Save", "saveLabels:", "s"), ("Save As…", "saveLabelsAs:", "S"), ("Duplicate", "duplicateLabels:", "d"), ("Delete", "deleteLabels:", "")])
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = recentMenu; recentMenu.delegate = self
        bar.items.last?.submenu?.insertItem(recent, at: 2)
        bar.items.last?.submenu?.insertItem(.separator(), at: 3)
        add("Edit", [("Find", "findLabels:", "f"), ("Undo", "undoLabels:", "z"), ("Redo", "redoLabels:", "Z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")])
        add("Window", [("Close", "performClose:", "w"), ("Minimise", "performMiniaturize:", "m")])
        return bar
    }
}
