import CoreGraphics
import Foundation

/// All coordinates are fractions of the captured image with a top-left origin.
struct TimelineZones {
    var ruler: CGRect? = nil
    var audio: CGRect? = nil
}

struct Interpretation {
    let text: String
    let confirmed: Bool
    /// Signed displacement measured from the images, as a fraction of image width.
    var normalizedShift: Double? = nil
}

private struct Pixel {
    let r: Int, g: Int, b: Int
    var brightNeutral: Bool { min(r, g, b) > 175 && max(r, g, b) - min(r, g, b) < 34 }
    var colored: Bool { max(r, g, b) - min(r, g, b) >= 28 && max(r, g, b) >= 62 }
}

private struct Strip {
    let originX: Int
    let width: Int
    let height: Int
    let rgba: [UInt8]

    init?(_ image: CGImage, region: CGRect) {
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let pixels = CGRect(x: region.minX * imageBounds.width, y: region.minY * imageBounds.height,
                            width: region.width * imageBounds.width, height: region.height * imageBounds.height)
            .integral.intersection(imageBounds)
        guard !pixels.isNull, pixels.width >= 12, pixels.height >= 3,
              let cropped = image.cropping(to: pixels) else { return nil }
        originX = Int(pixels.minX)
        width = cropped.width
        // Keep every column (the playhead can be one pixel wide) and sample up to 48 rows.
        height = min(48, cropped.height)
        let rowBytes = width * 4
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        context.interpolationQuality = .none
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        rgba = Array(UnsafeBufferPointer(start: data, count: rowBytes * height))
    }

    func pixel(_ x: Int, _ y: Int) -> Pixel {
        let i = (y * width + x) * 4
        return Pixel(r: Int(rgba[i]), g: Int(rgba[i + 1]), b: Int(rgba[i + 2]))
    }

    /// Runs of matching columns in image coordinates, optionally bridging a thin playhead.
    func runs(maxGap: Int, _ matches: (Int) -> Bool) -> [Range<Int>] {
        var result = [Range<Int>]()
        var start: Int?
        var last = 0
        for x in 0..<width where matches(x) {
            if let first = start, x - last - 1 > maxGap {
                result.append((originX + first)..<(originX + last + 1))
                start = nil
            }
            if start == nil { start = x }
            last = x
        }
        if let first = start { result.append((originX + first)..<(originX + last + 1)) }
        return result
    }

    func playheadX() -> Int? {
        let lines = runs(maxGap: 0) { x in
            let count = (0..<height).filter { pixel(x, $0).brightNeutral }.count
            return count * 5 >= height * 4
        }.filter { $0.count <= max(5, width / 350) }
        guard lines.count == 1, let line = lines.first else { return nil }
        return (line.lowerBound + line.upperBound - 1) / 2
    }

    func clips() -> [Range<Int>] {
        runs(maxGap: max(2, width / 500)) { x in
            (0..<height).filter { pixel(x, $0).colored }.count * 4 >= height
        }.filter { $0.count >= max(10, width / 150) }
    }

    /// Compare stationary midtone tick/label edges. Ignore the bright moving playhead.
    func sharesRulerMarks(with other: Strip) -> Bool {
        guard width == other.width, height == other.height else { return false }
        var features = 0, unchanged = 0
        for y in 0..<height {
            for x in 1..<width {
                let sample = pixel(x, y), neighbor = pixel(x - 1, y)
                if sample.brightNeutral || neighbor.brightNeutral { continue }
                if abs(sample.g - neighbor.g) < 14 { continue }
                features += 1
                if abs(other.pixel(x, y).g - sample.g) <= 10 &&
                    abs(other.pixel(x - 1, y).g - neighbor.g) <= 10 { unchanged += 1 }
            }
        }
        return features >= 15 && unchanged * 10 >= features * 9
    }

    /// A selection has a pair of bright horizontal edges; one hover highlight is insufficient.
    func outlined(_ span: Range<Int>) -> Bool {
        let margin = max(2, span.count / 10)
        let inside = (span.lowerBound - originX + margin)..<(span.upperBound - originX - margin)
        let rows = (0..<height).filter { y in
            inside.filter { pixel($0, y).brightNeutral }.count * 10 >= inside.count * 7
        }
        guard let top = rows.first, let bottom = rows.last else { return false }
        return bottom - top >= max(4, height / 4)
    }
}

enum EditInterpreter {
    static func sameRuler(_ a: CGImage, _ b: CGImage, zone: CGRect) -> Bool {
        guard a.width == b.width, a.height == b.height,
              let first = Strip(a, region: zone), let second = Strip(b, region: zone) else { return false }
        return first.sharesRulerMarks(with: second) && second.sharesRulerMarks(with: first)
    }

    /// Call only for an observed undo command, with the before-frame of the immediately preceding music move.
    static func explainUndo(before: CGImage?, after: CGImage?, restoring: CGImage?,
                            zones: TimelineZones) -> Interpretation {
        let unknown = Interpretation(text: "触发撤销，时间线结果待核。", confirmed: false)
        guard let before, let after, let restoring, let audio = zones.audio, let ruler = zones.ruler,
              before.width == after.width, before.height == after.height,
              before.width == restoring.width, before.height == restoring.height,
              let old = Strip(before, region: audio)?.clips(),
              let new = Strip(after, region: audio)?.clips(),
              let reference = Strip(restoring, region: audio)?.clips(),
              old.count == new.count, new.count == reference.count, !new.isEmpty,
              let oldRuler = Strip(before, region: ruler), let newRuler = Strip(after, region: ruler),
              let referenceRuler = Strip(restoring, region: ruler),
              oldRuler.sharesRulerMarks(with: newRuler), referenceRuler.sharesRulerMarks(with: newRuler)
        else { return unknown }
        let tolerance = max(3, before.width / 1000)
        var distances: [Double] = []
        for index in new.indices {
            let restored = new[index], baseline = reference[index], previous = old[index]
            guard abs(restored.lowerBound - baseline.lowerBound) <= tolerance,
                  abs(restored.upperBound - baseline.upperBound) <= tolerance else { return unknown }
            let left = restored.lowerBound - previous.lowerBound
            let right = restored.upperBound - previous.upperBound
            if abs(left) <= tolerance && abs(right) <= tolerance { continue }
            guard abs(left - right) <= tolerance else { return unknown }
            distances.append(Double(left + right) / (2 * Double(after.width)))
        }
        guard distances.count == 1 else { return unknown }
        return Interpretation(text: "触发撤销，音轨上移动的片段轮廓回到上次移动前的位置。", confirmed:true,
                              normalizedShift: distances.first)
    }

    static func explain(from: CGPoint, to: CGPoint, before: CGImage?, after: CGImage?,
                        zones: TimelineZones) -> Interpretation {
        let referenceWidth = CGFloat(before?.width ?? after?.width ?? 1200)
        let referenceHeight = CGFloat(before?.height ?? after?.height ?? 850)
        let drag = hypot((to.x - from.x) * referenceWidth, (to.y - from.y) * referenceHeight) > max(5, referenceWidth * 0.003)
        let ruler = zones.ruler?.contains(from) == true
        let audio = zones.audio?.contains(from) == true
        let area = ruler ? "标尺" : (audio ? "标注的音轨" : "剪映窗口")
        let fallback = Interpretation(text: "在" + area + (drag ? "内拖动。" : "内点击。") + "具体效果待核。", confirmed: false)
        guard let before, let after, before.width == after.width, before.height == after.height else { return fallback }
        if ruler, let zone = zones.ruler {
            // The handle on the ruler can be hollow. The solid line continues below it.
            let below = CGRect(x: zone.minX, y: zone.maxY, width: zone.width,
                               height: min(0.06, max(0.018, zone.height)))
            guard let old = Strip(before, region: below)?.playheadX(),
                  let new = Strip(after, region: below)?.playheadX(),
                  abs(new - old) >= 3, abs(CGFloat(new) - to.x * referenceWidth) <= max(10, referenceWidth * 0.012)
            else { return fallback }
            return Interpretation(text: "播放头在标尺上向" + (new > old ? "右" : "左") + "移动，前后画面的白色指针位置已改变。", confirmed: true, normalizedShift: Double(new - old) / Double(after.width))
        }
        guard audio, let zone = zones.audio, zone.contains(to),
              let a = Strip(before, region: zone), let b = Strip(after, region: zone) else { return fallback }
        let start = Int(from.x * referenceWidth)
        let end = Int(to.x * referenceWidth)
        let beforeClips = a.clips(), afterClips = b.clips()
        guard let fromClip = beforeClips.first(where: { $0.contains(start) }),
              let toClip = afterClips.first(where: { $0.contains(end) }) else { return fallback }
        let left = toClip.lowerBound - fromClip.lowerBound
        let right = toClip.upperBound - fromClip.upperBound
        if !drag, abs(left) <= 3, abs(right) <= 3, !a.outlined(fromClip), b.outlined(toClip) {
            return Interpretation(text: "点击音频片段后，片段出现选中边框。", confirmed: true)
        }
        let tolerance = max(4, Int(referenceWidth * 0.004))
        let clipped = fromClip.lowerBound <= a.originX + 1 || fromClip.upperBound >= a.originX + a.width - 1 ||
                      toClip.lowerBound <= b.originX + 1 || toClip.upperBound >= b.originX + b.width - 1
        func sameEdges(_ first: Range<Int>, _ second: Range<Int>) -> Bool {
            abs(first.lowerBound - second.lowerBound) <= tolerance && abs(first.upperBound - second.upperBound) <= tolerance
        }
        guard drag, !clipped, abs(left) > tolerance, abs(left - right) <= tolerance,
              abs(left - (end - start)) <= max(tolerance, abs(end - start) / 5),
              !beforeClips.contains(where: { sameEdges($0, toClip) }),
              !afterClips.contains(where: { sameEdges($0, fromClip) }),
              let rulerZone = zones.ruler, let oldMarks = Strip(before, region: rulerZone),
              let newMarks = Strip(after, region: rulerZone), oldMarks.sharesRulerMarks(with: newMarks)
        else { return fallback }
        // Compare the observed geometry, without inventing a timecode or a source-file identity.
        return Interpretation(text: "拖动后，标注音轨上的片段轮廓整体向" + (left > 0 ? "右" : "左") + "移动，两端移动量一致。", confirmed: true, normalizedShift: Double(left + right) / (2 * Double(after.width)))
    }
}
