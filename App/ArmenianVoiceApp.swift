import SwiftUI

@main
struct ArmenianVoiceApp: App {
    @StateObject private var host = DictationHost()
    @AppStorage("onboardingComplete") private var onboardingComplete = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if onboardingComplete {
                    HomeView()
                } else {
                    OnboardingView { onboardingComplete = true }
                }
            }
            .environmentObject(host)
            .fullScreenCover(isPresented: Binding(
                get: { host.showsSessionReturn && onboardingComplete },
                set: { host.showsSessionReturn = $0 }
            )) {
                SessionReturnView().environmentObject(host)
            }
            .onOpenURL { host.handleOpenURL($0) }
            .task { host.refreshKeyboardPass() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                host.refreshKeyboardStatus()
                host.refreshKeyboardPass()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                // Once the user has gone back to their app, the return screen has done its job.
                host.showsSessionReturn = false
            }
        }
    }
}
