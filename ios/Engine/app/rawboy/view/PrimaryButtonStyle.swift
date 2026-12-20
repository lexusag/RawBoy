import SwiftUI

/** The few colours the primary button and status marks need, from DESIGN.md (Amber Ink on safelight amber). */
public enum RawBoyColors {
    /** safelight-amber #e8a33d */
    public static let amber = Color(red: 0xE8 / 255, green: 0xA3 / 255, blue: 0x3D / 255)
    /** Amber Ink #1a1206: the text on amber */
    public static let amberInk = Color(red: 0x1A / 255, green: 0x12 / 255, blue: 0x06 / 255)
    /** Done / success #6fcf73 */
    public static let ok = Color(red: 0x6F / 255, green: 0xCF / 255, blue: 0x73 / 255)
    /** Failed / error #ff6b6b */
    public static let danger = Color(red: 0xFF / 255, green: 0x6B / 255, blue: 0x6B / 255)
}

/**
 * The one primary action of a screen: Amber Ink text on a safelight-amber button (the system's prominent button puts white
 * text on the tint, which is too faint on amber). Same on iOS and the Mac; dimmed when disabled, small with `.controlSize(.small)`.
 */
public struct PrimaryButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonBody(configuration: configuration)
    }

    private struct PrimaryButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var controlSize

        var body: some View {
            let small = controlSize == .small || controlSize == .mini
            configuration.label
                .font(small ? .caption.weight(.semibold) : .body.weight(.semibold))
                .foregroundStyle(RawBoyColors.amberInk)
                .padding(.horizontal, small ? 8 : 14)
                .padding(.vertical, small ? 3 : 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(RawBoyColors.amber.opacity(configuration.isPressed ? 0.8 : 1)))
                .opacity(enabled ? 1 : 0.4)
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

public extension ButtonStyle where Self == PrimaryButtonStyle {
    static var rawboyPrimary: PrimaryButtonStyle { PrimaryButtonStyle() }
}
