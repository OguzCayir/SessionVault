import SwiftUI

@main
struct SessionVaultApp: App {
    @StateObject private var lib = Library()
    private let timer = Timer.publish(every: 120, on: .main, in: .common).autoconnect()

    var body: some Scene {
        WindowGroup {
            MainView().environmentObject(lib).frame(minWidth: 900, minHeight: 560)
                .onReceive(timer) { _ in lib.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    lib.refresh()
                }
        }
        .defaultSize(width: 1240, height: 800)
        Settings { SettingsView().environmentObject(lib) }
    }
}
