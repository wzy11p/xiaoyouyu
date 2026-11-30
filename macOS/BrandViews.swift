import AppKit

@MainActor
enum BrandStyle {
    // The workspace follows the graphite app mark. AppKit's dark appearance also
    // supplies matching native menus, focus rings and accessibility contrast.
    static let appearance = NSAppearance(named:.darkAqua)
    private static func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    static let canvas = color(0x17181B)
    static let surface = color(0x232428)
    static let control = color(0x2F3035)
    static let line = color(0x43444A)
    static let ink = color(0xF1F2F3)
    static let secondary = color(0xBABDC4)
    static let disabledInk = color(0x95979E)
    static let accent = color(0xDADCE1)
    static let accentInk = color(0x191A1D)

    static func drawCapsule(in bounds: NSRect, filled: Bool, highlighted: Bool = false) {
        let rect = bounds.insetBy(dx:0.5, dy:0.5)
        let radius = rect.height / 2
        let path = NSBezierPath(roundedRect:rect, xRadius:radius, yRadius:radius)
        let fill = filled ? accent : control
        (highlighted ? fill.blended(withFraction:0.16,of:filled ? .black : .white) ?? fill : fill).setFill()
        path.fill()
        (filled ? accent : line).setStroke()
        path.stroke()
    }

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        return label
    }

    static func card(around content: NSView, padding: NSEdgeInsets) -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 1
        box.cornerRadius = 20
        box.titlePosition = .noTitle
        box.fillColor = surface
        box.borderColor = line
        box.contentViewMargins = .zero
        guard let inner = box.contentView else { return box }
        inner.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: inner.topAnchor, constant: padding.top),
            content.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: padding.left),
            content.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -padding.right),
            content.bottomAnchor.constraint(equalTo: inner.bottomAnchor, constant: -padding.bottom)
        ])
        return box
    }
}

/// Tint the native text's alpha mask, so VoiceOver, metrics and localization
/// use an ordinary label. The narrow reflection runs across the glyphs only.
@MainActor
final class MetallicWordmark: NSTextField {
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            super.draw(dirtyRect)
            return
        }
        let shades = [0.71,0.83,0.98,0.72,0.92]
        let colors = shades.map { shade in
            NSColor(srgbRed:shade, green:shade, blue:min(1,shade + 0.011), alpha:1).cgColor
        }
        guard let gradient = CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB),
                                        colors:colors as CFArray, locations:[0,0.37,0.46,0.56,1]) else {
            super.draw(dirtyRect)
            return
        }
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo:nil)
        super.draw(dirtyRect)
        context.setBlendMode(.sourceIn)
        let top = CGPoint(x:bounds.midX, y:isFlipped ? bounds.minY : bounds.maxY)
        let bottom = CGPoint(x:bounds.midX, y:isFlipped ? bounds.maxY : bounds.minY)
        context.drawLinearGradient(gradient, start:top, end:bottom, options:[])
        context.endTransparencyLayer()
        context.restoreGState()
    }
}

/// Keeps normal AppKit activation, keyboard focus and accessibility while giving the
/// next available action the same muted accent in active and background windows.
@MainActor
final class BrandActionButton: NSButton {
    var primary = false { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize {
        let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
        return NSSize(width: ceil(text.size().width) + 28, height: 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        let filled = primary && isEnabled
        BrandStyle.drawCapsule(in:bounds, filled:filled, highlighted:isHighlighted)
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: isEnabled ? (filled ? BrandStyle.accentInk : BrandStyle.ink) : BrandStyle.disabledInk
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}


// Each picker keeps the real NSPopUpButton menu, selection, keyboard and AX roles.
@MainActor
final class BrandPicker: NSPopUpButton {
    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width:base.width + 8,height:30)
    }

    override func draw(_ dirtyRect: NSRect) {
        BrandStyle.drawCapsule(in:bounds,filled:false,highlighted:isHighlighted)
        let tint = isEnabled ? BrandStyle.ink : BrandStyle.disabledInk
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let text = NSAttributedString(string:titleOfSelectedItem ?? "",attributes:[
            .font:NSFont.systemFont(ofSize:13),.foregroundColor:tint,.paragraphStyle:paragraph
        ])
        let height = ceil(text.size().height)
        text.draw(in:NSRect(x:13,y:(bounds.height-height)/2,width:max(0,bounds.width-39),height:height))
        let x = bounds.maxX - 16, y = bounds.midY
        let offset: CGFloat = isFlipped ? 1.7 : -1.7
        let chevron = NSBezierPath()
        chevron.move(to:CGPoint(x:x-3.5,y:y-offset)); chevron.line(to:CGPoint(x:x,y:y+offset))
        chevron.line(to:CGPoint(x:x+3.5,y:y-offset)); chevron.lineWidth=1.5
        chevron.lineJoinStyle = .round; chevron.lineCapStyle = .round
        tint.setStroke(); chevron.stroke()
    }
}

/// The source option is still a native checkbox; the capsule track echoes its two states.
@MainActor
final class BrandToggle: NSButton {
    override var intrinsicContentSize: NSSize {
        let titleWidth = (title as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:13)]).width
        return NSSize(width:ceil(titleWidth) + 42,height:26)
    }

    override func draw(_ dirtyRect:NSRect) {
        let track = NSRect(x:0,y:bounds.midY-8,width:29,height:16)
        BrandStyle.drawCapsule(in:track,filled:state == .on,highlighted:isHighlighted)
        let thumb = NSRect(x:state == .on ? track.maxX-14 : track.minX+3,y:track.midY-5.5,width:11,height:11)
        (state == .on ? BrandStyle.accentInk : BrandStyle.secondary).setFill()
        NSBezierPath(ovalIn:thumb).fill()
        let text = NSAttributedString(string:title,attributes:[
            .font:NSFont.systemFont(ofSize:13),.foregroundColor:isEnabled ? BrandStyle.ink : BrandStyle.disabledInk
        ])
        text.draw(at:NSPoint(x:39,y:(bounds.height-text.size().height)/2))
    }
}

@MainActor
final class BrandIconView: NSImageView {
    override func draw(_ dirtyRect:NSRect) {
        NSGraphicsContext.saveGraphicsState()
        let radius = min(bounds.width,bounds.height)*0.23
        NSBezierPath(roundedRect:bounds,xRadius:radius,yRadius:radius).addClip()
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
    }
}
