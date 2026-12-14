import SwiftUI

@main
struct TuneoApp: App {
    @StateObject private var library = Library()
    @StateObject private var player = PlayerManager()
    @StateObject private var server = WebDAVServer()
    @AppStorage("lang") private var lang = "auto"
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .id(lang)                                   // rebuild the UI when the language changes
                .environmentObject(library)
                .environmentObject(library.importProgress)
                .environmentObject(player)
                .environmentObject(player.progress)
                .environmentObject(player.eqState)
                .environmentObject(server)
                .task {
                    server.onChange = { Task { await library.scan() } }   // files copied over Wi-Fi appear automatically
                    await library.scan()
                }
                .onOpenURL { url in
                    Task { await library.importFiles([url]) }
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active { server.refreshAddress() }
                }
        }
    }
}
