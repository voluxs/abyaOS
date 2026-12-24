import AppKit
import HarnessClient
import HarnessMacUI
import SwiftUI

@main
struct HarnessMacApp: App {
    private let daemonLauncher: LocalDaemonLauncher
    @State private var coordinator: AppLifecycleCoordinator
    @State private var model: HarnessAppModel

    init() {
        #if ABYA_PAIRING_PREVIEW
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("abya-wifi-preview-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        let launcher = LocalDaemonLauncher(stateDirectoryOverride: directory)
        self.daemonLauncher = launcher
        let lifecycle = AppLifecycleCoordinator(
            launcher: launcher,
            preferencesStore: InMemoryLifecyclePreferencesStore(),
            browserOpener: { _ in }
        )
        _coordinator = State(initialValue: lifecycle)
        if let launched = try? launcher.launchIfAvailable() {
            _model = State(initialValue: HarnessAppModel(
                client: launched.client,
                isLiveDaemon: true,
                daemonPort: launched.port,
                daemonLauncher: launcher
            ))
        } else {
            _model = State(initialValue: HarnessAppModel(
                client: HarnessAppModel.makeDefaultSeedClient(),
                isLiveDaemon: false,
                daemonPort: nil,
                daemonLauncher: launcher
            ))
        }
        #else
        let launcher = LocalDaemonLauncher()
        self.daemonLauncher = launcher
        let lifecycle = AppLifecycleCoordinator(
            launcher: launcher,
            preferencesStore: UserDefaultsLifecyclePreferencesStore(),
            browserOpener: { url in
                NSWorkspace.shared.open(url)
            }
        )
        _coordinator = State(initialValue: lifecycle)
        _model = State(initialValue: HarnessAppModel(
            client: MockRuntimeClient(),
            isLiveDaemon: false,
            daemonPort: nil,
            daemonLauncher: launcher
        ))
        #endif
    }

    var body: some Scene {
        #if ABYA_PAIRING_PREVIEW
        Window("abya · Wi-Fi Preview", id: "preview") {
            PairingPreviewView(model: model)
                .task { await model.loadSnapshot() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    daemonLauncher.terminate()
                }
        }
        .defaultSize(width: 640, height: 760)
        #else
        WindowGroup("Personal Agent Harness") {
            AppLifecycleRootView(coordinator: coordinator, appModel: model)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    // RT-01: Closing the macOS app stops only the UI SSE client stream.
                    // The independent Rust background daemon continues running and will be
                    // reconnected automatically via daemon.json when the app reopens.
                    model.stopEventStream()
                }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1240, height: 780)
        #endif
    }
}
