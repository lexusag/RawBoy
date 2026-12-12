import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/**
 How much a message matters, which sets how it looks and how long it stays (the apps' one rule for messages):
 - `info`: no bar, no icon; goes by itself after [Notice.infoSeconds] or a tap ("Saved", "Copied").
 - `warning`: an orange bar; stays while the state it is about lasts (its owner clears it by `key`) or until tapped
   away; carries the icon of that state (the thermometer, as on the shutter's badge).
 - `critical`: a red bar and a haptic; stays until ✕, or its button when there is something to do (Retry): the
   camera stopping from heat, a recording stopped, a photo not saved, an export failed.
 Higher levels show first: critical, then warning, then info.
 */
public enum NoticeLevel: Int, Comparable {
    case info, warning, critical

    public static func < (a: NoticeLevel, b: NoticeLevel) -> Bool { a.rawValue < b.rawValue }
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
 One message in a screen's notices (`NoticeStack`). Shown at the top, under the top bar (in RawBoy Camera at the top of
 the viewfinder, under the lock pills), never over the controls. `key` names the state a warning is about, so a newer
 notice about it replaces the older one and the owner can clear it when the state ends. `icon`: an SF Symbol.
 */
public struct Notice: Identifiable, Equatable {
    public let id = UUID()
    public let text: String
    public let level: NoticeLevel
    public let icon: String?
    public let key: String?
    public let action: NoticeAction?

    /** Seconds an info notice stays once shown. */
    public static let infoSeconds: Double = 2.5
    /** Cards shown at once; the rest wait their turn. */
    public static let maxShown = 2
    /** Notices kept, shown or waiting; past it the oldest of the lowest level goes. */
    public static let maxKept = 6

    public init(_ text: String, level: NoticeLevel = .info, icon: String? = nil, key: String? = nil,
                action: NoticeAction? = nil) {
        self.text = text
        self.level = level
        // A critical notice always has a symbol: its own state's, else a warning triangle.
        self.icon = level == .info ? nil : icon ?? (level == .critical ? "exclamationmark.triangle.fill" : nil)
        self.key = key
        self.action = action
    }

    public static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
}

public extension Array where Element == Notice {
    /**
     Adds `notice` (newest last). A new info replaces the info before it; one with a key replaces the notice with that
     key. At most `Notice.maxKept` stay: the oldest of the lowest level goes first.
     */
    mutating func post(_ notice: Notice) {
        if notice.level == .info { removeAll { $0.level == .info } }
        if let key = notice.key { removeAll { $0.key == key } }
        append(notice)
        while count > Notice.maxKept {
            let lowest = map(\.level).min()!
            remove(at: firstIndex { $0.level == lowest }!)
        }
    }

    /** Takes away the notice about `key` (its state ended). */
    mutating func clear(key: String) { removeAll { $0.key == key } }

    /**
     The cards on screen: critical first, then warning, then info, the older first within a level; at most
     `Notice.maxShown`. A higher level pushes a lower one out of view (it waits, and shows when room comes back).
     */
    var shown: [Notice] {
        Array(enumerated().sorted { a, b in
            a.element.level != b.element.level ? a.element.level > b.element.level : a.offset < b.offset
        }.map(\.element).prefix(Notice.maxShown))
    }

    /** The newest notice's text; setting a text posts it as info, setting nil takes away the info notice. */
    var message: String? {
        get { last?.text }
        set {
            if let newValue { post(Notice(newValue)) } else { removeAll { $0.level == .info } }
        }
    }
}

/** A screen's notices as cards, at most `Notice.maxShown`, `maxWidth` wide at most and centred. */
public struct NoticeStack: View {
    @Binding var notices: [Notice]
    let maxWidth: CGFloat

    public init(notices: Binding<[Notice]>, maxWidth: CGFloat) {
        _notices = notices
        self.maxWidth = maxWidth
    }

    public var body: some View {
        VStack(spacing: 6) {
            ForEach(notices.shown) { notice in
                NoticeCard(notice: notice, dismiss: { dismiss(notice) })
                    .frame(maxWidth: maxWidth)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func dismiss(_ notice: Notice) {
        Motion.animate { notices.removeAll { $0.id == notice.id } }
    }
}

/**
 One notice as a card: an opaque dark card hugging its content, a bar in the level's colour (none for info), the state's
 icon, up to two lines of text, and for a critical notice its button (Retry) or ✕.
 */
struct NoticeCard: View {
    let notice: Notice
    let dismiss: () -> Void

    static let cardColor = Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1C / 255)
    static let warningColor = Color(red: 1, green: 0x95 / 255, blue: 0)
    static let criticalColor = Color(red: 0xE5 / 255, green: 0x39 / 255, blue: 0x35 / 255)

    var body: some View {
        HStack(spacing: 10) {
            if notice.level != .info {
                RoundedRectangle(cornerRadius: 2)
                    .fill(notice.level == .critical ? Self.criticalColor : Self.warningColor)
                    .frame(width: 3, height: 22)
                    .accessibilityHidden(true)
            }
            if let icon = notice.icon {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }
            Text(notice.text)
                .font(.footnote)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
            if notice.level == .critical {
                if let action = notice.action {
                    Button {
                        dismiss()
                        action.run()
                    } label: {
                        Text(action.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.black)
                            .frame(width: 64, height: 28)
                            .background(Capsule().fill(Color.white))
                            .frame(height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -8)
                } else {
                    Button(action: dismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -11)
                    .padding(.trailing, -12)
                    .accessibilityLabel("Dismiss")
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.vertical, 9)
        .padding(.horizontal, 16)
        .background(Self.cardColor, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        // A tap takes away an info or a warning; a critical one needs its ✕ or button (a stray tap mustn't hide it).
        .onTapGesture { if notice.level != .critical { dismiss() } }
        .accessibilityElement(children: .combine)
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
 The notices at the top, under the screen's top bar, so they never cover the controls the user is working with
 (shutter, sliders, panels: messages used to sit at the bottom, over them). RawBoy Camera places a `NoticeStack` in its
 viewfinder's own top area instead, under the lock pills.
 */
public struct Notices: ViewModifier {
    @Binding var notices: [Notice]
    /** Points from the top of the safe area: room for the screen's top bar. */
    var topInset: CGFloat

    public func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            NoticeStack(notices: $notices, maxWidth: 360)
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
