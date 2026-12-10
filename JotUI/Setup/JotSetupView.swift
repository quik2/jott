import AppKit
import Observation
import SwiftUI

/// First-run setup: a fixed-size window, one idea per screen.
@MainActor @Observable
final class JotSetupState {
    enum Step: Int, CaseIterable, Comparable {
        case welcome, microphone, accessibility, tryIt, makeItYours, done
        static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
    }

    var step: Step = .welcome
    /// +1 moving forward, -1 moving back. Drives the slide direction.
    private(set) var direction: CGFloat = 1
    var openAtLogin = true
    /// Called by Done, with the open-at-login choice.
    var onFinish: ((Bool) -> Void)?
    /// Brings the setup window back in front of System Settings once a
    /// permission it sent the user there for arrives.
    var bringToFront: (() -> Void)?

    func go(to next: Step) {
        guard next != step else { return }
        direction = next > step ? 1 : -1
        withJotAnimation(JotMotion.gentle) { step = next }
    }

    func forward() {
        if let next = Step(rawValue: step.rawValue + 1) { go(to: next) }
    }

    func back() {
        if let prev = Step(rawValue: step.rawValue - 1) { go(to: prev) }
    }
}

struct JotSetupView: View {
    @Environment(JotServices.self) private var services
    @Bindable var state: JotSetupState
    @Environment(\.jotReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                stepView(state.step)
                    .id(state.step)
                    .transition(stepTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            footer
        }
        .frame(width: JotMetric.setupSize.width, height: JotMetric.setupSize.height)
        .background(JotBackdrop(solid: true))
        .modifier(JotPointerTracking())
        .modifier(JotReduceMotionRoot())
        .onAppear(perform: startPolishDownload)
    }

    /// First run starts Polish's download right away, so it is usually done
    /// by the time setup is: no Download click, and the person can dictate
    /// (rule-cleaned) while it runs. Cancel is on "Make it yours" and Writing.
    private func startPolishDownload() {
        guard let polish = services.polish, polish.mode != .off,
              case .needsDownload? = polish.status else { return }
        polish.download()
    }

    // MARK: Steps

    @ViewBuilder private func stepView(_ step: JotSetupState.Step) -> some View {
        switch step {
        case .welcome: SetupWelcome()
        case .microphone: SetupMicrophone(advance: { advance(from: .microphone) },
                                          bringToFront: { state.bringToFront?() })
        case .accessibility: SetupAccessibility(advance: { advance(from: .accessibility) },
                                                bringToFront: { state.bringToFront?() })
        case .tryIt: SetupTryIt()
        case .makeItYours: SetupMakeItYours()
        case .done: SetupDone(openAtLogin: $state.openAtLogin)
        }
    }

    /// A step that moves on by itself does so only if it is still showing
    /// (the user may have gone Back meanwhile).
    private func advance(from step: JotSetupState.Step) {
        if state.step == step { state.forward() }
    }

    /// Horizontal slide with a slight blur crossfade; mirrored going back.
    /// Reduce Motion: crossfade only.
    private var stepTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let d = state.direction
        return .asymmetric(
            insertion: .modifier(active: StepSlide(x: 56 * d, blur: 6, opacity: 0),
                                 identity: StepSlide(x: 0, blur: 0, opacity: 1)),
            removal: .modifier(active: StepSlide(x: -56 * d, blur: 6, opacity: 0),
                               identity: StepSlide(x: 0, blur: 0, opacity: 1)))
    }

    // MARK: Footer

    /// One fixed-height bar on every step: Back, the dots and the trailing
    /// button share one centre line, and Back's text sits as far from the left
    /// edge as the trailing button's edge sits from the right.
    private var footer: some View {
        ZStack {
            HStack(spacing: 0) {
                if state.step != .welcome && state.step != .done {
                    Button("Back") { state.back() }
                        .buttonStyle(JotTextButtonStyle())
                        .keyboardShortcut(.leftArrow, modifiers: .command)
                        .padding(.leading, -JotTextButtonStyle.horizontalPadding)
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
                primaryButton
            }
            SetupProgressDots(count: JotSetupState.Step.allCases.count, index: state.step.rawValue)
        }
        .frame(height: JotMetric.largeButtonHeight)
        .padding(.horizontal, SetupLayout.barInset)
        .padding(.bottom, SetupLayout.barInset)
        .jotAnimation(JotMotion.snappy, value: state.step)
    }

    @ViewBuilder private var primaryButton: some View {
        let perms = services.permissions
        switch state.step {
        case .welcome:
            if services.runsFromDiskImage {
                // Permissions granted to a copy on the disk image are lost
                // with it, and a second copy opened from Applications would
                // only bring this one forward: quit first.
                Button("Quit Jott") { NSApp.terminate(nil) }
                    .jotPrimaryButton()
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Get Started") { state.forward() }
                    .jotPrimaryButton()
                    .keyboardShortcut(.defaultAction)
            }
        case .microphone:
            if perms.microphone == .granted {
                Button("Continue") { state.forward() }
                    .jotPrimaryButton()
                    .keyboardShortcut(.defaultAction)
            } else if perms.microphone == .denied {
                Button("Open System Settings") { perms.openMicrophoneSettings() }
                    .jotPrimaryButton()
            } else {
                Button("Allow Microphone") { perms.requestMicrophone() }
                    .jotPrimaryButton()
                    .keyboardShortcut(.defaultAction)
            }
        case .accessibility:
            if perms.accessibility == .granted {
                Button("Continue") { state.forward() }
                    .jotPrimaryButton()
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Open System Settings") { perms.openAccessibilitySettings() }
                    .jotPrimaryButton()
                    .keyboardShortcut(.defaultAction)
            }
        case .tryIt:
            // No disabled button while they try: just a quiet way out until it works.
            if services.activity.lastTranscript == nil {
                Button("Skip for Now") { state.forward() }
                    .jotSetupSecondaryButton()
                    .transition(.opacity)
            } else {
                Button("Continue") { state.forward() }
                    .jotPrimaryButton()
                    .keyboardShortcut(.defaultAction)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        case .makeItYours:
            // Everything here is optional: Continue is always there.
            Button("Continue") { state.forward() }
                .jotPrimaryButton()
                .keyboardShortcut(.defaultAction)
        case .done:
            Button("Done") { state.onFinish?(state.openAtLogin) }
                .jotPrimaryButton()
                .keyboardShortcut(.defaultAction)
        }
    }
}

private struct StepSlide: ViewModifier {
    var x: CGFloat
    var blur: CGFloat
    var opacity: Double

    func body(content: Content) -> some View {
        content.offset(x: x).blur(radius: blur).opacity(opacity)
    }
}

struct SetupProgressDots: View {
    let count: Int
    let index: Int

    var body: some View {
        // Done and upcoming dots both clear 3:1 on the surface; the current
        // one is the long, saturated fill.
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == index ? JotColor.fill : (i < index ? JotColor.tintBar : JotColor.quiet))
                    .frame(width: i == index ? 24 : 8, height: 8)
            }
        }
        .jotAnimation(JotMotion.pop, value: index)
        .accessibilityElement()
        .accessibilityLabel("Step \(index + 1) of \(count)")
    }
}

// MARK: - Shared step layout

/// Fixed slots shared by every step, so nothing moves between them.
enum SetupLayout {
    /// Top of the illustration box from the window's top edge.
    static let top: CGFloat = 40
    /// The illustration box: every step's artwork is centred inside it.
    static let artSize = CGSize(width: 360, height: 176)
    static let titleGap: CGFloat = 24
    static let titleHeight: CGFloat = 44
    static let bodyWidth: CGFloat = 460
    /// The one accessory zone (privacy line, Accessibility card, try-it
    /// field, done card).
    static let accessoryWidth: CGFloat = 420
    /// Make it yours: a card of rows.
    static let wideAccessoryWidth: CGFloat = 520
    /// Bottom bar inset from the left, right and bottom edges.
    static let barInset: CGFloat = 28
}

/// Illustration box, title, body, accessory zone, all at fixed places.
/// `wide` is for a step whose accessory is a list (Make it yours): no
/// illustration, a wider accessory zone.
struct SetupPage<Art: View, Extra: View>: View {
    let title: String
    let message: String
    var wide = false
    @ViewBuilder var art: Art
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(spacing: 0) {
            if !wide {
                art
                    .frame(width: SetupLayout.artSize.width, height: SetupLayout.artSize.height)
            }
            Text(title)
                .font(JotFont.title)
                .tracking(JotFont.greetingTracking)
                .lineLimit(1)
                .foregroundStyle(JotColor.primary)
                .contentTransition(.opacity)
                .frame(height: SetupLayout.titleHeight)
                .padding(.top, SetupLayout.titleGap)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(JotFont.lead)
                .lineSpacing(2.5)
                .foregroundStyle(JotColor.secondary)
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
                .frame(width: SetupLayout.bodyWidth)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            extra
                .frame(width: wide ? SetupLayout.wideAccessoryWidth : SetupLayout.accessoryWidth)
                .padding(.top, wide ? 26 : 22)
            Spacer(minLength: 0)
        }
        .padding(.top, wide ? SetupLayout.top + 24 : SetupLayout.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
