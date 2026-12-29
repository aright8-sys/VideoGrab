import AppKit
import SwiftUI

@MainActor
final class MainWindowRouter: ObservableObject {
    @Published var selectedTab: MainWindowTab = .downloads
    @Published var settingsPage: Int = 0
}

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    static let shared = MainWindowController()

    private let router = MainWindowRouter()
    private var window: NSWindow?

    private override init() {
        super.init()
    }

    func show(tab: MainWindowTab? = nil, settingsPage: Int? = nil) {
        if let tab {
            router.selectedTab = tab
        }
        if let settingsPage {
            router.settingsPage = settingsPage
        }
        let win = ensureWindow()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func ensureWindow() -> NSWindow {
        if let window { return window }

        let view = MainWindowView(
            state: AppState.shared,
            prefs: HUDPreferences.shared,
            hudController: HUDPanelController.shared,
            router: router
        )
        let hosting = NSHostingView(rootView: view)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 908, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "VideoGrab"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 754, height: 500)
        win.toolbarStyle = .unified
        win.titlebarSeparatorStyle = .none
        win.center()
        win.setFrameAutosaveName("VideoGrab.Main")
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = hosting
        self.window = win
        return win
    }
}
