import CoreGraphics
import Foundation

/// Called on the serial analysis queue. Time estimates require the same visible scale in both frames.
final class EventDescription {
    private var lastMusicOrigin: CGImage?
    private var rulerReading: (image: CGImage, scale: RulerScale?)?

    private func stableScale(before: CGImage, after: CGImage, ruler: CGRect) -> RulerScale? {
        guard EditInterpreter.sameRuler(before,after,zone:ruler) else { return nil }
        if let saved=rulerReading, EditInterpreter.sameRuler(saved.image,before,zone:ruler) {
            return saved.scale
        }
        // Measure once per stable set of visible tick marks; scrubbing often obscures one label.
        let scale=RulerScale.read(before,in:ruler) ?? RulerScale.read(after,in:ruler)
        rulerReading=(before,scale)
        return scale
    }
    func text(_ event: ObservedGesture, areas: TimelineAreas?) -> String {
        let prior = lastMusicOrigin
        lastMusicOrigin = nil
        let zones = TimelineZones(ruler:areas?.ruler, audio:areas?.music)
        switch event.kind {
        case .undo:
            return EditInterpreter.explainUndo(before:event.before, after:event.after, restoring:prior, zones:zones).text
        case .redo: return "触发剪映重做快捷键。具体恢复的改动待核。"
        case .click, .drag:
            let result = EditInterpreter.explain(from:event.start, to:event.end, before:event.before,
                                                 after:event.after, zones:zones)
            if result.confirmed, result.normalizedShift != nil, areas?.music.contains(event.start) == true {
                lastMusicOrigin = event.before
            }
            guard let distance = result.normalizedShift, let ruler = areas?.ruler,
                  let before = event.before, let after = event.after,
                  let a = stableScale(before:before,after:after,ruler:ruler) else { return result.text }
            let seconds = abs(distance) * a.secondsPerNormalizedX
            return result.text + String(format:" 按可见刻度估算约 %.1f 秒。",seconds)
        }
    }
}
