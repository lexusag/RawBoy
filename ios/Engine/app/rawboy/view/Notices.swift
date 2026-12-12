import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/**
 How much a message matters, which sets how it looks and how long it stays (the apps' one rule for messages):
 - `info`: neutral, goes by itself after [Notice.infoSeconds] ("Saved", "Copied", "Recovered a video").
 - `warning`: yellow, stays while the state it is about lasts (its owner clears it by `key`) or until tapped away;
   carries the icon of that state's indicator when the screen has one (the thermometer by the shutter).
 - `critical`: red, with a haptic, stays until dismissed (✕) and has a button when there is something to do (Retry):
   the camera stopping from heat, a recording stopped, a photo not saved, an export failed.
 */
public enum NoticeLevel: Equatable {
    case info, warning, critical
}

/** A button on a notice: what to do about it (Retry). */
public struct NoticeAction {
    public let title: String
    public let run: () -> Void

    public init(_ title: String, run: @escaping () -> Void) {
        self.title = title
        self.run = run
    }
}

/**
 One message in a screen's notice stack (`NoticeStack`). Shown at the top, under the top bar (in RawBoy Camera at the
 top of the viewfinder), never over the controls. `key` names the state a warning is about, so a newer notice about it
 replaces the older one and the owner can clear it when the state ends.
 */
public struct Notice: Identifiable, Equatable {
    public let id = UUID()
    public let text: String
    public let level: NoticeLevel
    public let icon: ToastIcon?
    public let key: String?
    public let action: NoticeAction?

    /** Seconds an info notice stays. */
    public static let infoSeconds: Double = 2.5
    /** Notices shown at once; the oldest info goes first, then the oldest of the rest. */
    public static let maxShown = 3

    public init(_ text: String, level: NoticeLevel = .info, icon: ToastIcon? = nil, key: String? = nil,
                action: NoticeAction? = nil) {
        self.text = text
        self.level = level
        self.icon = icon
        self.key = key
        self.action = action
    }

    public static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
}

public extension Array where Element == Notice {
    /** Adds `notice` (newest last), replacing one with the same key, and keeps at most `Notice.maxShown`. */
    mutating func post(_ notice: Notice) {
        if let key = notice.key { removeAll { $0.key == key } }
        append(notice)
        while count > Notice.maxShown {
            if let i = firstIndex(where: { $0.level == .info }) { remove(at: i) } else { removeFirst() }
        }
    }

    /** Takes away the notice about `key` (its state ended). */
    mutating func clear(key: String) { removeAll { $0.key == key } }

    /** The newest notice's text; setting a text posts it as info, setting nil takes away the info notices. */
    var message: String? {
        get { last?.text }
        set {
            if let newValue { post(Notice(newValue)) } else { removeAll { $0.level == .info } }
        }
    }
}

/**
 The icon of a state the screen shows elsewhere (the thermometer by the shutter, Retry's arrow), repeated in the
 notice about that state so the two read as one: an SF Symbol on a filled circle of `color`.
 */
public struct ToastIcon: Equatable {
    public let symbol: String
    public let color: Color

    public init(symbol: String, color: Color) {
        self.symbol = symbol
        self.color = color
    }
}

/** A screen's notices, newest at the bottom; empty while there are none. */
public struct NoticeStack: View {
    @Binding var notices: [Notice]

    public init(notices: Binding<[Notice]>) { _notices = notices }

    public var body: some View {
        VStack(spacing: 6) {
            ForEach(notices) { notice in
                NoticeBubble(notice: notice, dismiss: { dismiss(notice) })
                    .transition(.opacity)
            }
        }
    }

    private func dismiss(_ notice: Notice) {
        Motion.animate { notices.removeAll { $0.id == notice.id } }
    }
}

/** One notice: text, the indicator's icon if any, its button if any, and ✕ unless it goes by itself. */
struct NoticeBubble: View {
    let notice: Notice
    let dismiss: () -> Void

    static let warningColor = Color(red: 1, green: 0.84, blue: 0.31)
    static let criticalColor = Color(red: 0.85, green: 0.2, blue: 0.18)

    private var background: Color {
        switch notice.level {
        case .info: return Color(white: 0.2)
        case .warning: return Self.warningColor
        case .critical: return Self.criticalColor
        }
    }

    private var foreground: Color { notice.level == .warning ? .black : .white }

    var body: some View {
        HStack(spacing: 10) {
            if let icon = notice.icon {
                Image(systemName: icon.symbol)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(icon.color))
                    .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1))
                    .accessibilityHidden(true)
            }
            Text(notice.text)
                .font(.footnote.weight(notice.level == .info ? .regular : .semibold))
                .multilineTextAlignment(notice.icon == nil && notice.level == .info ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let action = notice.action {
                Button {
                    dismiss()
                    action.run()
                } label: {
                    Text(action.title)
                        .font(.footnote.weight(.bold))
                        .underline()
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if notice.level == .critical {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 14)
        .padding(.vertical, notice.level == .critical || notice.action != nil ? 4 : 10)
        .background(background, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        // A tap takes away an info or a warning; a critical one needs its ✕ (a stray tap mustn't hide it).
        .onTapGesture { if notice.level != .critical { dismiss() } }
        .task(id: notice.id) {
            AccessibilityNotification.Announcement(notice.text).post()  // VoiceOver reads it as it appears
            #if canImport(UIKit)
            if notice.level == .critical { UINotificationFeedbackGenerator().notificationOccurred(.error) }
            #endif
            guard notice.level == .info else { return }
            try? await Task.sleep(nanoseconds: UInt64(Notice.infoSeconds * 1_000_000_000))
            if !Task.isCancelled { dismiss() }
        }
    }
}

/**
 The notice stack at the top, under the screen's top bar, so it never covers the controls the user is working with
 (shutter, sliders, panels: messages used to sit at the bottom, over them). RawBoy Camera places a `NoticeStack` in its
 viewfinder's own top stack instead, under the lock pills.
 */
public struct Notices: ViewModifier {
    @Binding var notices: [Notice]
    /** Points from the top of the safe area: room for the screen's top bar. */
    var topInset: CGFloat

    public func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            NoticeStack(notices: $notices)
                .padding(.top, topInset)
                .padding(.horizontal, 16)
        }
    }
}

public extension View {
    /** `topInset`: room for the screen's top bar, from the top of the safe area. */
    func notices(_ notices: Binding<[Notice]>, topInset: CGFloat = 52) -> some View {
        modifier(Notices(notices: notices, topInset: topInset))
    }
}
