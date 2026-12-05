import SwiftUI

/// Says who receives the user's voice. Onboarding, Home, and the Privacy sheet all show it.
struct VoiceConsentDetails: View {
    private let rows = [
        ("waveform", "ElevenLabs", "Ձեր ձայնը վերածում է տեքստի։"),
        ("sparkles", "Google Gemini", "Ճանաչում է ձայնը, երբ ElevenLabs-ը հասանելի չէ։ Եթե միացնեք AI խմբագրումը, խմբագրում է նաև տեքստը։"),
        ("lock.fill", "Armenian Voice Typing", "Մեր սերվերները չեն պահում ձեր ձայնը կամ թելադրած տեքստը։")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(rows, id: \.1) { icon, title, detail in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 32, height: 32)
                        .background(Color.accentColor.opacity(0.13), in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Brand.ink)
                        Text(detail)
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

struct PrivacyPolicyLink: View {
    var body: some View {
        if let url = VoiceConsent.privacyPolicyURL {
            Link("Գաղտնիության քաղաքականություն", destination: url)
                .font(.system(size: 15, weight: .semibold))
                .tint(Color.accentColor)
                .frame(minHeight: 44)
                .accessibilityIdentifier("privacyPolicyLink")
        }
    }
}

/// Asks on Home when the user skipped the question in onboarding or installed an older version.
struct VoiceConsentCard: View {
    let onAgree: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Թույլատրեք ձայնի մշակումը")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Brand.ink)
            Text("Ձայնով գրելու համար ձեր ձայնն ուղարկվում է երրորդ կողմի AI ծառայություններին։")
                .font(.system(size: 15))
                .foregroundStyle(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
            VoiceConsentDetails()
            PrivacyPolicyLink()
            BrandButton(title: "Համաձայն եմ", action: onAgree)
                .accessibilityIdentifier("voiceConsentAgree")
        }
        .brandCard(padding: 20)
    }
}

/// Where the user can read the policy and change their answer at any time.
struct PrivacySheet: View {
    @EnvironmentObject private var host: DictationHost
    @Environment(\.dismiss) private var dismiss
    @AppStorage(VoiceConsent.key, store: DictationSettings.defaults) private var consentVersion = 0

    private var hasConsent: Bool { consentVersion >= VoiceConsent.currentVersion }

    var body: some View {
        OnboardingScaffold {
            OnboardingHeading(
                title: "Գաղտնիություն",
                detail: hasConsent
                    ? "Դուք թույլատրել եք ձայնի մշակումը։ Կարող եք չեղարկել ցանկացած պահի։"
                    : "Ձայնի մշակումը թույլատրված չէ, ուստի ձայնով գրելն անջատված է։ Ստեղներով գրելը շարունակում է աշխատել։"
            )
            VoiceConsentDetails().brandCard(padding: 18)
            PrivacyPolicyLink()
        } footer: {
            if hasConsent {
                BrandButton(title: "Չեղարկել համաձայնությունը", kind: .quiet) {
                    host.withdrawVoiceConsent()
                }
                .accessibilityIdentifier("voiceConsentWithdraw")
            } else {
                BrandButton(title: "Համաձայն եմ") { VoiceConsent.grant() }
                    .accessibilityIdentifier("voiceConsentAgree")
            }
            BrandButton(title: "Փակել", kind: .quiet) { dismiss() }
        }
        .background(Brand.paper.ignoresSafeArea())
    }
}
