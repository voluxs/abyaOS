import HarnessClient
import HarnessContracts
import HarnessIOSCore
import SwiftUI

@main
struct AbyaIOSApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel: IOSCompanionViewModel

    private let fixture: SimulatedIOSRuntimeClient

    init() {
        let client = SimulatedIOSRuntimeClient()
        fixture = client
        let prefs = UserDefaultsIOSPreferencesStore()
        let lifecycle = IOSLifecycleCoordinator(client: client, preferencesStore: prefs)
        let vm = IOSCompanionViewModel(
            client: client,
            lifecycle: lifecycle,
            preferencesStore: prefs,
            appInfo: .fromBundle()
        )
        _viewModel = State(initialValue: vm)
    }

    var body: some Scene {
        WindowGroup {
            RootContainerView(viewModel: viewModel)
                .task {
                    await fixture.seedStarterFixtures()
                    await viewModel.bootstrap()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    let mapped: IOSSceneLifecyclePhase
                    switch newPhase {
                    case .active: mapped = .active
                    case .inactive: mapped = .inactive
                    case .background: mapped = .background
                    @unknown default: mapped = .inactive
                    }
                    Task {
                        await viewModel.handleScenePhaseChange(mapped)
                    }
                }
        }
    }
}
