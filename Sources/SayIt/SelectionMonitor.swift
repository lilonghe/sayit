import AppKit
@preconcurrency import ApplicationServices

struct TextSelection {
    let text: String
    let bounds: CGRect
}

struct SelectionReadState {
    private(set) var requestID = UUID()
    private(set) var mousePoint: CGPoint?

    /// 通知只刷新请求编号，保留本次鼠标选择的命中点与定位锚点。
    mutating func prepare(mousePoint: CGPoint?) {
        requestID = UUID()
        if let mousePoint { self.mousePoint = mousePoint }
    }

    /// 新交互或切换应用使旧结果失效，必要时同时清除鼠标锚点。
    mutating func invalidate(clearMousePoint: Bool = false) {
        requestID = UUID()
        if clearMousePoint { mousePoint = nil }
    }
}

enum SelectionGeometry {
    /// AX 使用主屏左上原点，AppKit 使用主屏左下原点，多屏也沿用同一转换。
    static func appKitRect(_ bounds: CGRect, primaryTop: CGFloat) -> CGRect? {
        guard !bounds.isNull, !bounds.isInfinite, bounds.width > 0, bounds.height > 0,
              bounds.origin.x.isFinite, bounds.origin.y.isFinite, primaryTop.isFinite else { return nil }
        return CGRect(x: bounds.minX, y: primaryTop - bounds.maxY, width: bounds.width, height: bounds.height)
    }

    /// 面板优先放选区上方，空间不足时移到下方，并约束到当前屏幕可见区域。
    static func panelOrigin(size: CGSize, selection: CGRect, visibleFrame: CGRect) -> CGPoint {
        guard size.width > 0, size.height > 0, !visibleFrame.isEmpty else { return selection.origin }
        let margin: CGFloat = 8
        let x = min(max(selection.minX, visibleFrame.minX + margin), visibleFrame.maxX - size.width - margin)
        let above = selection.maxY + margin
        let y = above + size.height <= visibleFrame.maxY - margin ? above : selection.minY - size.height - margin
        return CGPoint(x: max(visibleFrame.minX + margin, x),
                       y: max(visibleFrame.minY + margin, min(y, visibleFrame.maxY - size.height - margin)))
    }
}

@MainActor
final class SelectionMonitor {
    var onSelection: ((TextSelection) -> Void)?
    var onDismiss: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var isEnabled: () -> Bool = { true }
    private var globalMonitor: Any?
    private var pendingRead: DispatchWorkItem?
    private var selectionObserver: AXObserver?
    private var observedApplication: AXUIElement?
    private var observedElement: AXUIElement?
    private var activationObserver: NSObjectProtocol?
    private let accessibilityQueue = DispatchQueue(label: "com.llh.sayit.accessibility", qos: .userInitiated)
    private var readState = SelectionReadState()
    private var focusRequestID = UUID()

    /// 权限授予后安装一次只读事件监听，不修改事件、不模拟复制。
    func start() {
        guard globalMonitor == nil, AXIsProcessTrusted() else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .keyUp, .scrollWheel]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handle(event)
            }
        }
        onStatus?(globalMonitor == nil ? "未能安装选区事件监听。" : "划词监听已启动，等待选择文字。")
        observeFrontmostApplication()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.observeFrontmostApplication() }
        }
    }

    /// 停用时移除事件监听及排队读取，应用退出后不留下监听资源。
    func stop() {
        cancelPendingRead()
        readState.invalidate(clearMousePoint: true)
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil
        stopSelectionObserver()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
    }

    /// 随前台应用切换订阅真实的辅助功能选区通知，不依赖输入设备事件才能发现选择。
    private func observeFrontmostApplication() {
        cancelPendingRead()
        readState.invalidate(clearMousePoint: true)
        stopSelectionObserver()
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var observer: AXObserver?
        let result = AXObserverCreate(app.processIdentifier, { _, _, notification, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let monitor = Unmanaged<SelectionMonitor>.fromOpaque(context).takeUnretainedValue()
                if notification as String == kAXFocusedUIElementChangedNotification {
                    monitor.observeFocusedElement()
                } else if monitor.isEnabled() {
                    monitor.scheduleRead()
                }
            }
        }, &observer)
        guard result == .success, let observer else {
            onStatus?("\(app.localizedName ?? "当前应用")：无法订阅选区通知（AX \(result.rawValue)）。")
            return
        }
        selectionObserver = observer
        observedApplication = application
        let context = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
        accessibilityQueue.async {
            AXObserverAddNotification(observer, application, kAXFocusedUIElementChangedNotification as CFString,
                                      UnsafeMutableRawPointer(bitPattern: context))
            AXObserverAddNotification(observer, application, kAXSelectedTextChangedNotification as CFString,
                                      UnsafeMutableRawPointer(bitPattern: context))
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observeFocusedElement()
    }

    /// 选区通知属于实际文本控件，焦点改变后移除旧控件订阅再监听新控件。
    private func observeFocusedElement() {
        guard let observer = selectionObserver, let application = observedApplication else { return }
        let oldElement = observedElement
        observedElement = nil
        focusRequestID = UUID()
        let currentID = focusRequestID
        let context = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
        accessibilityQueue.async { [weak self] in
            if let oldElement {
                AXObserverRemoveNotification(observer, oldElement, kAXSelectedTextChangedNotification as CFString)
            }
            guard let element = SelectionReader.focusedElement(in: application) else { return }
            DispatchQueue.main.async {
                guard let self, self.focusRequestID == currentID, self.selectionObserver === observer else { return }
                self.observedElement = element
                self.accessibilityQueue.async {
                    AXObserverAddNotification(observer, element, kAXSelectedTextChangedNotification as CFString,
                                              UnsafeMutableRawPointer(bitPattern: context))
                }
            }
        }
    }

    /// 先移除运行循环源再释放观察者，避免切换应用后处理旧应用的通知。
    private func stopSelectionObserver() {
        focusRequestID = UUID()
        if let selectionObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(selectionObserver), .commonModes)
        }
        selectionObserver = nil
        observedApplication = nil
        observedElement = nil
    }

    /// 只在可能完成选择时读取；其他点击、滚动或按键让旧选区浮层消失。
    private func handle(_ event: NSEvent) {
        cancelPendingRead()
        readState.invalidate(clearMousePoint: true)
        guard isEnabled() else { onDismiss?(); return }
        switch event.type {
        case .leftMouseDown, .scrollWheel:
            onDismiss?()
        case .leftMouseUp:
            scheduleRead(mousePoint: NSEvent.mouseLocation)
        case .keyUp:
            if event.modifierFlags.contains(.shift)
                || (event.modifierFlags.contains(.command) && event.keyCode == 0) {
                scheduleRead()
            } else {
                onDismiss?()
            }
        default: break
        }
    }

    /// 取消排队任务并作废在后台读取中的结果，不阻塞界面等待 AX 返回。
    func cancelPendingRead() {
        pendingRead?.cancel()
        pendingRead = nil
        readState.invalidate()
    }

    /// 防抖后在串行后台队列查询 AX，回到主线程时校验请求、应用和开关。
    private func scheduleRead(mousePoint: CGPoint? = nil) {
        onDismiss?()
        cancelPendingRead()
        readState.prepare(mousePoint: mousePoint)
        onStatus?("收到选区事件，正在读取文字。")
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let primaryTop = NSScreen.screens.first?.frame.maxY else { return }
        let pid = app.processIdentifier
        let currentID = readState.requestID
        let anchor = readState.mousePoint
        let screenFrames = NSScreen.screens.map(\.frame)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.readState.requestID == currentID, self.isEnabled(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            let read = DispatchWorkItem { [weak self] in
                let selection = SelectionReader.readSelection(
                    pid: pid, mousePoint: anchor, primaryTop: primaryTop, screenFrames: screenFrames
                )
                DispatchQueue.main.async {
                    guard let self, self.readState.requestID == currentID, self.isEnabled(),
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                    self.onStatus?(selection == nil
                        ? "\(app.localizedName ?? "当前应用")：未读取到有效选中文字或位置。"
                        : "已读取选区，显示翻译图标。")
                    if let selection { self.onSelection?(selection) }
                }
            }
            self.pendingRead = read
            self.accessibilityQueue.async(execute: read)
        }
        pendingRead = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }
}

private enum SelectionReader {
    /// 同时检查焦点控件、鼠标下控件及其父层级，兼容浏览器把选区挂在容器上的情况。
    static func readSelection(pid: pid_t, mousePoint: CGPoint?, primaryTop: CGFloat, screenFrames: [CGRect]) -> TextSelection? {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier, primaryTop.isFinite,
              !screenFrames.isEmpty, AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        let focused = focusedElement(in: application)
        let hit = mousePoint.flatMap {
            element(at: CGPoint(x: $0.x, y: primaryTop - $0.y))
        }
        var candidates: [AXUIElement] = []
        if let focused { candidates.append(contentsOf: ancestors(of: focused)) }
        if let hit { candidates.append(contentsOf: ancestors(of: hit)) }
        guard let match = candidates.lazy.compactMap(selectedText(in:)).first else { return nil }
        let bounds = selectionBounds(for: match, mousePoint: mousePoint, primaryTop: primaryTop)
        guard let bounds, screenFrames.contains(where: { $0.intersects(bounds) }) else { return nil }
        return TextSelection(text: match.text, bounds: bounds)
    }

    /// 读取应用当前聚焦控件；浏览器常把焦点放在 WebArea 而不是文字节点。
    static func focusedElement(in application: AXUIElement) -> AXUIElement? {
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return (focused as! AXUIElement)
    }

    /// 用系统级 AX 命中测试获取鼠标下最具体的控件。
    private static func element(at point: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else {
            return nil
        }
        return hit
    }

    /// 从当前控件向上收集父层级，限制深度避免异常辅助功能树造成死循环。
    private static func ancestors(of element: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        var current = element
        for _ in 0..<12 {
            result.append(current)
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
                  let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            current = parent as! AXUIElement
        }
        return result
    }

    /// 从单个 AX 控件读取选中文字和可选的选区范围。
    private static func selectedText(in element: AXUIElement) -> (element: AXUIElement, text: String, range: CFTypeRef?)? {
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard subrole as? String != kAXSecureTextFieldSubrole else { return nil }
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = selected as? String,
              let cleaned = try? TranslationService.validatedText(text) else { return nil }
        var range: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range)
        return (element, cleaned, range)
    }

    /// 优先使用选区精确边界；浏览器不提供时用鼠标位置，键盘选择则退化到控件框架。
    private static func selectionBounds(
        for selection: (element: AXUIElement, text: String, range: CFTypeRef?),
        mousePoint: CGPoint?, primaryTop: CGFloat
    ) -> CGRect? {
        if let range = selection.range, CFGetTypeID(range) == AXValueGetTypeID() {
            var boundsValue: CFTypeRef?
            let error = AXUIElementCopyParameterizedAttributeValue(
                selection.element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &boundsValue
            )
            if error == .success, let boundsValue, CFGetTypeID(boundsValue) == AXValueGetTypeID() {
                let value = boundsValue as! AXValue
                var bounds = CGRect.zero
                if AXValueGetType(value) == .cgRect, AXValueGetValue(value, .cgRect, &bounds),
                   let converted = SelectionGeometry.appKitRect(bounds, primaryTop: primaryTop) {
                    return converted
                }
            }
        }
        if let mousePoint {
            return CGRect(x: mousePoint.x, y: mousePoint.y, width: 1, height: 1)
        }
        return elementBounds(selection.element, primaryTop: primaryTop)
    }

    /// 辅助功能控件通常用 AXPosition 与 AXSize 描述屏幕框架，同样需要转换为 AppKit 坐标。
    private static func elementBounds(_ element: AXUIElement, primaryTop: CGFloat) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, CFGetTypeID(positionValue) == AXValueGetTypeID(),
              let sizeValue, CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return SelectionGeometry.appKitRect(
            CGRect(origin: position, size: size), primaryTop: primaryTop
        )
    }
}
