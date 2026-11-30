import Foundation
import CoreGraphics

private extension URL {
    var localScriptPath: String? {
        guard isFileURL, !path.isEmpty, path != "/",
              host == nil || host == "" || host?.lowercased() == "localhost" else { return nil }
        return standardizedFileURL.path
    }
}

enum DocumentSource: String, CaseIterable {
    case word = "com.microsoft.Word"
    case wps = "com.kingsoft.wpsoffice.mac"

    var displayName: String { self == .word ? "Word" : "WPS 文字" }

    // WPS uses one process for its Writer, spreadsheet, presentation and PDF windows.
    private static let writerExtensions: Set<String> = ["doc", "docx", "docm", "wps", "wpt", "rtf", "txt"]

    func acceptsWindowTitle(_ title: String) -> Bool {
        guard !title.isEmpty else { return false }
        if self == .word { return true }
        return Self.writerExtensions.contains((title as NSString).pathExtension.lowercased())
    }

    func acceptsDocumentURL(_ url: URL) -> Bool {
        guard url.localScriptPath != nil else { return false }
        return self == .word || Self.writerExtensions.contains(url.pathExtension.lowercased())
    }
}

struct ScopeWindow {
    let id: CGWindowID
    let pid: pid_t
    let title: String
    let documentURL: URL?
    let editorToken: UUID?

    init(id: CGWindowID, pid: pid_t, title: String, documentURL: URL? = nil, editorToken: UUID? = nil) {
        self.id = id
        self.pid = pid
        self.title = title
        self.documentURL = documentURL
        self.editorToken = editorToken
    }

    func isSameWindow(as other: ScopeWindow) -> Bool {
        id == other.id && pid == other.pid
    }

    func isSameDocument(as candidate: ScopeWindow, source: DocumentSource = .word) -> Bool {
        guard isSameWindow(as: candidate), title == candidate.title, source.acceptsWindowTitle(title) else { return false }
        switch source {
        case .word:
            guard let selected = documentURL?.localScriptPath else { return false }
            return selected == candidate.documentURL?.localScriptPath
        case .wps:
            guard let editorToken else { return false }
            return editorToken == candidate.editorToken
        }
    }
}

enum ObservationScope: Equatable {
    case jianying, word, wps, outside, manual

    var documentSource: DocumentSource? {
        switch self {
        case .word: return .word
        case .wps: return .wps
        default: return nil
        }
    }
}

enum WindowScope {
    static func pointerHits(_ windowID: CGWindowID, in bounds: CGRect, at pointer: CGPoint?,
                            mainDisplayHeight: CGFloat, windowNumberAt: (CGPoint) -> Int) -> Bool {
        guard let pointer, bounds.contains(pointer), windowID != kCGNullWindowID else { return false }
        // Quartz and AppKit share the primary display's X axis, with opposite global Y axes.
        let appKitPoint = CGPoint(x: pointer.x, y: mainDisplayHeight - pointer.y)
        return windowNumberAt(appKitPoint) == Int(windowID)
    }

    static func resolve(editor: ScopeWindow, word: ScopeWindow?, source: DocumentSource = .word, frontPID: pid_t?,
                        foremost: ScopeWindow?, manuallyPaused: Bool) -> ObservationScope {
        if manuallyPaused { return .manual }
        guard let foremost, frontPID == foremost.pid else { return .outside }
        if editor.isSameWindow(as: foremost) { return .jianying }
        if let word, word.isSameDocument(as: foremost, source: source) {
            return source == .word ? .word : .wps
        }
        return .outside
    }
}

// Keep a small grayscale version of the last saved view. Comparing with the last *saved*
// image also catches a succession of small scrolls without keeping the full screen in RAM.
struct WordViewportHistory {
    private var previous: [UInt8]?

    mutating func shouldSave(_ image: CGImage) -> Bool {
        let width = 192
        let height = 128
        var pixels = [UInt8](repeating: 0, count: width * height)
        let rendered = pixels.withUnsafeMutableBytes { storage -> Bool in
            guard let ctx = CGContext(data: storage.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return false }
        if let previous {
            var changed = 0
            for i in pixels.indices where abs(Int(pixels[i]) - Int(previous[i])) >= 12 {
                changed += 1
            }
            guard changed >= pixels.count / 120 else { return false }
        }
        previous = pixels
        return true
    }
}
