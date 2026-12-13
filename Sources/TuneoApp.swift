import SwiftUI

@main
struct TuneoApp: App {
    @StateObject private var library = Library()
    @StateObject private var player = PlayerManager()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(player.progress)
                .task { await library.scan() }
                .onOpenURL { url in
                    Task { await library.importFiles([url]) }
                }
        }
    }
}
