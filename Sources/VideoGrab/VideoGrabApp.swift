import AppKit

@main
@MainActor
final class VideoGrabApp: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    static func main() {
        let app = NSApplication.shared
        let delegate = VideoGrabApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installKeyboardCommands()
        HUDPanelController.shared.start()
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "VideoGrab.workspaceSeen") || FileManager.default.fileExists(atPath: TaskStore().file.path) {
            MainWindowController.shared.show(tab: .downloads)
            defaults.set(true, forKey: "VideoGrab.workspaceSeen")
        }
        let hotkey = GlobalHotkeyManager.shared
        hotkey.onTrigger = { HUDPanelController.shared.toggleExpanded() }
        hotkey.setEnabled(HUDPreferences.shared.globalHotkeyEnabled)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindowController.shared.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.pauseDownload()
    }

    @objc private func showSettings() {
        MainWindowController.shared.show(tab: .settings)
    }

    @objc private func togglePanel() {
        HUDPanelController.shared.toggleExpanded()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(togglePanel) || HUDPreferences.shared.globalHotkeyEnabled
    }

    // 应用内的按键不能依赖主窗口存活。其他应用在前台时由全局热键接管。
    private func installKeyboardCommands() {
        let main = NSMenu()
        let app = NSMenu(title: "VideoGrab")
        let panel = app.addItem(withTitle: "切换悬浮窗", action: #selector(togglePanel), keyEquivalent: "d")
        panel.keyEquivalentModifierMask = [.control, .option]
        panel.target = self
        app.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        app.addItem(.separator())
        app.addItem(withTitle: "退出 VideoGrab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: app.title, action: nil, keyEquivalent: "").submenu = app

        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
            .keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }
}
