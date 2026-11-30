import LocalAuthentication
import Observation
import SwiftUI

/// Face ID for the whole app, and for showing 18+ series.
@MainActor
@Observable
final class AppLock {
    var isLocked = false
    /// 18+ series shown until the app goes to the background.
    var adultUnlocked = false

    func scenePhaseChanged(_ phase: ScenePhase, settings: AppSettings) {
        if phase == .background {
            adultUnlocked = false
            if settings.appRequiresFaceID { isLocked = true }
        }
    }

    func unlockApp() async {
        if await authenticate("Unlock BookReader") { isLocked = false }
    }

    func unlockAdult() async {
        if await authenticate("Show 18+ series") { adultUnlocked = true }
    }

    func authenticate(_ reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return true }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

struct LockedView: View {
    @Environment(AppLock.self) private var lock

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThickMaterial).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("BookReader is Locked").font(.title3.weight(.semibold))
                Button("Unlock with Face ID") { Task { await lock.unlockApp() } }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
            }
        }
        .task { await lock.unlockApp() }
    }
}
