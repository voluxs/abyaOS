import HarnessClient
import SwiftUI

/// Reusable provider authentication & verification flow view shared across Onboarding,
/// Reconnection, and Settings so there is only one authentication experience.
public struct ProviderAuthProgressView: View {
    @Bindable var coordinator: AppLifecycleCoordinator
    let providerId: String
    let inOnboarding: Bool
    var onDismissSheet: (() -> Void)?

    public init(
        coordinator: AppLifecycleCoordinator,
        providerId: String = "openai_siwc",
        inOnboarding: Bool,
        onDismissSheet: (() -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.providerId = providerId
        self.inOnboarding = inOnboarding
        self.onDismissSheet = onDismissSheet
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Sign in with ChatGPT")
                    .font(.title.weight(.semibold))

                switch coordinator.authFlowState {
                case .idle:
                    Text("Launch the official OpenAI browser authorization flow. Credentials are stored exclusively in the macOS Keychain by the local Rust runtime.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 12) {
                        Button("Continue with ChatGPT") {
                            Task {
                                await coordinator.startProviderSignIn(providerId: providerId, inOnboarding: inOnboarding)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)

                        secondaryBackOrCloseButton
                    }

                case .starting:
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Starting local OAuth 2.0 + PKCE authorization flow…")
                            .font(.callout)
                    }

                case .waitingForBrowser(let authorizeURL, let expiresInSecs):
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Waiting for browser authorization…")
                                .font(.headline)
                        }
                        Text("Complete Sign in with ChatGPT in your default browser. This window will update automatically once the local runtime receives the callback (timeout: \(expiresInSecs)s).")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        Text(authorizeURL.absoluteString)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)

                        HStack(spacing: 12) {
                            Button("Cancel Authorization", role: .destructive) {
                                Task {
                                    await coordinator.cancelProviderSignIn(providerId: providerId, inOnboarding: inOnboarding)
                                }
                            }
                            .buttonStyle(.bordered)
                            .keyboardShortcut(.cancelAction)
                        }
                    }

                case .verifyingEligibility:
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Verifying inference eligibility…")
                                .font(.headline)
                        }
                        Text("Browser sign-in completed. The local runtime is checking available models to verify eligibility. Zero inference requests are sent.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                case .connectedVerified(let modelCount):
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Connected & Verified", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .foregroundStyle(.green)
                        Text("OpenAI (Sign in with ChatGPT) is authorized and verified with \(modelCount) available model(s). Credentials are stored in macOS Keychain.")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            if inOnboarding {
                                Button("Continue to Workspace Setup") {
                                    coordinator.proceedFromProviderAuthToWorkspace()
                                }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.defaultAction)
                            } else {
                                Button("Done") {
                                    onDismissSheet?()
                                }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.defaultAction)
                            }
                        }
                    }

                case .authenticatedUnverified(let reason):
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Signed In — Inference Eligibility Not Yet Verified", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(.orange)
                        Text(reason)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text("A browser login alone does not confirm live inference eligibility. Retry verification or continue in local mode.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            Button("Retry Verification") {
                                Task {
                                    await coordinator.verifyProviderEligibility(providerId: providerId, inOnboarding: inOnboarding)
                                }
                            }
                            .buttonStyle(.borderedProminent)

                            if inOnboarding {
                                Button("Continue Locally") {
                                    coordinator.selectLocalOnlyInProviderSelection()
                                }
                                .buttonStyle(.bordered)
                            } else {
                                secondaryBackOrCloseButton
                            }
                        }
                    }

                case .cancelled:
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Authorization Cancelled", systemImage: "xmark.circle")
                            .font(.headline)
                        Text("No credentials were stored and the provider remains disconnected.")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            Button("Try Again") {
                                Task {
                                    await coordinator.startProviderSignIn(providerId: providerId, inOnboarding: inOnboarding)
                                }
                            }
                            .buttonStyle(.borderedProminent)

                            secondaryBackOrCloseButton
                        }
                    }

                case .failed(let reason, let isVaultError):
                    VStack(alignment: .leading, spacing: 10) {
                        Label(
                            isVaultError ? "Credential Vault Unavailable" : "Authorization Failed",
                            systemImage: "exclamationmark.octagon.fill"
                        )
                        .font(.headline)
                        .foregroundStyle(.red)

                        Text(reason)
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        if isVaultError {
                            Text("Ensure your macOS login Keychain is unlocked and accessible, then retry.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 12) {
                            Button("Retry Sign In") {
                                Task {
                                    await coordinator.startProviderSignIn(providerId: providerId, inOnboarding: inOnboarding)
                                }
                            }
                            .buttonStyle(.borderedProminent)

                            if inOnboarding {
                                Button("Continue Locally") {
                                    coordinator.selectLocalOnlyInProviderSelection()
                                }
                                .buttonStyle(.bordered)
                            }

                            secondaryBackOrCloseButton
                        }
                    }
                }
            }
            .padding(32)
            .frame(maxWidth: 620, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var secondaryBackOrCloseButton: some View {
        if inOnboarding {
            Button("Back") {
                coordinator.goBackToProviderSelection()
            }
            .buttonStyle(.bordered)
        } else if let onDismissSheet {
            Button("Close") {
                onDismissSheet()
            }
            .buttonStyle(.bordered)
        }
    }
}
