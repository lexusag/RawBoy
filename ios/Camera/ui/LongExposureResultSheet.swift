import RawBoyEngine
import SwiftUI
import UIKit

/**
 * Lightweight post-capture look picker for 30 fps Metal video Long Exposures (Wave 6 / T5.3).
 *
 * Lets the user toggle between **Smooth** (mean), **Trails** (max), and **Hybrid** (motion-masked mean + max)
 * directly against the live GPU accumulator textures before saving a 16-bit Linear Rec.2020 DNG + JPEG and
 * immediately releasing GPU memory. When a person was tracked, **Sharp subject** freezes them over the look at a
 * chosen moment.
 */
struct LongExposureResultSheet: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        let state = vm.longExposureResult
        VStack(spacing: 14) {
            HStack {
                Button(tr("Discard")) {
                    vm.discardLongExposureResult()
                }
                .foregroundStyle(.white.opacity(0.85))
                .disabled(state?.isSaving == true)
                .accessibilityIdentifier("cam.longExposure.result.discard")

                Spacer()

                if let state {
                    Text("\(trFrames(state.frameCount)) · \(String(format: "%.1fs", state.elapsedSeconds))")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                }

                Spacer()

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
                .disabled(state?.isSaving == true)
                .accessibilityIdentifier("cam.longExposure.result.save")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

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
            .padding(.horizontal, 12)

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
            } else if let state, !state.subjectMoments.isEmpty {
                subjectRow(state)
                if state.sharpSubject, state.subjectStillAvailable.indices.contains(state.subjectMoment),
                   state.subjectStillAvailable[state.subjectMoment] {
                    stillPartsRow(state)
                }
            }

            HStack(spacing: 8) {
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
            .padding(.horizontal, 16)
            .padding(.bottom, 18)
        }
        .background(Color.black.ignoresSafeArea())
        // The camera's notices are behind the sheet: the same zone here, under Discard / Save.
        .notices($vm.notices, topInset: 60, dismissLabel: tr("Dismiss"))
        .interactiveDismissDisabled(state?.isSaving == true)
    }

    /** The Sharp subject switch and, with more than one, the moments to freeze. */
    private func subjectRow(_ state: CameraViewModel.LongExposureResultState) -> some View {
        HStack(spacing: 8) {
            capsule(tr("Sharp subject"), active: state.sharpSubject) {
                vm.setLongExposureSharpSubject(!state.sharpSubject)
            }
            .accessibilityIdentifier("cam.longExposure.result.sharpSubject")

            if state.subjectMoments.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(state.subjectMoments.enumerated()), id: \.offset) { index, seconds in
                            let time = String(format: "%.1fs", seconds)
                            capsule(time, active: state.sharpSubject && state.subjectMoment == index) {
                                vm.selectLongExposureMoment(index)
                            }
                            .accessibilityLabel(tr("Moment at %s", time))
                            .accessibilityIdentifier("cam.longExposure.result.moment.\(index)")
                        }
                    }
                }
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .disabled(state.isSaving)
    }

    /** How much of the person stays sharp: all, or the face and what held still. */
    private func stillPartsRow(_ state: CameraViewModel.LongExposureResultState) -> some View {
        HStack(spacing: 8) {
            capsule(tr("Whole person"), active: !state.subjectStillParts) {
                vm.setLongExposureStillParts(false)
            }
            .accessibilityIdentifier("cam.longExposure.result.subject.whole")
            capsule(tr("Face + still parts"), active: state.subjectStillParts) {
                vm.setLongExposureStillParts(true)
            }
            .accessibilityIdentifier("cam.longExposure.result.subject.stillParts")
            Spacer()
        }
        .padding(.horizontal, 16)
        .disabled(state.isSaving)
    }

    private func capsule(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(active ? Color.black : Color.white.opacity(0.85))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Capsule().fill(active ? Color.cameraAccent : Color.white.opacity(0.14)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
