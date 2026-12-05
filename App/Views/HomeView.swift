import AVFoundation
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var host: DictationHost
    @AppStorage(DictationSettings.aiEditingKey, store: DictationSettings.defaults)
    private var usesAIEditing = false
    @AppStorage(DictationSettings.punctuationKey, store: DictationSettings.defaults)
    private var punctuation = PunctuationStyle.full.rawValue
    @AppStorage(VoiceConsent.key, store: DictationSettings.defaults)
    private var consentVersion = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsHowTo = false
    @State private var showsPrivacy = false

    private var hasMicrophone: Bool { host.microphonePermission == .granted }
    private var hasKeyboard: Bool { host.keyboardStatus != nil }
    private var hasFullAccess: Bool { host.keyboardStatus?.hasFullAccess == true }
    private var hasVoiceConsent: Bool { consentVersion >= VoiceConsent.currentVersion }
    private var isSetUp: Bool { hasMicrophone && hasKeyboard && hasFullAccess }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                hero
                if !hasVoiceConsent { VoiceConsentCard { VoiceConsent.grant() } }
                if !isSetUp { setupCard }
                howToCard
                editingCard
                Button("Գաղտնիություն") { showsPrivacy = true }
                    .font(.system(size: 15, weight: .semibold))
                    .tint(Brand.muted)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("privacyButton")
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .background(Brand.paper.ignoresSafeArea())
        .sheet(isPresented: $showsPrivacy) {
            PrivacySheet().environmentObject(host)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            BrandLogo(size: 42)
            Text("Armenian Voice Typing")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Brand.ink)
        }
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(statusLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Brand.cream)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.16), in: Capsule())
                Spacer()
                WaveformMark(color: Brand.apricot, barCount: 7, height: 30, isAnimating: host.isSessionLive)
            }
            .padding(.bottom, 8)

            Text(heroTitle)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Brand.cream)
                .fixedSize(horizontal: false, vertical: true)
            Text(heroDetail)
                .font(.system(size: 16))
                .foregroundStyle(Brand.cream.opacity(0.84))
                .fixedSize(horizontal: false, vertical: true)

            if host.isSessionLive {
                BrandButton(title: "Անջատել", kind: .onSurface) { host.endSession() }
                    .accessibilityIdentifier("sessionToggle")
                    .padding(.top, 8)
            } else if !hasMicrophone {
                BrandButton(title: "Թույլատրել խոսափողը", kind: .onSurface) { allowMicrophone() }
                    .padding(.top, 8)
            } else if hasVoiceConsent, host.keyboardNeedsVoiceMode {
                BrandButton(title: "Միացնել ձայնային ռեժիմը", kind: .onSurface) { host.startSession() }
                    .accessibilityIdentifier("voiceModeButton")
                    .padding(.top, 8)
            }
        }
        .brandPanel()
    }

    private var statusLabel: String {
        if host.isSessionLive { return "Միացված է" }
        return isSetUp && hasVoiceConsent ? "Պատրաստ է" : "Մի քայլ է մնացել"
    }

    private var heroTitle: String {
        if host.isSessionLive { return "Ձայնային ռեժիմը միացված է" }
        return hasMicrophone ? "Խոսեք, և տեքստը կգրվի" : "Թույլատրեք խոսափողը"
    }

    private var heroDetail: String {
        if host.isSessionLive { return "Վերադարձեք ցանկացած հավելված և սեղմեք «Խոսել»։" }
        return hasMicrophone
            ? "Բացեք ցանկացած հավելված և սեղմեք «Խոսել» ստեղնաշարի վրա։"
            : "Առանց խոսափողի ձայնով գրել հնարավոր չէ։"
    }

    private var howToCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { showsHowTo.toggle() }
            } label: {
                HStack {
                    Text("Ինչպես գրել ձայնով")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Brand.ink)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Brand.muted)
                        .rotationEffect(.degrees(showsHowTo ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("howToToggle")
            .accessibilityValue(showsHowTo ? "Բացված է" : "Փակված է")

            if showsHowTo {
                HowToSteps()
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, -6)
        .brandCard(padding: 20)
        .clipped()
    }

    private var editingCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Տեքստի խմբագրում")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Brand.ink)

            Toggle(isOn: $usesAIEditing) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("AI խմբագրում")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Brand.ink)
                    Text("Հեռացնում է ավելորդ բառերն ու ուղղում է տեքստը։ Միացված լինելիս տեքստն ուղարկվում է Google Gemini-ին։")
                        .font(.system(size: 13))
                        .foregroundStyle(Brand.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(Color.accentColor)
            .accessibilityIdentifier("aiEditingToggle")

            VStack(alignment: .leading, spacing: 8) {
                Text("Գրելաոճ")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Brand.ink)
                Picker("Գրելաոճ", selection: $punctuation) {
                    Text("Լրիվ").tag(PunctuationStyle.full.rawValue)
                    Text("Թեթև").tag(PunctuationStyle.light.rawValue)
                    Text("Գեղեցիկ").tag(PunctuationStyle.rewrite.rawValue)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("punctuationPicker")
                Text(styleDescription)
                    .font(.system(size: 13))
                    .foregroundStyle(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("styleDescription")
            }
        }
        .brandCard(padding: 20)
        // The beautiful style is written by the AI, so choosing it turns AI editing on,
        // and turning AI editing off goes back to full punctuation.
        .onChange(of: punctuation) { _, style in
            if PunctuationStyle(rawValue: style)?.needsAIEditing == true { usesAIEditing = true }
        }
        .onChange(of: usesAIEditing) { _, isOn in
            if !isOn, PunctuationStyle(rawValue: punctuation)?.needsAIEditing == true {
                punctuation = PunctuationStyle.full.rawValue
            }
        }
    }

    private var styleDescription: String {
        switch PunctuationStyle(rawValue: punctuation) ?? .full {
        case .full: "Պահում է ձեր բառերը և բոլոր կետադրական նշանները։"
        case .light: "Առանց կետադրական նշանների և մեծատառերի։"
        case .rewrite: "AI-ը ձեր ասածից գրում է կարճ ու գեղեցիկ տեքստ։ Մի փոքր ավելի երկար է տևում։"
        }
    }

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Ավարտեք կարգավորումը")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Brand.ink)
                .padding(.bottom, 8)
            setupRow("Ստեղնաշար", detail: "Ավելացրեք «Armenian Voice Typing»-ը", isDone: hasKeyboard, action: openSettings)
            setupRow("Full Access", detail: "Միացրեք ստեղնաշարի համար", isDone: hasFullAccess, action: openSettings)
            setupRow("Խոսափող", detail: "Թույլատրեք այս հավելվածին", isDone: hasMicrophone, action: allowMicrophone)
        }
        .brandCard(padding: 20)
    }

    private func setupRow(_ title: String, detail: String, isDone: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 23))
                    .foregroundStyle(isDone ? Color.accentColor : Brand.line)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Brand.ink)
                    if !isDone {
                        Text(detail)
                            .font(.system(size: 13))
                            .foregroundStyle(Brand.muted)
                    }
                }
                Spacer()
                if !isDone {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Brand.muted)
                }
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(isDone)
    }

    private func allowMicrophone() {
        if host.microphonePermission == .undetermined {
            Task { _ = await host.requestMicrophonePermission() }
            return
        }
        openSettings()
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// Shown when the keyboard opens the app to turn on voice mode. iOS gives apps no public way
/// to jump back, so this teaches the system's own return gestures.
struct SessionReturnView: View {
    @EnvironmentObject private var host: DictationHost

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            BrandLogo(size: 92)
            if host.isSessionLive {
                WaveformMark(barCount: 11, height: 38)
            }

            Text(host.isSessionLive ? "Ձայնային ռեժիմը միացված է" : "Թույլատրեք խոսափողը")
                .font(.brandTitle)
                .foregroundStyle(Brand.ink)
                .multilineTextAlignment(.center)

            Text(host.isSessionLive
                 ? "Վերադարձեք նախորդ հավելվածը։ Թելադրումը կսկսվի ինքնաբերաբար։"
                 : "Առանց խոսափողի ձայնով գրել հնարավոր չէ։")
                .font(.system(size: 17))
                .foregroundStyle(Brand.muted)
                .multilineTextAlignment(.center)

            if host.isSessionLive {
                Label("Սահեցրեք ներքևի գիծը աջ կամ սեղմեք ◀ վերևում", systemImage: "hand.draw.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Brand.ink)
                    .brandCard(padding: 14)
            }
            Spacer()
            if !host.isSessionLive {
                BrandButton(title: "Թույլատրել խոսափողը") {
                    Task {
                        if host.microphonePermission == .denied {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                await UIApplication.shared.open(url)
                            }
                        } else if await host.requestMicrophonePermission() {
                            host.startSession()
                        }
                    }
                }
            }
            BrandButton(title: "Փակել", kind: .quiet) { host.showsSessionReturn = false }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Brand.paper.ignoresSafeArea())
    }
}
