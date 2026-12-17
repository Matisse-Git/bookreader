import SwiftData
import SwiftUI

@main
struct BookReaderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var env = AppEnvironment()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        URLCache.shared = URLCache(memoryCapacity: 40 << 20, diskCapacity: 300 << 20)
    }

    var body: some Scene {
        WindowGroup {
            AppShell()
                .environment(env.router)
                .environment(env.settings)
                .environment(env.metadata)
                .environment(env.importer)
                .environment(env.account)
                .environment(env.sync)
                .environment(env.home)
                .environment(env.shelf)
                .environment(env.lock)
                .environment(env.fold)
                .onHingeChange { _, context in env.fold.update(context) }
                .modelContainer(env.container)
                .tint(Theme.accent)
                .onOpenURL { env.handle(url: $0) }
                .onContinueUserActivity(SpotlightIndexer.activityType) { activity in
                    SpotlightIndexer.handle(activity, container: env.container, router: env.router)
                }
                .onContinueUserActivity("com.apple.corespotlightitem") { activity in
                    SpotlightIndexer.handle(activity, container: env.container, router: env.router)
                }
                .task {
                    ContinueReadingIntent.environment = env
                    env.appBecameActive()
                    SpotlightIndexer.shared.reindex(container: env.container, settings: env.settings)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { env.appBecameActive() }
            if phase == .background { env.appWentToBackground() }
            env.lock.scenePhaseChanged(phase, settings: env.settings)
        }
    }
}
