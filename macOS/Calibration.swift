import AppKit

/// Rectangles are fractions of the original window image, with a top-left origin.
struct TimelineAreas: Codable {
    let ruler: CGRect
    let music: CGRect
}

@MainActor
final class CalibrationCanvas: NSView {
    let image: NSImage
    var completed: ((TimelineAreas) -> Void)?
    var instruction: ((String) -> Void)?
    private var start: CGPoint?
    private var current: CGRect?
    private var ruler: CGRect?
    override var isFlipped: Bool { true }

    init(image: CGImage) {
        self.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }

    private var imageRect: CGRect {
        let fit = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        return CGRect(x:(bounds.width-size.width)/2, y:(bounds.height-size.height)/2,
                      width:size.width, height:size.height)
    }
    private func normalized(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from:nil)
        let area = imageRect
        return CGPoint(x:max(0,min(1,(point.x-area.minX)/area.width)),
                       y:max(0,min(1,(point.y-area.minY)/area.height)))
    }
    override func mouseDown(with event: NSEvent) {
        guard imageRect.contains(convert(event.locationInWindow, from:nil)) else { return }
        start = normalized(event)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = normalized(event)
        current = CGRect(x:min(start.x,end.x), y:min(start.y,end.y),
                         width:abs(end.x-start.x), height:abs(end.y-start.y))
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        mouseDragged(with:event)
        defer { start = nil; current = nil; needsDisplay = true }
        guard let current, current.width >= 0.06, current.height >= 0.004 else {
            instruction?("请按住鼠标框出一整行，至少覆盖一小段横向时间。")
            return
        }
        if let ruler {
            guard current.midY > ruler.maxY, current.intersection(ruler).isEmpty else {
                instruction?("请在标尺下方框选音乐片段所在轨道。"); return
            }
            completed?(TimelineAreas(ruler:ruler, music:current))
        } else {
            ruler = current
            instruction?("第二步　框选音乐轨的横向工作区域，包含带颜色的音乐片段及两侧空白。")
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill(); bounds.fill()
        let dest = imageRect
        image.draw(in:dest, from:.zero, operation:.copy, fraction:1, respectFlipped:true, hints:nil)
        for (region,color) in [(ruler,NSColor.systemYellow),(current,NSColor.systemTeal)] {
            guard let region else { continue }
            let rect = CGRect(x:dest.minX+region.minX*dest.width,y:dest.minY+region.minY*dest.height,
                              width:region.width*dest.width,height:region.height*dest.height)
            color.withAlphaComponent(0.20).setFill(); rect.fill()
            color.setStroke(); let border=NSBezierPath(rect:rect); border.lineWidth=2; border.stroke()
        }
    }
}
