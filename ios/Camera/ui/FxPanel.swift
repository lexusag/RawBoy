import RawBoyEngine
import SwiftUI

/** The smallest hit area of a control (Apple's HIG: 44 × 44 pt), as the camera screen's. */
private let fxHitSize: CGFloat = 44

/** What the FX button, its chip and VoiceOver say about the two effects. */
enum FxText {
    /** What is on, in words: "Light leak", "Pentax 645", "Double exposure"; empty with all off. */
    static func parts(leak: Bool, frame: PhotoFrame, double: Bool = false) -> [String] {
        (leak ? [tr("Light leak")] : []) + (frame == .none ? [] : [tr(frame.label)]) + (double ? [tr("Double exposure")] : [])
    }

    /** VoiceOver's value of the FX button. */
    static func value(leak: Bool, frame: PhotoFrame, double: Bool = false) -> String {
        let on = parts(leak: leak, frame: frame, double: double)
        return on.isEmpty ? tr("Off") : on.joined(separator: ", ")
    }

    /** The landscape chip: "FX" alone with all off, else "FX · Light leak · Pentax 645". */
    static func chip(leak: Bool, frame: PhotoFrame, double: Bool = false) -> String {
        ([tr("FX")] + parts(leak: leak, frame: frame, double: double)).joined(separator: " · ")
    }

    /** How often a leak lands, as the chips read it: "Every shot", "3 of 5". */
    static func rate(_ rate: Int) -> String {
        rate >= CameraSettings.lightLeakSequenceSize ? tr("Every shot") : tr("%s of %s", rate, CameraSettings.lightLeakSequenceSize)
    }

    /** The pill shown over the viewfinder when the leak setting changes. */
    static func leakHint(on: Bool, rate: Int) -> String {
        if !on { return tr("Light leak: off") }
        return rate >= CameraSettings.lightLeakSequenceSize ? tr("Light leak: every shot")
            : tr("Light leak: %s of %s shots", rate, CameraSettings.lightLeakSequenceSize)
    }
}

/** The portrait FX button, a grey square like the film and B&W buttons on the other side of the shutter: a menu, not a switch. */
struct FxButton: View {
    let leak: Bool
    let frame: PhotoFrame
    var double = false
    let open: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(tr("FX")).font(.caption.weight(.semibold))
                .foregroundStyle(Color.white)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.16)))
                .frame(width: fxHitSize, height: fxHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Under the square: the light leak, the frame, the double exposure; a dot shows only while its effect is on.
        .overlay(alignment: .bottom) {
            HStack(spacing: 4) {
                Circle().fill(leak ? Color.white : Color.clear).frame(width: 5, height: 5)
                Circle().fill(frame != .none ? Color.white : Color.clear).frame(width: 5, height: 5)
                Circle().fill(double ? Color.cameraAccent : Color.clear).frame(width: 5, height: 5)
            }
            .offset(y: 3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityLabel(tr("Film effects"))
        .accessibilityValue(FxText.value(leak: leak, frame: frame, double: double))
        .accessibilityAddTraits(open ? .isSelected : [])
    }
}

/** A capsule over the picture's foot in landscape: film, B&W and FX sit here instead of the side column. */
struct ScreenChip: View {
    let title: String
    var systemImage: String?
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 11, weight: .semibold)) }
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(selected ? Color.black : Color.white)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(selected ? Color.white : Color(white: 0.16).opacity(0.9)))
            // The row is 24 pt tall, so the hit area reaches past it.
            .padding(.vertical, 7)
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
            .padding(.vertical, -7)
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.5), radius: 2)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/** A choice in the FX panel: the stock tray's chip, white when it is the one in force. */
private struct FxChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.black : Color(white: 0.93))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.white : Color(white: 0.11)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.white : Color(white: 0.2), lineWidth: 1))
                .frame(minHeight: fxHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/**
 * The quick panel behind the FX button: the random light leak (on or off, how often, sprockets on the short sides) and
 * the frame. It takes the stock tray's place over the viewfinder's foot, in the tray's colours; the shutter keeps working.
 * Tapping the chosen frame again turns the frame off, so it has no switch of its own.
 */
struct EffectsPanel: View {
    let leak: Bool
    let rate: Int
    let shortSides: Bool
    let frame: PhotoFrame
    let onLeak: (Bool) -> Void
    let onRate: (Int) -> Void
    let onShortSides: (Bool) -> Void
    let onFrame: (PhotoFrame) -> Void
    /** The double exposure's blend, nil = off; PHOTO's next two presses make one picture while it is set. */
    let double: DoubleExposureBlend?
    let onDouble: (DoubleExposureBlend?) -> Void
    let onClose: () -> Void

    /** Every shot first, then fewer: 5, 4 … 1 of 5. */
    private var rateChips: some View {
        HStack(spacing: 8) {
            ForEach(CameraSettings.lightLeakRates.reversed(), id: \.self) { value in
                FxChip(title: FxText.rate(value), selected: value == rate) { onRate(value) }
                    .accessibilityIdentifier("fx.rate.\(value)")
            }
        }
        .fixedSize()
    }

    /** Everything under the header: the leak's options, the frame and the double exposure. */
    private var settings: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                // The label beside the chips where they fit (no scrolling: the last one was cut off), else above them.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Text(tr("How often")).font(.caption).foregroundStyle(Color.white.opacity(0.6)).fixedSize()
                        rateChips
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(tr("How often")).font(.caption).foregroundStyle(Color.white.opacity(0.6))
                        rateChips
                    }
                }
                Toggle(isOn: Binding(get: { shortSides }, set: onShortSides)) {
                    Text(tr("Sprockets on short sides too")).font(.caption).foregroundStyle(Color(white: 0.93))
                }
                .tint(Color.cameraAccent)
                .frame(minHeight: fxHitSize)
                .accessibilityIdentifier("fx.sprockets")
            }
            // Without a leak these have nothing to say: they stay, dimmed, so the panel keeps its height.
            .disabled(!leak)
            .opacity(leak ? 1 : 0.4)

            Rectangle().fill(Color(white: 0.2)).frame(height: 1).padding(.vertical, 2)

            HStack(spacing: 8) {
                Text(tr("Frame")).font(.subheadline.weight(.semibold))
                Text(tr("tap the selected frame to turn it off")).font(.caption2).foregroundStyle(Color.white.opacity(0.6))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(minHeight: 28)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PhotoFrame.allCases.filter { $0 != .none }, id: \.self) { f in
                        FxChip(title: tr(f.label), selected: f == frame) { onFrame(f) }
                            .accessibilityIdentifier("fx.frame.\(f.rawValue)")
                    }
                }
            }

            Rectangle().fill(Color(white: 0.2)).frame(height: 1).padding(.vertical, 2)

            // Double exposure: the first press holds a shot, faint over the picture; the second lays its own over it.
            HStack(spacing: 8) {
                Text(tr("Double exposure")).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                FxChip(title: tr("Off"), selected: double == nil) { onDouble(nil) }
                    .accessibilityIdentifier("fx.double.off")
                ForEach([DoubleExposureBlend.mix, .lighten], id: \.self) { b in
                    FxChip(title: tr(b.titleKey), selected: double == b) { onDouble(b) }
                        .accessibilityIdentifier("fx.double.\(b.rawValue)")
                }
            }
            .frame(minHeight: fxHitSize)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(tr("Double exposure"))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(tr("Light leak")).font(.subheadline.weight(.semibold))
                Toggle(tr("Light leak"), isOn: Binding(get: { leak }, set: onLeak))
                    .labelsHidden()
                    .tint(Color.cameraAccent)
                    .accessibilityIdentifier("fx.leak")
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Text(tr("Done"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .lineLimit(1)
                        .frame(minWidth: fxHitSize, minHeight: fxHitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("fx.done")
            }
            .frame(minHeight: fxHitSize)

            // Short screens (landscape, with notices above): the settings under the header scroll instead of
            // running off the bottom and pushing the film, B&W and FX chips out of view.
            ViewThatFits(in: .vertical) {
                settings
                ScrollView(.vertical, showsIndicators: false) { settings }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.92))
        .overlay(alignment: .top) { Rectangle().fill(Color(white: 0.2)).frame(height: 1) }
        // A tap between the controls must not reach the viewfinder and move the focus.
        .contentShape(Rectangle())
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Film effects"))
    }
}

/** A short note over the viewfinder's top that fades by itself: the light leak setting just changed. */
struct LeakHintPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.white)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(Capsule().fill(Color.black.opacity(0.65)))
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }
}
