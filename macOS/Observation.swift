import AppKit
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit

fileprivate struct BoundEditor {
    let element: AXUIElement
    let token = UUID()
}

struct CaptureWindow {
    let id: CGWindowID
    let title: String
    let bounds: CGRect
    let pid: pid_t
    fileprivate let source: SCWindow
    fileprivate var documentURL: URL?
    fileprivate var editor: BoundEditor?

    fileprivate var documentSource: DocumentSource? {
        source.owningApplication.flatMap { DocumentSource(rawValue: $0.bundleIdentifier) }
    }

    fileprivate var identity: ScopeWindow {
        ScopeWindow(id: id, pid: pid, title: title, documentURL: documentURL, editorToken: editor?.token)
    }
}

enum ObservationActivity {
    case jianying(Date)
    case word(Date, CGImage)
    case wps(Date, CGImage)
    case gap(Date, manual: Bool)
}

enum GestureKind { case click, drag, undo, redo }

struct ObservedGesture {
    let kind: GestureKind
    let start: CGPoint
    let end: CGPoint
    let before: CGImage?
    let after: CGImage?
    let time: Date
}

private struct WindowView {
    let bounds: CGRect
    let current: ScopeWindow
    let foremost: ScopeWindow?
    let ownsPointer: Bool
}

private struct Press {
    let point: CGPoint
    let before: CGImage?
}

private struct PendingGesture {
    let kind: GestureKind
    let start: CGPoint
    let end: CGPoint
    let before: CGImage?
    let time = Date()
}

struct ObservationError: LocalizedError {
    let errorDescription: String?
    let requiresScreenRecordingPermission: Bool
    static let screenRecordingInstructions = "请点「打开录屏权限」，在「录屏与系统录音」点 ＋ 选中当前的小游鱼.app 并开启。按系统提示重新打开小游鱼，再点「读取窗口」。"

    init(_ message: String, requiresScreenRecordingPermission: Bool = false) {
        errorDescription = message
        self.requiresScreenRecordingPermission = requiresScreenRecordingPermission
    }

    static func windowListFailure(_ error: Error) -> ObservationError {
        let failure = error as NSError
        let denied = failure.domain == SCStreamError.errorDomain && failure.code == SCStreamError.Code.userDeclined.rawValue
        let detail = denied ? "macOS 拒绝了本应用的录屏请求。" + screenRecordingInstructions : "无法读取窗口列表。"
        return ObservationError(detail + "\n" + error.localizedDescription, requiresScreenRecordingPermission: denied)
    }
}

// Public accessibility attributes expose a saved document's URL without reading
// paragraphs or automating the document editor. Multiple title/geometry matches are
// ambiguous, so require a unique window when binding and the focused one when capturing.
private enum ScriptWindow {
    static func documentURL(for window: ScopeWindow, bounds: CGRect, focusedOnly: Bool) -> URL? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.18)
        let element: AXUIElement
        if focusedOnly {
            guard let value = attribute(app, kAXFocusedWindowAttribute),
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            element = value as! AXUIElement
            guard matchesWindow(element, title: window.title, bounds: bounds) else { return nil }
        } else {
            guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
            let matches = windows.filter { matchesWindow($0, title: window.title, bounds: bounds) }
            guard matches.count == 1, let match = matches.first else { return nil }
            element = match
        }
        guard let value = attribute(element, kAXDocumentAttribute) else { return nil }
        if let url = value as? URL { return url }
        if let string = value as? String {
            return string.hasPrefix("/") ? URL(fileURLWithPath: string) : URL(string: string)
        }
        return nil
    }

    // WPS reuses a window for tabs and may omit AXDocument. Its focused Writer
    // editing surface is a separate AX object for each open document instance.
    static func wpsEditor(for window: ScopeWindow, bounds: CGRect) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.18)
        guard let focusedWindow = element(app, kAXFocusedWindowAttribute),
              matchesWindow(focusedWindow, title: window.title, bounds: bounds),
              let editor = element(app, kAXFocusedUIElementAttribute),
              attribute(editor, kAXRoleAttribute) as? String == kAXSplitGroupRole,
              let parent = element(editor, kAXWindowAttribute), CFEqual(parent, focusedWindow),
              let children = attribute(editor, kAXChildrenAttribute) as? [AXUIElement],
              children.contains(where: { attribute($0, kAXRoleAttribute) as? String == kAXScrollBarRole })
        else { return nil }
        return editor
    }

    private static func element(_ object: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(object, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func matchesWindow(_ element: AXUIElement, title: String, bounds: CGRect) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.18)
        let keys = [kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &result) == .success,
              let values = result as? [AnyObject], values.count == 3,
              (values[0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == title,
              CFGetTypeID(values[1]) == AXValueGetTypeID(),
              CFGetTypeID(values[2]) == AXValueGetTypeID() else { return false }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(values[1] as! AXValue, .cgPoint, &point),
              AXValueGetValue(values[2] as! AXValue, .cgSize, &size) else { return false }
        return abs(bounds.minX - point.x) <= 1 && abs(bounds.minY - point.y) <= 1
            && abs(bounds.width - size.width) <= 1 && abs(bounds.height - size.height) <= 1
    }
}

@MainActor
final class JianyingObserver {
    private static let editorID = "com.lemon.lvpro"
    // The editor keeps a 42 × 42 floating shortcut above its document, also at layer zero.
    // Small overlays can receive the pointer but do not displace the document as a key candidate.
    private static func isSelectable(_ bounds: CGRect) -> Bool {
        bounds.width >= 180 && bounds.height >= 120
    }
    private let inputState = CGEventSourceStateID.combinedSessionState
    private var timer: Timer?
    private var window: CaptureWindow?
    private var documentWindow: CaptureWindow?
    private var scope: ObservationScope?
    private var manuallyPaused = false
    private var viewportHistory = WordViewportHistory()
    private var onActivity: ((ObservationActivity) -> Void)?
    private var session = UUID()
    private var onGesture: ((ObservedGesture) -> Void)?
    private var onStatus: ((String) -> Void)?
    private var lastStatus = ""
    private var wasDown = false
    private var wasUndo = false
    private var press: Press?
    private var pending: PendingGesture?
    private var before: (image: CGImage, uptime: TimeInterval)?
    private var frameTask: Task<Void, Never>?
    private var nextFrameTime: TimeInterval = 0
    private var inputGeneration = 0
    private var lastGeometryCheck: TimeInterval = 0

    func windows() async throws -> [CaptureWindow] {
        try await candidates(bundle: Self.editorID)
    }

    func documentWindows(_ source: DocumentSource) async throws -> [CaptureWindow] {
        try await candidates(bundle: source.rawValue)
    }

    func wordWindows() async throws -> [CaptureWindow] { try await documentWindows(.word) }

    func bindWordDocument(_ candidate: CaptureWindow) throws -> CaptureWindow {
        try bindDocument(candidate, source: .word)
    }

    func bindDocument(_ candidate: CaptureWindow, source: DocumentSource) throws -> CaptureWindow {
        guard candidate.documentSource == source else {
            throw ObservationError("请选择 \(source.displayName) 中的剧本窗口。")
        }
        guard AXIsProcessTrusted() else {
            throw ObservationError("选定具体剧本需要辅助功能权限。请在系统设置的「辅助功能」中允许本工具，再选择剧本。")
        }
        guard let view = lookup(candidate, at: nil), source.acceptsWindowTitle(candidate.title),
              candidate.title == view.current.title else {
            throw ObservationError("所选窗口已变化，请刷新后重新选择剧本。")
        }
        var bound = candidate
        switch source {
        case .word:
            guard let url = ScriptWindow.documentURL(for: view.current, bounds: view.bounds, focusedOnly: false),
                  source.acceptsDocumentURL(url) else {
                throw ObservationError("无法确认 Word 剧本的本地文件地址。请打开已保存到本地的剧本，关闭重叠的同名窗口后重新选择。")
            }
            bound.documentURL = url
        case .wps:
            guard let editArea = ScriptWindow.wpsEditor(for: view.current, bounds: view.bounds) else {
                throw ObservationError("请在 WPS 中点一下要记录的剧本正文，再回小游鱼重新选定这份文档。")
            }
            bound.editor = BoundEditor(element: editArea)
        }
        return bound
    }

    static func readShareableWindows(
        hasAccess: Bool = CGPreflightScreenCaptureAccess(),
        fetch: () async throws -> [SCWindow] = {
            try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true).windows
        }
    ) async throws -> [SCWindow] {
        guard hasAccess else {
            throw ObservationError(ObservationError.screenRecordingInstructions, requiresScreenRecordingPermission: true)
        }
        do {
            return try await fetch()
        } catch {
            throw ObservationError.windowListFailure(error)
        }
    }

    private func candidates(bundle: String) async throws -> [CaptureWindow] {
        let windows = try await Self.readShareableWindows()
        return windows.compactMap { item in
            guard let app = item.owningApplication, app.bundleIdentifier == bundle,
                  item.windowLayer == 0, Self.isSelectable(item.frame) else { return nil }
            let name = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // An untitled document window has no document identity to check when recording.
            if let provider = DocumentSource(rawValue: bundle), !provider.acceptsWindowTitle(name) { return nil }
            return CaptureWindow(id: item.windowID, title: name.isEmpty ? "剪映窗口 " + String(item.windowID) : name,
                                 bounds: item.frame, pid: app.processID, source: item)
        }
    }

    func preview(_ window: CaptureWindow) async throws -> CGImage {
        guard window.source.owningApplication?.bundleIdentifier == Self.editorID else {
            throw ObservationError("时间线校准仅适用于所选剪映窗口。")
        }
        guard let view = lookup(window, at: nil), sameSize(window.bounds, view.bounds) else {
            throw ObservationError("窗口已关闭或尺寸已变化，请刷新窗口列表后重新选择。")
        }
        return try await snapshot(window)
    }

    func start(_ window: CaptureWindow, word: CaptureWindow? = nil,
               onGesture: @escaping (ObservedGesture) -> Void,
               onActivity: @escaping (ObservationActivity) -> Void = { _ in },
               onStatus: @escaping (String) -> Void) throws {
        stop()
        guard let view = lookup(window, at: nil), sameSize(window.bounds, view.bounds) else {
            throw ObservationError("选定窗口已关闭或尺寸改变，请刷新并重新校准。")
        }
        guard window.source.owningApplication?.bundleIdentifier == Self.editorID else {
            throw ObservationError("请选择剪映的编辑窗口。")
        }
        if let word {
            guard let source = word.documentSource, let view = lookup(word, at: nil),
                  let current = verifiedDocument(word, candidate: view.current, bounds: view.bounds, focusedOnly: false),
                  word.identity.isSameDocument(as: current, source: source) else {
                throw ObservationError("所选剧本的文档或编辑区已变化，请重新选择。")
            }
        }
        self.window = window
        self.documentWindow = word
        self.onActivity = onActivity
        self.onGesture = onGesture
        self.onStatus = onStatus
        let timer = Timer(timeInterval: 1.0 / 80.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        status("已开始，请在选定的剪映窗口中操作。")
    }

    func setPaused(_ paused: Bool) {
        guard timer != nil, manuallyPaused != paused else { return }
        manuallyPaused = paused
        if paused {
            transition(to: .manual)
        } else {
            // Re-evaluate the foreground before another frame can enter the journal.
            lastGeometryCheck = -.infinity
            tick()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        deliver(after: nil)
        frameTask?.cancel()
        frameTask = nil
        session = UUID()
        window = nil
        documentWindow = nil
        scope = nil
        manuallyPaused = false
        viewportHistory = WordViewportHistory()
        onActivity = nil
        onGesture = nil
        onStatus = nil
        lastStatus = ""
        press = nil
        pending = nil
        before = nil
        nextFrameTime = 0
        lastGeometryCheck = 0
        inputGeneration = 0
    }

    private func end(_ reason: String) {
        let notify = onStatus
        stop()
        notify?("已停止：" + reason)
    }

    private func status(_ text: String) {
        guard lastStatus != text else { return }
        lastStatus = text
        onStatus?(text)
    }

    private func sameSize(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    // Read the title only for the explicitly selected document window. IDs suffice for
    // detecting another document, so unrelated window titles never enter our state.
    private func lookup(_ target: CaptureWindow, at pointer: CGPoint?) -> WindowView? {
        guard let login = CGSessionCopyCurrentDictionary() as? [String: Any],
              login["CGSSessionScreenIsLocked"] as? Bool != true,
              login[kCGSessionOnConsoleKey as String] as? Bool != false,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return nil }
        let isDocument = target.documentSource != nil
        var foremost: ScopeWindow?
        for info in list {
            guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let owner = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  owner == target.pid,
                  let raw = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw),
                  (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0 else { continue }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            let title = (isDocument && id == target.id)
                ? ((info[kCGWindowName as String] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            let candidate = ScopeWindow(id: id, pid: owner, title: title)
            // Document selection is strict, including an open sheet. Jianying's tiny in-app
            // shortcuts intercept clicks but leave its underlying editor as the candidate.
            let eligible = isDocument ? layer >= 0 && bounds.width > 1 && bounds.height > 1
                                  : layer == 0 && Self.isSelectable(bounds)
            if foremost == nil && eligible { foremost = candidate }
            if id == target.id {
                // A full-display transparent Dock window can precede the editor in the list.
                // Ask which window actually receives clicks at this exact sample instead.
                let ownsPointer = WindowScope.pointerHits(id, in: bounds, at: pointer,
                                                          mainDisplayHeight: CGDisplayBounds(CGMainDisplayID()).height) {
                    NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0)
                }
                return WindowView(bounds: bounds, current: candidate, foremost: foremost, ownsPointer: ownsPointer)
            }
        }
        return nil
    }

    private func verifiedDocument(_ selected: CaptureWindow, candidate: ScopeWindow,
                                  bounds: CGRect, focusedOnly: Bool) -> ScopeWindow? {
        guard selected.identity.isSameWindow(as: candidate), selected.title == candidate.title,
              let source = selected.documentSource else { return nil }
        switch source {
        case .word:
            guard let url = ScriptWindow.documentURL(for: candidate, bounds: bounds, focusedOnly: focusedOnly) else { return nil }
            return ScopeWindow(id: candidate.id, pid: candidate.pid, title: candidate.title, documentURL: url)
        case .wps:
            guard let bound = selected.editor, let current = ScriptWindow.wpsEditor(for: candidate, bounds: bounds),
                  CFEqual(bound.element, current) else { return nil }
            return ScopeWindow(id: candidate.id, pid: candidate.pid, title: candidate.title, editorToken: bound.token)
        }
    }

    private func resolvedScope(_ view: WindowView?, frontPID: pid_t?) -> ObservationScope {
        guard let window else { return .outside }
        var foremost = view?.foremost
        if let documentWindow, !manuallyPaused, frontPID == documentWindow.pid,
           let view, let candidate = foremost {
            foremost = verifiedDocument(documentWindow, candidate: candidate, bounds: view.bounds, focusedOnly: true)
        }
        return WindowScope.resolve(editor: window.identity, word: documentWindow?.identity, source: documentWindow?.documentSource ?? .word,
                                   frontPID: frontPID, foremost: foremost, manuallyPaused: manuallyPaused)
    }

    private func snapshot(_ target: CaptureWindow) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: target.source)
        let config = SCStreamConfiguration()
        let scale = min(1.5, 1920 / max(1, target.bounds.width))
        config.width = max(2, Int((target.bounds.width * scale).rounded()))
        config.height = max(2, Int((target.bounds.height * scale).rounded()))
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.capturesAudio = false
        config.scalesToFit = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private func transition(to next: ObservationScope) {
        guard scope != next else { return }
        deliver(after: nil)
        press = nil
        before = nil
        viewportHistory = WordViewportHistory()
        inputGeneration += 1
        nextFrameTime = 0
        scope = next
        let date = Date()
        switch next {
        case .jianying:
            status("正在记录所选剪映窗口。")
            onActivity?(.jianying(date))
        case .word, .wps:
            if let source = next.documentSource { status("正在记录所选 \(source.displayName) 剧本的可见画面。") }
        case .outside:
            status("自动暂停，等待返回所选窗口。")
            onActivity?(.gap(date, manual: false))
        case .manual:
            status("已手动暂停。")
            onActivity?(.gap(date, manual: true))
        }
    }

    private func tick() {
        guard let editor = window, !manuallyPaused else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let documentWindow, pid == documentWindow.pid {
            // Only sample the visible document. Never inspect its keys, mouse or text.
            guard scope == .jianying || now - lastGeometryCheck >= 0.10 else { return }
            lastGeometryCheck = now
            let route = resolvedScope(lookup(documentWindow, at: nil), frontPID: pid)
            transition(to: route)
            if route.documentSource != nil, now >= nextFrameTime { requestFrame(documentWindow, uptime: now) }
            return
        }
        guard pid == editor.pid else {
            transition(to: .outside)
            return
        }
        let wasRecording = scope == .jianying
        let down = CGEventSource.buttonState(inputState, button: .left)
        let flags = CGEventSource.flagsState(inputState)
        let commandHeld = flags.contains(.maskCommand) && !flags.contains(.maskControl) && !flags.contains(.maskAlternate)
        let transitioning = down != wasDown || commandHeld || wasUndo
        let frameDue = now >= nextFrameTime && press == nil && frameTask == nil
        guard (wasRecording && (transitioning || frameDue)) || scope?.documentSource != nil || now - lastGeometryCheck >= 0.12 else { return }
        lastGeometryCheck = now
        let pointer = CGEvent(source: nil)?.location
        guard let view = lookup(editor, at: pointer),
              resolvedScope(view, frontPID: pid) == .jianying, view.ownsPointer, let pointer else {
            transition(to: .outside)
            return
        }
        guard sameSize(view.bounds, editor.bounds) else { end("剪映窗口尺寸改变，请重新校准。"); return }
        let undo = commandHeld && CGEventSource.keyState(inputState, key: 6)
        if !wasRecording {
            transition(to: .jianying)
            wasDown = down
            wasUndo = undo
            requestFrame(editor, uptime: now)
            return
        }
        let point = CGPoint(x: (pointer.x - view.bounds.minX) / view.bounds.width,
                            y: (pointer.y - view.bounds.minY) / view.bounds.height)
        if down && !wasDown {
            deliver(after: nil)
            inputGeneration += 1
            press = Press(point: point, before: recentFrame(now))
        } else if !down && wasDown, let p = press {
            let distance = hypot((point.x - p.point.x) * view.bounds.width, (point.y - p.point.y) * view.bounds.height)
            record(distance >= 4 ? .drag : .click, from: p.point, to: point, before: p.before, uptime: now)
            press = nil
        }
        if undo && !wasUndo {
            record(flags.contains(.maskShift) ? .redo : .undo, from: point, to: point, before: recentFrame(now), uptime: now)
        }
        wasDown = down
        wasUndo = undo
        if press == nil && now >= nextFrameTime { requestFrame(editor, uptime: now) }
    }

    private func recentFrame(_ now: TimeInterval) -> CGImage? {
        guard let before, now - before.uptime < 1.2 else { return nil }
        return before.image
    }

    private func record(_ kind: GestureKind, from: CGPoint, to: CGPoint, before: CGImage?, uptime: TimeInterval) {
        deliver(after: nil)
        inputGeneration += 1
        pending = PendingGesture(kind: kind, start: from, end: to, before: before)
        self.before = nil
        nextFrameTime = uptime + 0.09
    }

    private func deliver(after: CGImage?) {
        guard let event = pending else { return }
        pending = nil
        onGesture?(ObservedGesture(kind: event.kind, start: event.start, end: event.end,
                                   before: event.before, after: after, time: event.time))
    }

    // Recheck both window identity and foreground around the asynchronous capture. A
    // released gesture may still be reported without an after-image when the user leaves.
    private func canCapture(_ target: CaptureWindow, as expected: ObservationScope) -> Bool {
        guard !manuallyPaused, scope == expected else { return false }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard pid == target.pid else { return false }
        let pointer = expected == .jianying ? CGEvent(source: nil)?.location : nil
        guard let view = lookup(target, at: pointer),
              resolvedScope(view, frontPID: pid) == expected,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        return expected.documentSource != nil || (view.ownsPointer && sameSize(target.bounds, view.bounds))
    }

    private func requestFrame(_ target: CaptureWindow, uptime: TimeInterval) {
        guard frameTask == nil, let expected = scope, expected.documentSource != nil || expected == .jianying else { return }
        nextFrameTime = uptime + (expected.documentSource != nil ? 1.25 : 0.35)
        let token = session
        let generation = inputGeneration
        frameTask = Task { [weak self] in
            guard let self, self.session == token else { return }
            defer { if self.session == token { self.frameTask = nil } }
            guard self.inputGeneration == generation, !Task.isCancelled,
                  self.canCapture(target, as: expected) else { return }
            let started = Date()
            do {
                let image = try await self.snapshot(target)
                guard self.session == token, self.inputGeneration == generation, !Task.isCancelled,
                      self.canCapture(target, as: expected) else { return }
                if let source = expected.documentSource {
                    if self.viewportHistory.shouldSave(image) {
                        self.onActivity?(source == .word ? .word(started, image) : .wps(started, image))
                    }
                } else {
                    self.before = (image, uptime)
                    self.deliver(after: image)
                }
            } catch {
                guard self.session == token, self.inputGeneration == generation, !Task.isCancelled,
                      self.canCapture(target, as: expected) else { return }
                self.end("未能截取所选窗口，请检查系统录屏权限和窗口状态。" + error.localizedDescription)
            }
        }
    }
}
