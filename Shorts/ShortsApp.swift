import AVFoundation
import SwiftUI

@main
struct ShortsApp: App {
    @StateObject private var session = SessionStore()
    /// El pool de reproductores vive a nivel de app: las pestañas
    /// comparten ventana de precarga y el cambio de fuente no deja
    /// shorts sonando detrás.
    @StateObject private var pool = ShortsPlayerPool()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Como en X o TikTok: el sonido manda sobre el interruptor
        // de silencio.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(pool)
                .preferredColorScheme(.dark)
                .task {
                    await session.restore()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        pool.pauseAll()
                    } else if phase == .active {
                        Task { await session.renewSessionIfNeeded() }
                    }
                }
        }
    }
}
