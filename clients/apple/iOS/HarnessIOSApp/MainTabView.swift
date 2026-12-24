import HarnessIOSCore
import SwiftUI

struct MainTabView: View {
    @Bindable var viewModel: IOSCompanionViewModel

    var body: some View {
        TabView(selection: $viewModel.selectedTab) {
            CommandTabView(viewModel: viewModel)
                .tabItem {
                    Label("Command", systemImage: "bubble.left.and.bubble.right")
                }
                .tag(IOSAppTab.command)

            NavigationStack {
                ExecutionsListView(viewModel: viewModel)
            }
            .tabItem { Label("Activity", systemImage: "clock.arrow.circlepath") }
            .badge(viewModel.pendingActionableApprovals.count)
            .tag(IOSAppTab.activity)

            StudioTabView(viewModel: viewModel)
                .tabItem {
                    Label("Agents", systemImage: "person.3")
                }
                .tag(IOSAppTab.studio)

            SystemTabView(viewModel: viewModel)
                .tabItem {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                .tag(IOSAppTab.system)
        }
    }
}

struct SimulationModeBanner: View {
    let mode: IOSRuntimeMode?
    let isEmergencyStopped: Bool

    private var isRemoteConnected: Bool {
        if case .remoteConnected = mode { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isEmergencyStopped ? "exclamationmark.octagon.fill" : (isRemoteConnected ? "iphone.radiowaves.left.and.right" : "cpu"))
                .foregroundStyle(isEmergencyStopped ? .red : (isRemoteConnected ? .green : .secondary))
            Text(bannerText)
                .font(.caption.weight(.medium))
                .foregroundStyle(isEmergencyStopped ? .red : (isRemoteConnected ? .primary : .secondary))
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isRemoteConnected && !isEmergencyStopped ? Color.green.opacity(0.12) : Color.secondary.opacity(0.1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(bannerText)
    }

    private var bannerText: String {
        if isEmergencyStopped {
            return "Emergency Stop Active · New executions paused"
        }
        if case .remoteConnected(let host, _) = mode {
            return host.isEmpty ? "Live MacBook Companion" : "Live MacBook · \(host)"
        }
        return "Simulated Development Mode · Deterministic Fixtures"
    }
}
