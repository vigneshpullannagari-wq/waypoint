import SwiftUI

struct RootView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        MapHomeView()
            .onAppear {
                session.restoreLockIfNeeded(pairing: pairing)
                AppExpiry.scheduleReminders()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { session.restoreLockIfNeeded(pairing: pairing) }
            }
            .alert("Waypoint", isPresented: Binding(
                get: { session.lastError != nil },
                set: { if !$0 { session.lastError = nil } }
            )) {
                Button("OK", role: .cancel) { session.lastError = nil }
            } message: {
                Text(session.lastError ?? "")
            }
    }
}
