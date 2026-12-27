import RawBoyEngine
import SwiftUI
import UIKit

/**
 * Lightweight post-capture look picker for 30 fps Metal video Long Exposures (Wave 6 / T5.3).
 *
 * Lets the user toggle between **Smooth** (mean), **Trails** (max), and **Hybrid** (motion-masked mean + max)
 * directly against the live GPU accumulator textures before saving a 16-bit Linear Rec.2020 DNG + JPEG and
 * immediately releasing GPU memory. When a tracked person was found, **Sharp subject** freezes them over the look.
 * Sideways the controls stand in a column beside the picture.
 */
struct LongExposureResultSheet: View {
    @ObservedObject var vm: CameraViewModel

    /** The column's width, sideways. */
    private static let sideWidth: CGFloat = 220
    @State private var confirmDiscard = false

    var body: some View {
        let state = vm.longExposureResult
        GeometryReader { geo in
            if geo.size.width > geo.size.height {
                HStack(spacing: 12) {
                    preview(state)
                    VStack(spacing: 12) {
                        HStack {
                            discardButton(state)
                            Spacer()
                            saveButton(state)
                        }
                        frameCount(state)
                        subject(state)
                        Spacer(minLength: 0)
                        VStack(spacing: 8) { looks(state) }
                    }
                    .frame(width: Self.sideWidth)
                }
                .padding(12)
            } else {
                VStack(spacing: 14) {
                    HStack {
                        discardButton(state)
                        Spacer()
                        frameCount(state)
                        Spacer()
                        saveButton(state)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)

                    preview(state)
                        .padding(.horizontal, 12)

                    subject(state)
                        .padding(.horizontal, 24)

                    HStack(spacing: 8) { looks(state) }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 18)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        // The camera's notices are behind the sheet: the same zone here, under Discard / Save.
        .notices($vm.notices, topInset: 60, dismissLabel: tr("Dismiss"))
        // A swipe down is easily made by accident, and the frames can't be taken again.
        .interactiveDismissDisabled()
        .background(DismissAttempt {
            if vm.longExposureResult?.isSaving == false { confirmDiscard = true }
        })
        .alert(tr("Discard this exposure?"), isPresented: $confirmDiscard) {
            Button(tr("Discard"), role: .destructive) { vm.discardLongExposureResult() }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(tr("It isn't saved yet and can't be brought back."))
        }
    }

    private func discardButton(_ state: CameraViewModel.LongExposureResultState?) -> some View {
        Button {
            // The same question as the swipe down: the frames can't be taken again.
            confirmDiscard = true
        } label: {
            Text(tr("Discard"))
                .foregroundStyle(.white.opacity(0.85))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(state?.isSaving == true)
        .accessibilityIdentifier("cam.longExposure.result.discard")
    }

    private func saveButton(_ state: CameraViewModel.LongExposureResultState?) -> some View {
        Button {
            vm.saveLongExposureResult()
        } label: {
            if state?.isSaving == true {
                ProgressView()
                    .tint(.black)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
            } else {
                Text(tr("Save"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
            }
        }
        .background(Capsule().fill(Color.cameraAccent))
        // The capsule is 32 pt; the touch target is 44.
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .disabled(state?.isSaving == true)
        .accessibilityIdentifier("cam.longExposure.result.save")
    }

    @ViewBuilder private func frameCount(_ state: CameraViewModel.LongExposureResultState?) -> some View {
        if let state {
            Text("\(trFrames(state.frameCount)) · \(tr("%ss", String(format: "%.1f", state.elapsedSeconds)))")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
        }
    }

    private func preview(_ state: CameraViewModel.LongExposureResultState?) -> some View {
        ZStack {
            Color.black
            if let img = state?.previewImage {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
            if state?.isRenderingPreview == true {
                ProgressView()
                    .tint(.white)
                    .padding(12)
                    .background(Circle().fill(Color.black.opacity(0.6)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /** The search for the tracked person, then the one switch that compares with and without them. */
    @ViewBuilder private func subject(_ state: CameraViewModel.LongExposureResultState?) -> some View {
        if state?.isFindingSubject == true {
            HStack(spacing: 8) {
                ProgressView()
                    .tint(.white)
                Text(tr("Finding the person…"))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cam.longExposure.result.findingSubject")
        } else if let state, state.hasSubject {
            Toggle(isOn: Binding(get: { state.sharpSubject }, set: { vm.setLongExposureSharpSubject($0) })) {
                Text(tr("Sharp subject")).font(.subheadline).foregroundStyle(.white)
            }
            .frame(minHeight: 44)
            .disabled(state.isSaving)
            .accessibilityIdentifier("cam.longExposure.result.sharpSubject")
        }
    }

    private func looks(_ state: CameraViewModel.LongExposureResultState?) -> some View {
        ForEach(LongExposureLook.allCases) { look in
            let active = state?.selectedLook == look
            Button {
                vm.selectLongExposureLook(look)
                UISelectionFeedbackGenerator().selectionChanged()
            } label: {
                Text(tr(look.titleKey))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(active ? Color.black : Color.white.opacity(0.85))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(
                        Capsule().fill(active ? Color.cameraAccent : Color.white.opacity(0.14))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(state?.isSaving == true)
            .accessibilityLabel(tr(look.titleKey))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("cam.longExposure.look.\(look.rawValue)")
        }
    }
}

/**
 * Tells when a sheet that can't be swiped away is swiped (or closed by VoiceOver's escape): SwiftUI has no word for it.
 * SwiftUI's own delegate still gets everything else.
 */
private struct DismissAttempt: UIViewControllerRepresentable {
    let onAttempt: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.proxy.onAttempt = onAttempt
        controller.attach()
    }

    final class Controller: UIViewController {
        let proxy = Proxy()

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            attach()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attach()
        }

        func attach() {
            var top: UIViewController = self
            while let parent = top.parent { top = parent }
            guard top !== self, let sheet = top.presentationController, sheet.delegate !== proxy else { return }
            proxy.original = sheet.delegate
            sheet.delegate = proxy
        }
    }

    final class Proxy: NSObject, UIAdaptivePresentationControllerDelegate {
        var onAttempt: () -> Void = {}
        weak var original: UIAdaptivePresentationControllerDelegate?

        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            original?.presentationControllerDidAttemptToDismiss?(presentationController)
            onAttempt()
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? { original }
    }
}
