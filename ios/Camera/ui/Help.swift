import RawBoyEngine
import SwiftUI

/** One Help topic: a row of the list (title and one line under it) and the sentences on its own page. */
private struct HelpTopic: Identifiable {
    let title: String
    let summary: String
    let sentences: [String]
    var id: String { title }

    init(_ title: String, _ summary: String, _ sentences: [String]) {
        self.title = title
        self.summary = summary
        self.sentences = sentences
    }
}

/**
 * The six topics, in the language in force (built on each use, so a language change shows at once). Three or four short
 * sentences each, true in portrait and landscape.
 */
private var helpTopics: [HelpTopic] {
    [
        HelpTopic(tr("Photos"), tr("Shooting, zoom, your pictures"), [
            tr("Press the shutter or a volume button to take a photo."),
            tr("Pinch, or tap a number such as 1 or 2, to zoom."),
            tr("The camera button by the shutter switches to selfie."),
            tr("The small picture at the bottom opens your photos and videos."),
            tr("Left alone, the camera dims, then sleeps to save power. Touch to go on, or turn on Tripod in Settings."),
        ]),
        HelpTopic(tr("Focus and brightness"), tr("Tap and hold the picture"), [
            tr("Tap the picture to lock focus there; brightness follows that spot."),
            tr("Double-tap a subject to track it. Tap TRACKING ✕ at the top to stop."),
            tr("Press and hold the picture to lock focus and brightness there."),
            tr("Swipe the picture up to make it brighter, down to make it darker."),
            tr("With ISO and shutter set by hand, that swipe changes the shutter speed."),
            tr("Tap AF LOCK ✕ or AE/AF LOCK ✕ at the top to unlock. Tap ✕ by the yellow values to go back to auto."),
        ]),
        HelpTopic(tr("Manual controls"), tr("EV, ISO, shutter, white balance"), [
            tr("Tap the values at the top, or the sliders button by the shutter, to set them yourself."),
            tr("Drag the dial, or tap one of the values below it."),
            tr("EV makes the photo brighter (+) or darker (−)."),
            tr("DR (+1 or +2) underexposes the raw to protect bright highlights, then lifts the picture back to normal brightness."),
            tr("DR Auto picks Off, +1 or +2 for you, only when bright areas are about to clip."),
            tr("You set the white values, the camera picks the gray ones marked A. The yellow one is on the dial."),
            tr("AUTO, or a second tap on the chosen name, gives a value back to the camera."),
            tr("Your values stay when you change the lens, camera or photo and video."),
        ]),
        HelpTopic(tr("Film looks"), tr("Pick a film, warmth, black and white"), [
            tr("Tap the film name, or swipe the picture sideways, to change it."),
            tr("Warmth, in the film list, makes colours warmer or cooler."),
            tr("The B&W button beside the shutter switches black and white on and off; the film list has it too."),
            tr("The FX button on the other side of the shutter sets the light leak and the film frame; tap the chosen frame again to turn it off."),
            tr("Hold the eye button to see the picture without the film."),
        ]),
        HelpTopic(tr("Video"), tr("Record with a film look"), [
            tr("Tap VIDEO by the shutter."),
            tr("The red button starts and stops recording."),
            tr("The video is recorded with the film you picked."),
            tr("The round button at the viewfinder's edge turns stabilization on or off, not while recording."),
            tr("Choose quality and frame rate in Settings."),
        ]),
        HelpTopic(tr("RAW and flash"), tr("Photo format and light"), [
            tr("The flash button at the top left turns the flash on and off."),
            tr("With RAW crossed out, the camera saves a finished photo."),
            tr("With RAW on, it saves a DNG file for your own editing."),
            tr("To get a finished photo too, turn on Also save JPEG in Settings."),
            tr("Burst merge in Settings (Off, Auto, or On) combines 4 or 8 12 MP Bayer RAW frames for cleaner shadows; Auto turns it on in low light and uses your base RAW format (ProRAW or Bayer RAW) in good light. Tap the shutter again mid-burst to stop after the current bracket chunk and keep the frames captured so far."),
            tr("RAW ×N at the top means the next photo merges N frames; if the phone shakes then, a Hold still note shows now and then, and a tap puts it away until the app is started again."),
            tr("Highlight bracket (Experimental) adds two −2 EV frames to recover bright highlights."),
        ]),
        HelpTopic(tr("Long exposure"), tr("Smooth water, clouds, crowds, night"), [
            tr("Tap LONG by the shutter for long exposures: Water and Night trails run live at 30 fps and save a 16-bit Linear DNG; Sky, Remove people, and Night steady stack 12 MP Bayer RAW frames."),
            tr("For Water and Night trails, pick Smooth, Trails, or Hybrid right after capture before saving."),
            tr("In Water and Night trails, track a person before you press the shutter: Sharp subject keeps their face and still parts crisp, with their motion trail around them."),
            tr("Choose a duration from 3 s to 30 s, turn on −2 EV on RAW presets for bright lamps or sky highlights, and brace the phone or use a tripod."),
            tr("Tap the shutter again at any time to stop early and save all frames captured so far."),
        ]),
    ]
}

/** The "Help" row of Settings; opens the Help sheet. */
struct CameraHelpRow: View {
    @State private var shown = false

    var body: some View {
        Button { shown = true } label: { Label(tr("Help"), systemImage: "questionmark.circle") }
            .sheet(isPresented: $shown) { CameraHelpView() }
    }
}

/** Help as in iOS Settings: a list of topics, each opening its own page; the version above the list, Ko-fi under it. */
private struct CameraHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                // The version first, where it is seen as soon as Help opens.
                Section {
                    Text(AppVersion.line).font(.headline)
                        .textSelection(.enabled)
                        .accessibilityLabel(tr("Version: %s", AppVersion.line))
                }
                Section {
                    ForEach(helpTopics) { topic in
                        NavigationLink {
                            HelpTopicPage(topic: topic)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(topic.title).font(.body.weight(.semibold))
                                Text(topic.summary).font(.footnote).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                Section {
                    Link(destination: URL(string: "https://ko-fi.com/U7U011XOE")!) {
                        Text(tr("Support me on Ko-fi"))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    // A plain list makes the whole row the link's touch target.
                    .buttonStyle(.borderless)
                    .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)
            }
            .navigationTitle(tr("Help"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } }
            }
        }
    }
}

private struct HelpTopicPage: View {
    let topic: HelpTopic

    var body: some View {
        List {
            ForEach(topic.sentences, id: \.self) { Text($0) }
        }
        .navigationTitle(topic.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
