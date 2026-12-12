import Foundation

/**
 * The geometry of the manual dial and the swipe ruler: a pointer that stays put and a row of ticks, one per step, that
 * moves under it with the finger. A position is in steps (EV thirds, a stop's index, hundreds of kelvin) and may lie
 * between two while a finger holds the scale. Pure, so the rules are tested without a screen.
 */
enum DialMath {
    static func clamp(_ position: Double, to range: ClosedRange<Int>) -> Double {
        min(max(position, Double(range.lowerBound)), Double(range.upperBound))
    }

    /**
     * Points from the pointer to step `index`'s tick with the pointer at `position`, towards higher values: to the right
     * on the dial, downwards on the upright ruler (whose ticks go up as the finger does, bringing higher values to the
     * pointer from below).
     */
    static func offset(of index: Int, position: Double, spacing: Double) -> Double {
        (Double(index) - position) * spacing
    }

    /**
     * The position after the finger moved the ticks by `travel` points towards lower values (left on the dial, up on the
     * upright ruler): the ticks follow the finger, so the value under the pointer goes the other way.
     */
    static func position(from start: Double, travel: Double, spacing: Double, range: ClosedRange<Int>) -> Double {
        clamp(start + travel / max(spacing, 1), to: range)
    }

    /** The step a position stands for: the nearest one. */
    static func snap(_ position: Double, range: ClosedRange<Int>) -> Int {
        Int(clamp(position, to: range).rounded())
    }

    /** The steps whose ticks lie within `reach` points of the pointer; nil when none does. */
    static func visible(position: Double, spacing: Double, reach: Double, range: ClosedRange<Int>) -> ClosedRange<Int>? {
        let span = reach / max(spacing, 1)
        let low = max(range.lowerBound, Int((position - span).rounded(.up)))
        let high = min(range.upperBound, Int((position + span).rounded(.down)))
        return low <= high ? low...high : nil
    }

    // The quick values under the dial (a tap jumps to one).
    static let isoPresets = [100, 200, 400, 800, 1600, 3200]
    /** The shutter's as divisors of a second. */
    static let shutterPresets = [1000, 500, 250, 125, 60, 30]
    static let kelvinPresets = [3200, 4000, 5000, 5600, 6500]
    static let evPresets = [-2, -1, 0, 1, 2]

    /**
     * The presets as steps of a scale, without those `range` doesn't reach: `step` gives a preset's step, nil where the
     * scale has no such value.
     */
    static func presets(_ values: [Int], range: ClosedRange<Int>, step: (Int) -> Int?) -> [Int] {
        values.compactMap(step).filter { range.contains($0) }
    }
}

/** The values of the manual panel, in the order they stand in it. */
enum ManualControl: CaseIterable {
    case iso, shutter, wb, ev

    /** Video has no ISO and shutter. */
    static func offered(video: Bool) -> [ManualControl] { video ? [.wb, .ev] : allCases }

    /** The highlighted one: the selected value, or EV where it isn't offered. */
    static func current(_ selected: ManualControl, video: Bool) -> ManualControl {
        offered(video: video).contains(selected) ? selected : .ev
    }

    /** A tap on a name: on the highlighted one it goes back to auto (EV to 0); on another it only selects. */
    static func tapReturnsToAuto(_ tapped: ManualControl, selected: ManualControl, video: Bool) -> Bool {
        tapped == current(selected, video: video)
    }
}
