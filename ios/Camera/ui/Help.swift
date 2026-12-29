import RawBoyEngine
import SwiftUI

/**
 * "How to use": the only Help left. Every setting explains itself under its own row in Settings (design page 16,
 * variant A), so this page keeps just the gestures that have no Settings row. A page of Settings' own navigation, not a
 * sheet over the sheet; version and support are in About.
 */
struct HowToUsePage: View {
    private var sentences: [String] {
        [
            tr("Take photos with the shutter or a volume button. Pinch, or tap 1 or 2, to zoom."),
            tr("Tap the picture to focus; press and hold to lock focus and brightness. Double-tap a subject to follow it, again to let it go. Swipe up or down for brighter or darker."),
            tr("Tap the film name, or swipe the picture sideways, to change the film. B&W and FX are beside the shutter."),
            tr("VIDEO and LONG are beside the shutter too. Tap the values at the top to set EV, ISO, shutter and white balance by hand."),
            tr("TIMELAPSE has two ways: Quick takes a short video, Interval takes a frame every few seconds for hours. For Interval put the phone on a tripod and plug it in. Locking the iPhone or leaving RawBoy ends the series."),
            tr("The layers beside the flash are Burst merge: tap for On, Auto (by the light) or Off. When the next photo merges frames, the shutter is amber; hold still until its countdown ends. A red number counts photos not saved yet: press and hold to try again."),
            tr("Touch and hold RAW at the top to save RAW compressed (JPEG XL) or not."),
            tr("Double exposure (Mix, Lighten, Screen or Darken) lays PHOTO's next two shots in one photo: the first is blended into the picture as the photo will be while you frame the second, with any lens. Hold the chip to pick a blend; ✕ starts over."),
        ]
    }

    var body: some View {
        Form {
            Section {
                ForEach(sentences, id: \.self) { Text($0) }
            } footer: {
                Text(tr("Everything else is explained under its own row in Settings."))
            }
        }
        .navigationTitle(tr("How to use"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
