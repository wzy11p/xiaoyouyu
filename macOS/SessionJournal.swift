import AppKit
import ImageIO
import UniformTypeIdentifiers

struct LogEntry: Sendable {
    let time: String
    let source: String
    let statement: String
    let page: URL
}

// Encode evidence and update both local indexes on the same serial queue, in capture order.
final class SessionJournal: @unchecked Sendable {
    let directory: URL
    let indexURL: URL
    private let work = DispatchQueue(label: "local.xinman.edit-evidence", qos: .userInitiated)
    private var explainer = EventDescription()
    private let markdown: FileHandle
    private let review: FileHandle
    private let clock = DateFormatter()
    private let timestamp = ISO8601DateFormatter()
    private var sequence = 0

    init(root: URL) throws {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "\(stamp.string(from: Date())) \(UUID().uuidString.prefix(8))"
        directory = root.appendingPathComponent(name, isDirectory: true)
        indexURL = directory.appendingPathComponent("本次回看.html")
        clock.dateFormat = "HH:mm:ss.SSS"
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let markdownURL = directory.appendingPathComponent("剪辑操作记录.md")
            let heading = "# 剪辑操作记录\n\n时间为本机时钟。每条记录可打开核对画面或暂停状态。\n\n"
            try Data(heading.utf8).write(to: markdownURL)
            try Data(Self.reviewHeader.utf8).write(to: indexURL)
            markdown = try FileHandle(forWritingTo: markdownURL)
            review = try FileHandle(forWritingTo: indexURL)
            try markdown.seekToEnd()
            try review.seekToEnd()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit {
        try? markdown.close()
        try? review.close()
    }

    typealias Completion = @MainActor @Sendable (Result<LogEntry, Error>) -> Void

    func record(_ event: ObservedGesture, areas: TimelineAreas?, completion: @escaping Completion) {
        enqueue(completion) { [self] in
            try append(time: event.time, source: "剪映", statement: explainer.text(event, areas: areas),
                       frames: [("操作前", event.before), ("操作后", event.after)])
        }
    }

    func recordActivity(_ activity: ObservationActivity, completion: @escaping Completion) {
        enqueue(completion) { [self] in
            switch activity {
            case .jianying(let time):
                // The editor may have changed off camera. Don't match an undo to the prior visit.
                explainer = EventDescription()
                return try append(time: time, source: "剪映", statement: "选定的剪映窗口已到前台。")
            case .word(let time, let image):
                return try appendScript(time: time, source: .word, image: image)
            case .wps(let time, let image):
                return try appendScript(time: time, source: .wps, image: image)
            case .gap(let time, let manual):
                let reason = manual ? "已手动暂停采集。" : "当前无法确认选定窗口在前台，采集已暂停。"
                return try append(time: time, source: "暂停", statement: reason)
            }
        }
    }

    private func appendScript(time: Date, source: DocumentSource, image: CGImage) throws -> LogEntry {
        try append(time: time, source: source.displayName, statement: "所选 \(source.displayName) 剧本在前台，已保存当前可见画面。",
                   frames: [("剧本窗口当时的画面", image)])
    }

    private func enqueue(_ completion: @escaping Completion, action: @escaping @Sendable () throws -> LogEntry) {
        work.async {
            let result = Result { try action() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func finishWrites() { work.sync {} }

    private static let style = """
        <style>
        :root { color-scheme: dark; --canvas: #202024; --surface: #2b2b30; --line: #46464d; --ink: #f4f4f6; --secondary: #c0c0c7; }
        * { box-sizing: border-box; }
        body { max-width: 1200px; margin: 2.5rem auto; padding: 0 clamp(1rem, 3vw, 2.5rem); background: var(--canvas); color: var(--ink); font: 16px/1.65 system-ui, sans-serif; }
        h1 { font-size: clamp(1.35rem, 3vw, 1.8rem); line-height: 1.4; }
        h2 { margin: 0 0 .65rem; font-size: 1.05rem; }
        p, time { color: var(--secondary); }
        time { font-variant-numeric: tabular-nums; }
        a { color: var(--ink); text-underline-offset: .2em; }
        a:focus-visible { outline: 2px solid var(--ink); outline-offset: 2px; }
        .entry { margin: 0; border-bottom: 1px solid var(--line); }
        .entry a { display: block; border-radius: 8px; padding: .75rem .5rem; text-decoration: none; }
        .entry a:hover, .entry a:focus-visible { background: var(--surface); }
        .source { margin: 0 .65em; font-weight: 600; }
        main { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 430px), 1fr)); gap: 1rem; }
        section { padding: 1rem; border-radius: 14px; background: var(--surface); }
        img { display: block; width: 100%; height: auto; }
        </style>
        """
    // Each following paragraph is a complete HTML element. Browsers can open the index while recording.
    private static let reviewHeader = """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>本次剪辑回看</title>\(style)</head><body>
        <h1>本次剪辑回看</h1><p>按本机时间排列。点一条记录，可以查看当时保存的证据。</p>

        """

    private static func htmlText(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func frameSection(title: String, image: CGImage?) throws -> String {
        guard let image else { return "<section><h2>\(title)</h2><p>此刻没有取得窗口画面。</p></section>" }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let opts = [kCGImageDestinationLossyCompressionQuality: 0.76] as CFDictionary
        CGImageDestinationAddImage(dest, image, opts)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return "<section><h2>\(title)</h2><img alt='\(title)' src='data:image/jpeg;base64,\((data as Data).base64EncodedString())'></section>"
    }

    private func append(time: Date, source: String, statement: String,
                        frames: [(title: String, image: CGImage?)] = []) throws -> LogEntry {
        let number = sequence + 1
        let name = String(format: "%04d.html", number)
        let page = directory.appendingPathComponent(name)
        let timeText = clock.string(from: time)
        let moment = "<time datetime=\"\(timestamp.string(from: time))\">\(timeText)</time>"
        let safe = Self.htmlText(statement)
        let sections = try frames.map { try Self.frameSection(title: $0.title, image: $0.image) }.joined()
        let detail = """
            <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
            <title>\(source)记录 \(number)</title>\(Self.style)</head><body>
            <nav><a href="本次回看.html">返回本次回看</a></nav><p>\(moment) · \(source)</p>
            <h1>\(safe)</h1><main>\(sections)</main></body></html>
            """
        let row = "<p class=\"entry\"><a href=\"\(name)\">\(moment)<span class=\"source\">\(source)</span>\(safe)</a></p>\n"
        let line = "- [\(timeText)　\(source)　\(statement)](\(name))\n"
        let markdownOffset = try markdown.offset()
        let reviewOffset = try review.offset()
        try Data(detail.utf8).write(to: page, options: .atomic)
        do {
            try markdown.write(contentsOf: Data(line.utf8))
            try review.write(contentsOf: Data(row.utf8))
        } catch {
            try? markdown.truncate(atOffset: markdownOffset)
            try? review.truncate(atOffset: reviewOffset)
            try? FileManager.default.removeItem(at: page)
            throw error
        }
        sequence = number
        return LogEntry(time: timeText, source: source, statement: statement, page: page)
    }
}
