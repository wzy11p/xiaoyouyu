import CoreGraphics
import Foundation
import Vision

/// A measured scale belongs to this frame's ruler and the visible scroll/zoom position.
struct RulerScale {
    struct Tick {
        let label: String
        let seconds: Int
        let x: CGFloat
    }
    let ticks: [Tick]
    let secondsPerNormalizedX: Double
    var labels: [String] { ticks.map(\.label) }

    func agrees(with other: Self) -> Bool {
        guard abs(secondsPerNormalizedX / other.secondsPerNormalizedX - 1) < 0.015 else { return false }
        return ticks.filter { a in other.ticks.contains { b in
            a.seconds == b.seconds && abs(a.x - b.x) < 0.002
        } }.count >= 3
    }

    /// Returns nil for frame-based, mixed, incomplete or irregular tick labels.
    static func read(_ image: CGImage, in ruler: CGRect) -> Self? {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let rect = CGRect(x: ruler.minX * width, y: ruler.minY * height,
                          width: ruler.width * width, height: ruler.height * height).integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard rect.width >= 150, rect.height >= 8, let cropped = image.cropping(to: rect) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.minimumTextHeight = 0.05
        do {
            try VNImageRequestHandler(cgImage: cropped).perform([request])
        } catch { return nil }
        let tokens = try! NSRegularExpression(pattern: #"(?<![\w:])[0-9]{2}:[0-5][0-9](?![\w:])"#)
        var ticks: [Tick] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.65 else { continue }
            let text = candidate.string
            for match in tokens.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text),
                      let box = try? candidate.boundingBox(for: range)?.boundingBox else { continue }
                let label = String(text[range]), fields = label.split(separator: ":").compactMap { Int($0) }
                guard fields.count == 2 else { continue }
                // The left edge tracks the printed, left-aligned tick text. Only differences matter.
                let x = (rect.minX + box.minX * rect.width) / width
                ticks.append(Tick(label: label, seconds: 60 * fields[0] + fields[1], x: x))
            }
        }
        return fitted(ticks)
    }

    private static func fitted(_ samples: [Tick]) -> Self? {
        let ticks = samples.sorted { $0.x < $1.x }
        guard ticks.count >= 3, let first = ticks.first, let last = ticks.last,
              last.x - first.x >= 0.12 else { return nil }
        let step = ticks[1].seconds - first.seconds
        guard step > 0 else { return nil }
        let scale = Double(last.seconds - first.seconds) / (last.x - first.x)
        for (a,b) in zip(ticks,ticks.dropFirst()) {
            let distance = b.x - a.x
            guard b.seconds - a.seconds == step, distance > 0.015,
                  abs(Double(step) / distance / scale - 1) < 0.045 else { return nil }
        }
        return Self(ticks:ticks,secondsPerNormalizedX:scale)
    }

}
