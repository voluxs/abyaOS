import HarnessIOSCore
import SwiftUI

struct RootContainerView: View {
    @Bindable var viewModel: IOSCompanionViewModel

    var body: some View {
        Group {
            switch viewModel.lifecycle.state {
            case .launching, .connecting:
                VStack(spacing: 16) {
                    ProgressView()
                        .controlSize(.large)
                    Text("Starting abya…")
                        .font(.headline)
                    Text("Connecting to runtime state (zero idle inference).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("ios.lifecycle.loading")

            case .firstTimeSetup:
                FirstTimeSetupView(viewModel: viewModel)

            case .unpaired, .disconnected, .reconnecting, .versionIncompatible, .unauthorized, .revoked:
                LifecycleRecoveryView(viewModel: viewModel)

            case .ready:
                MainTabView(viewModel: viewModel)
            }
        }
    }
}

struct FirstTimeSetupView: View {
    @Bindable var viewModel: IOSCompanionViewModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("abya")
                            .font(.largeTitle.bold())
                        Text("Your personal agents")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    NavigationLink {
                        MacReaderView(viewModel: viewModel)
                    } label: {
                        Label("Pair with your Mac", systemImage: "desktopcomputer")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    Text("View a conversation and saved memories over private Wi-Fi, or explore simulated agents separately.")
                        .foregroundStyle(.secondary)

                    VStack(spacing: 12) {
                        Button {
                            Task {
                                await viewModel.completeSetupAndLoad(mode: .simulatedDevelopment)
                            }
                        } label: {
                            Text("Explore simulated agents")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("ios.setup.continueSimulated")

                    }

                    Text(viewModel.appInfo.versionSummary)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding()
            }
            .navigationTitle("Welcome")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct LifecycleRecoveryView: View {
    @Bindable var viewModel: IOSCompanionViewModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                ContentUnavailableView {
                    Label(titleText, systemImage: iconName)
                } description: {
                    Text(descriptionText)
                } actions: {
                    VStack(spacing: 12) {
                        if canReconnect {
                            Button {
                                Task { await viewModel.reconnectAndRefresh() }
                            } label: {
                                Text("Reconnect")
                                    .frame(minWidth: 200, minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        Button {
                            Task { await viewModel.switchToSimulatedDevelopment() }
                        } label: {
                            Text("Use Simulated Development Mode")
                                .frame(minWidth: 200, minHeight: 44)
                        }
                        .buttonStyle(.bordered)

                        Button(role: .destructive) {
                            viewModel.resetSetup()
                        } label: {
                            Text("Reset Setup")
                                .frame(minWidth: 200, minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                    }
                }

                if let note = viewModel.lifecycle.lastStatusNote {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
            }
            .padding()
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var titleText: String {
        switch viewModel.lifecycle.state {
        case .unpaired: return "Device Not Paired"
        case .disconnected: return "Runtime Disconnected"
        case .reconnecting(let attempt, _): return "Reconnecting (\(attempt))…"
        case .versionIncompatible: return "Incompatible Runtime"
        case .unauthorized: return "Authorization Required"
        case .revoked: return "Device Access Revoked"
        default: return "Unavailable"
        }
    }

    private var iconName: String {
        switch viewModel.lifecycle.state {
        case .unpaired: return "iphone.and.arrow.forward"
        case .disconnected, .reconnecting: return "wifi.slash"
        case .versionIncompatible: return "exclamationmark.triangle"
        case .unauthorized: return "lock.shield"
        case .revoked: return "hand.raised.slash"
        default: return "questionmark.circle"
        }
    }

    private var descriptionText: String {
        switch viewModel.lifecycle.state {
        case .unpaired:
            return "Remote Mac pairing is not yet enabled in this development build. Continue in Simulated Development Mode to evaluate the iOS experience."
        case .disconnected(let reason, let hadActive):
            if hadActive {
                return "\(reason)\n\nAny active execution on the host is not automatically cancelled, and unsent messages are not automatically resubmitted."
            }
            return reason
        case .reconnecting(_, let reason):
            return reason
        case .versionIncompatible(let rt, let actual, let required):
            return "Runtime \(rt) reports contract \(actual), but this app requires \(required)."
        case .unauthorized(let reason):
            return reason
        case .revoked(let reason):
            return reason
        default:
            return "Unable to reach runtime."
        }
    }

    private var canReconnect: Bool {
        switch viewModel.lifecycle.state {
        case .disconnected, .reconnecting, .unauthorized:
            return true
        default:
            return false
        }
    }
}
