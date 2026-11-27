import AppKit
import SwiftUI
import ApplicationServices
import Combine

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let store = SettingsStore()
    private let model = TranslationModel()
    private let monitor = SelectionMonitor()
    private var statusItem: NSStatusItem?
    private var iconPanel: NSPanel?
    private var resultPanel: NSPanel?
    private var settingsWindow: NSWindow?
    private var selection: TextSelection?
    private var localMonitor: Any?
    private var activationObserver: NSObjectProtocol?
    private var permissionTimer: Timer?
    private var settingsSubscription: AnyCancellable?
    private let permission = PermissionStatus()

    /// 创建菜单栏与只读选区监听，首次启动打开配置，不在启动时申请或读取凭证。
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configureMainMenu()
        configureStatusItem()
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        permission.granted = AXIsProcessTrusted()
        monitor.isEnabled = { [weak self] in !(self?.store.settings.enabledChannels.isEmpty ?? true) }
        monitor.onSelection = { [weak self] selection in self?.showIcon(for: selection) }
        monitor.onDismiss = { [weak self] in self?.dismissTranslation() }
        monitor.onStatus = { [weak self] status in self?.permission.selectionStatus = status }
        monitor.start()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .keyDown, event.keyCode == 53 {
                    self?.dismissTranslation()
                } else if event.type == .leftMouseDown,
                          event.window !== self?.iconPanel, event.window !== self?.resultPanel {
                    self?.dismissTranslation()
                }
            }
            return event
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard application?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                self?.dismissTranslation()
            }
        }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermission() }
        }
        settingsSubscription = store.$settings.dropFirst().sink { [weak self] _ in
            self?.dismissTranslation()
        }
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            showSettings()
        }
    }

    /// 退出时取消网络、事件与通知监听。
    func applicationWillTerminate(_ notification: Notification) {
        model.cancel()
        monitor.stop()
        permissionTimer?.invalidate()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    /// 用户再次打开正在运行的菜单栏程序时显示设置入口。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    /// 菜单栏提供设置、手动试译与退出，不需要 Dock 图标。
    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let iconURL = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"),
           let image = NSImage(contentsOf: iconURL) {
            image.size = NSSize(width: 18, height: 18)
            image.isTemplate = true
            image.accessibilityDescription = "SayIt 英文表达"
            item.button?.image = image
        }
        item.button?.toolTip = "SayIt · 用英文怎么说"
        let menu = NSMenu()
        menu.addItem(withTitle: "SayIt · 英文表达", action: nil, keyEquivalent: "")
        let settingsItem = menu.addItem(withTitle: "设置与试译…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(.separator())
        let quitItem = menu.addItem(withTitle: "退出 SayIt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp
        item.menu = menu
        statusItem = item
    }

    /// 为原生输入框保留常用编辑快捷键，菜单栏应用也能正常粘贴凭证。
    private func configureMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 SayIt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        for (title, selector, key) in [
            ("撤销", Selector(("undo:")), "z"), ("剪切", #selector(NSText.cut(_:)), "x"),
            ("复制", #selector(NSText.copy(_:)), "c"), ("粘贴", #selector(NSText.paste(_:)), "v"),
            ("全选", #selector(NSText.selectAll(_:)), "a")
        ] {
            editMenu.addItem(withTitle: title, action: selector, keyEquivalent: key)
        }
        editItem.submenu = editMenu
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    /// 设置窗口重复打开时复用，保留未保存的密钥输入。
    @objc private func showSettings() {
        dismissTranslation()
        if settingsWindow == nil {
            let height = min(560, (NSScreen.main?.visibleFrame.height ?? 640) - 80)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: height),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "SayIt 设置"
            window.isReleasedWhenClosed = false
            window.contentMinSize = CGSize(width: 520, height: 420)
            window.contentMaxSize = CGSize(width: 520, height: 900)
            window.center()
            settingsWindow = window
            updateSettingsContent()
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// 设置与权限独立观察，授权状态变化不会丢失尚未保存的密钥输入。
    private func updateSettingsContent() {
        settingsWindow?.contentView = NSHostingView(rootView: SettingsView(
            store: store, permission: permission,
            requestPermission: { [weak self] in self?.openPermissionSettings() },
            checkPermission: { [weak self] in self?.refreshPermission() },
            translate: { [weak self] text in self?.showManualTranslation(text) }
        ))
    }

    /// 仅在用户点击授权时触发系统辅助功能提示并打开对应设置页。
    private func openPermissionSettings() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 系统授权可以在程序运行时变化，只在实际变化时更新界面。
    private func refreshPermission() {
        let granted = AXIsProcessTrusted()
        guard granted != permission.granted else { return }
        permission.granted = granted
        if granted { monitor.start() } else { monitor.stop(); dismissTranslation() }
    }

    /// 新选区替换旧浮层；图标窗口不可成为键盘焦点。
    private func showIcon(for selection: TextSelection) {
        guard !store.settings.enabledChannels.isEmpty else { return }
        dismissTranslation()
        self.selection = selection
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: SelectionButton { [weak self] in self?.showTranslation() })
        panel.isFloatingPanel = true
        configureFloatingWindow(panel, size: CGSize(width: 22, height: 22), near: selection.bounds)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.orderFrontRegardless()
        iconPanel = panel
    }

    /// 点击图标后才创建请求与可复制的结果面板，保持原应用为前台应用。
    private func showTranslation() {
        guard let selection else { return }
        iconPanel?.orderOut(nil)
        iconPanel = nil
        resultPanel?.orderOut(nil)
        model.translate(selection.text, settings: store.settings)
        let panel = FloatingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.contentView = NSHostingView(rootView: TranslationPanel(
            model: model, openSettings: { [weak self] in self?.showSettings() },
            retry: { [weak self] in self?.retryTranslation() },
            close: { [weak self] in self?.dismissTranslation() }
        ))
        let channelCount = max(1, store.settings.enabledChannels.count)
        let height = CGFloat(channelCount * 22 + 8 + channelCount - 1)
        configureFloatingWindow(panel, size: CGSize(width: 320, height: height), near: selection.bounds)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.orderFrontRegardless()
        resultPanel = panel
    }

    /// 设置中的手动试译复用同一结果面板，供权限未授权时配置服务。
    private func showManualTranslation(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        dismissTranslation()
        let frame = settingsWindow?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        selection = TextSelection(text: cleaned, bounds: CGRect(x: frame.midX - 160, y: frame.midY, width: 320, height: 1))
        showTranslation()
    }

    /// 系统服务直接接收宿主应用主动提供的选中文字，不依赖辅助功能或读取全局剪贴板。
    @objc func translateSelection(_ pasteboard: NSPasteboard, userData: String?,
                                  error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pasteboard.string(forType: .string)
                ?? pasteboard.string(forType: NSPasteboard.PasteboardType("NSStringPboardType")) else {
            error.pointee = "未收到选中文字，请在支持文本服务的应用中选择文字后重试。" as NSString
            return
        }
        do {
            let cleaned = try TranslationService.validatedText(text)
            dismissTranslation()
            permission.selectionStatus = "已通过系统服务收到选中文字。"
            let point = NSEvent.mouseLocation
            selection = TextSelection(text: cleaned, bounds: CGRect(x: point.x, y: point.y, width: 1, height: 1))
            showTranslation()
        } catch let validationError {
            error.pointee = validationError.localizedDescription as NSString
        }
    }

    /// 重新翻译使用当前保存的配置，并取消上一轮未完成请求。
    private func retryTranslation() {
        guard let selection else { return }
        model.translate(selection.text, settings: store.settings)
    }

    /// 两种浮层共享位置和窗口级别，跨桌面显示但不出现在窗口切换列表。
    private func configureFloatingWindow(_ panel: NSPanel, size: CGSize, near bounds: CGRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(bounds) } ?? NSScreen.main
        guard let screen else { return }
        panel.setContentSize(size)
        panel.setFrameOrigin(SelectionGeometry.panelOrigin(size: size, selection: bounds, visibleFrame: screen.visibleFrame))
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
    }

    /// 隐藏结果并取消网络任务，点击外部后不保留旧选区。
    private func dismissTranslation() {
        monitor.cancelPendingRead()
        iconPanel?.orderOut(nil)
        resultPanel?.orderOut(nil)
        iconPanel = nil
        resultPanel = nil
        selection = nil
        model.cancel()
    }
}

@main
enum SayItApp {
    /// 使用 AppKit 生命周期运行原生菜单栏应用。
    @MainActor static func main() {
        let application = NSApplication.shared
        let controller = AppController()
        application.delegate = controller
        application.run()
        withExtendedLifetime(controller) {}
    }
}
