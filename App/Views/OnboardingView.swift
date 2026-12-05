import AVFoundation
import SwiftUI

enum OnboardingStep: Int, CaseIterable {
    case welcome, voiceConsent, keyboardSettings, microphone, howItWorks
}

/// The first-run flow. The step is saved, so a trip to Settings, or a relaunch, resumes here.
struct OnboardingView: View {
    @EnvironmentObject private var host: DictationHost
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("onboardingStep") private var storedStep = 0
    @State private var openedSettings = false
    let onFinish: () -> Void

    private var step: OnboardingStep { OnboardingStep(rawValue: storedStep) ?? .welcome }

    var body: some View {
        VStack(spacing: 0) {
            if step != .welcome { header }
            screen
                .id(step)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(x: 24)),
                    removal: .opacity
                ))
        }
        .background(Brand.paper.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.24), value: storedStep)
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            host.refreshKeyboardStatus()
            if step == .keyboardSettings, openedSettings {
                openedSettings = false
                advance()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button(action: goBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Brand.ink)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Հետ")

            HStack(spacing: 6) {
                ForEach(1..<OnboardingStep.allCases.count, id: \.self) { index in
                    Capsule()
                        .fill(index <= step.rawValue ? Color.accentColor : Brand.line)
                        .frame(height: 5)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Քայլ \(step.rawValue + 1), \(OnboardingStep.allCases.count)-ից")

            Color.clear.frame(width: 36, height: 36)
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    @ViewBuilder
    private var screen: some View {
        switch step {
        case .welcome:
            WelcomeScreen { advance() }
        case .voiceConsent:
            VoiceConsentScreen(
                onAgree: {
                    VoiceConsent.grant()
                    advance()
                },
                onNotNow: { advance() }
            )
        case .keyboardSettings:
            KeyboardSettingsScreen(
                onOpenSettings: {
                    openedSettings = true
                    openSettings()
                },
                onAlreadyDone: { advance() }
            )
        case .microphone:
            MicrophoneScreen(onGranted: { advance() }, onOpenSettings: openSettings)
        case .howItWorks:
            HowItWorksScreen {
                storedStep = 0
                onFinish()
            }
        }
    }

    private func advance() {
        guard let next = OnboardingStep(rawValue: step.rawValue + 1) else { return }
        storedStep = next.rawValue
    }

    private func goBack() {
        var target = OnboardingStep(rawValue: step.rawValue - 1) ?? .welcome
        // The microphone step skips itself once granted, so going back must pass over it.
        if target == .microphone, host.microphonePermission == .granted {
            target = .keyboardSettings
        }
        storedStep = target.rawValue
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - Shared layout

struct OnboardingScaffold<Content: View, Footer: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { content }
                    .frame(maxWidth: 520, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity)
            }
            .clipped()
            VStack(spacing: 4) { footer }
                .frame(maxWidth: 520)
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 10)
        }
    }
}

struct OnboardingHeading: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.brandTitle)
                .tracking(-0.5)
                .foregroundStyle(Brand.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.system(size: 17))
                    .foregroundStyle(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct StepNumber: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Color.accentColor)
            .frame(width: 30, height: 30)
            .background(Color.accentColor.opacity(0.13), in: Circle())
    }
}

/// How to dictate, in three steps. Onboarding and Home both show it.
struct HowToSteps: View {
    private let steps = [
        ("Ընտրեք ստեղնաշարը", "Ցանկացած հավելվածում պահեք 🌐 կոճակը և ընտրեք «Armenian Voice Typing»-ը։"),
        ("Սեղմեք «Խոսել»", "Խոսեք բնական ձևով, առանց հավելվածից դուրս գալու։"),
        ("Ավարտեք ✓ կոճակով", "Տեքստը կհայտնվի այնտեղ, որտեղ գրում եք։")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 12) {
                    StepNumber(number: index + 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(step.0)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Brand.ink)
                        Text(step.1)
                            .font(.system(size: 14))
                            .foregroundStyle(Brand.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Intro

private struct WelcomeScreen: View {
    let onNext: () -> Void

    var body: some View {
        OnboardingScaffold {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    BrandLogo(size: 68)
                        .overlay(
                            RoundedRectangle(cornerRadius: 68 * 0.2237, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                        )
                    Spacer()
                    WaveformMark(color: Brand.apricot, barCount: 9, height: 42)
                }
                .padding(.bottom, 22)
                Text("Խոսեք հայերեն։\nՏեքստը կգրվի ինքն իրեն։")
                    .font(.brandHero)
                    .foregroundStyle(Brand.cream)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Ձայնային ստեղնաշար՝ ցանկացած հավելվածի համար։")
                    .font(.system(size: 17))
                    .foregroundStyle(Brand.cream.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .brandPanel(padding: 24)

            VStack(alignment: .leading, spacing: 10) {
                Text("Դուք ասում եք")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Brand.muted)
                Text("ըը բարև, վաղը ժամը երեքին, չէ, չորսին կհանդիպենք")
                    .font(.system(size: 16))
                    .foregroundStyle(Brand.muted)
                Divider().overlay(Brand.line).padding(.vertical, 2)
                Text("Գրվում է")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("Բարև, վաղը ժամը չորսին կհանդիպենք։")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Brand.ink)
            }
            .brandCard(padding: 20)
        } footer: {
            BrandButton(title: "Սկսել", action: onNext)
        }
    }
}

// MARK: - Voice permission

private struct VoiceConsentScreen: View {
    let onAgree: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        OnboardingScaffold {
            OnboardingHeading(
                title: "Ձեր ձայնի մշակումը",
                detail: "Որպեսզի ձայնը դառնա տեքստ, ձեր թելադրած ձայնն ուղարկվում է երրորդ կողմի AI ծառայություններին։"
            )
            VoiceConsentDetails().brandCard(padding: 18)
            PrivacyPolicyLink()
        } footer: {
            BrandButton(title: "Համաձայն եմ", action: onAgree)
                .accessibilityIdentifier("voiceConsentAgree")
            BrandButton(title: "Հիմա ոչ", kind: .quiet, action: onNotNow)
        }
    }
}

// MARK: - Keyboard

private struct KeyboardSettingsScreen: View {
    let onOpenSettings: () -> Void
    let onAlreadyDone: () -> Void

    var body: some View {
        OnboardingScaffold {
            OnboardingHeading(title: "Ավելացրեք ստեղնաշարը", detail: "Կարգավորումներում կատարեք այս երեք քայլը, հետո վերադարձեք։")
            VStack(spacing: 0) {
                settingsRow(number: 1, title: "Keyboards", trailing: .chevron)
                Divider().overlay(Brand.line).padding(.leading, 54)
                settingsRow(number: 2, title: "Armenian Voice Typing", trailing: .toggle)
                Divider().overlay(Brand.line).padding(.leading, 54)
                settingsRow(number: 3, title: "Allow Full Access", trailing: .toggle)
            }
            .background(Brand.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Brand.line, lineWidth: 1)
            )
            Text("iOS-ը նախազգուշացում ցույց կտա։ Սեղմեք «Allow»։ Full Access-ն անհրաժեշտ է ձայնով գրելու համար։ Ստեղներով գրածը չի պահվում և չի ուղարկվում։")
                .font(.system(size: 14))
                .foregroundStyle(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            BrandButton(title: "Բացել Կարգավորումները", action: onOpenSettings)
            BrandButton(title: "Արդեն արել եմ", kind: .quiet, action: onAlreadyDone)
        }
    }

    private enum Trailing { case chevron, toggle }

    private func settingsRow(number: Int, title: String, trailing: Trailing) -> some View {
        HStack(spacing: 12) {
            StepNumber(number: number)
            Text(title).font(.system(size: 16)).foregroundStyle(Brand.ink)
            Spacer()
            switch trailing {
            case .chevron:
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Brand.muted)
            case .toggle:
                Capsule()
                    .fill(Color.green)
                    .frame(width: 44, height: 26)
                    .overlay(alignment: .trailing) {
                        Circle().fill(.white).frame(width: 22, height: 22).padding(.trailing, 2)
                    }
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
    }
}

// MARK: - Microphone

private struct MicrophoneScreen: View {
    @EnvironmentObject private var host: DictationHost
    let onGranted: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        OnboardingScaffold {
            OnboardingHeading(
                title: "Թույլատրեք խոսափողը",
                detail: "Խոսափողն օգտագործվում է միայն ձեր թելադրած խոսքը տեքստի վերածելու համար։"
            )
            VStack(spacing: 18) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(Brand.wine)
                    .frame(width: 82, height: 82)
                    .background(Brand.cream, in: Circle())
                WaveformMark(color: Brand.apricot, barCount: 15, height: 38)
            }
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
            .brandPanel()
            if host.microphonePermission == .denied {
                Text("Խոսափողն արգելված է։ Միացրեք այն Կարգավորումներում։")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.accentColor)
            }
        } footer: {
            if host.microphonePermission == .denied {
                BrandButton(title: "Բացել Կարգավորումները", action: onOpenSettings)
            } else {
                BrandButton(title: "Թույլատրել խոսափողը") {
                    Task {
                        if await host.requestMicrophonePermission() { onGranted() }
                    }
                }
            }
        }
        .onAppear {
            host.refreshKeyboardStatus()
            if host.microphonePermission == .granted { onGranted() }
        }
        .onChange(of: host.microphonePermission) { _, permission in
            if permission == .granted { onGranted() }
        }
    }
}

// MARK: - How it works

private struct HowItWorksScreen: View {
    let onFinish: () -> Void

    var body: some View {
        OnboardingScaffold {
            OnboardingHeading(title: "Պատրաստ է։ Ահա թե ինչպես գրել ձայնով")
            HowToSteps().brandCard(padding: 18)
        } footer: {
            BrandButton(title: "Հասկանալի է", action: onFinish)
        }
    }
}
