import AVFoundation
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var host: DictationHost

    private var needsMicrophone: Bool { host.microphonePermission != .granted }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Հայերեն Ձայն")
                    .font(.brandTitle)
                    .foregroundStyle(Brand.ink)
                    .padding(.top, 8)

                if needsMicrophone { microphoneCard }
                sessionCard
                HowToSteps().brandCard(padding: 18)
                #if DEBUG
                developerCard
                #endif
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)
        }
        .background(Brand.paper.ignoresSafeArea())
    }

    private var microphoneCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Մի քայլ է մնացել")
                .font(.system(size: 20, weight: .regular, design: .serif))
                .foregroundStyle(Brand.ink)
            Text("Թույլատրեք խոսափողը՝ ձայնով գրելու համար։")
                .font(.system(size: 14))
                .foregroundStyle(Brand.muted)
            BrandButton(title: "Թույլատրել խոսափողը") { allowMicrophone() }
        }
        .brandCard()
    }

    private var sessionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(host.isSessionLive ? Color.accentColor : Brand.line)
                    if host.isSessionLive {
                        WaveformMark(color: Brand.paper, barCount: 5, height: 22)
                    } else {
                        Image(systemName: "mic.slash.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(Brand.muted)
                    }
                }
                .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(host.isSessionLive ? "Ձայնային ռեժիմը միացված է" : "Ձայնային ռեժիմն անջատված է")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Brand.ink)
                    Text(host.isSessionLive
                         ? "Վերադարձեք ցանկացած հավելված և սեղմեք խոսափողը։"
                         : "Ստեղնաշարի խոսափողն ինքը կմիացնի այն։")
                        .font(.system(size: 13))
                        .foregroundStyle(Brand.muted)
                }
            }
            BrandButton(title: host.isSessionLive ? "Անջատել" : "Միացնել") {
                if host.isSessionLive { host.endSession() } else { host.startSession() }
            }
            .accessibilityIdentifier("sessionToggle")
        }
        .brandCard()
    }

    #if DEBUG
    private var developerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Մշակողի համար")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Brand.muted)
            Toggle("Մոդելավորել հիմնական մոդելի ձախողումը", isOn: $host.simulatePrimaryFailure)
                .font(.system(size: 14))
            LabeledContent("Մոդել", value: host.state.providerName ?? "—").font(.system(size: 13))
            LabeledContent("Վիճակ", value: host.state.phase.rawValue).font(.system(size: 13))
        }
        .brandCard()
    }
    #endif

    private func allowMicrophone() {
        if host.microphonePermission == .undetermined {
            Task { _ = await host.requestMicrophonePermission() }
            return
        }
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// Shown when the keyboard opens the app to turn on voice mode. iOS gives apps no public way
/// to jump back, so this teaches the system's own return gestures.
struct SessionReturnView: View {
    @EnvironmentObject private var host: DictationHost

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            ZStack {
                Circle().fill(host.isSessionLive ? Color.accentColor : Brand.line)
                if host.isSessionLive {
                    WaveformMark(color: Brand.paper, barCount: 7, height: 40)
                } else {
                    Image(systemName: "mic.slash.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(Brand.muted)
                }
            }
            .frame(width: 104, height: 104)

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
