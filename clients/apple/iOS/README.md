# abya (`abyaAgent`) — Native iOS Companion (`IOS-01B`)

Native Swift 6 / SwiftUI iPhone companion for **abya** (`abyaAgent`), built directly on top of the shared `HarnessContracts`, `HarnessClient`, and `HarnessIOSCore` SwiftPM modules with zero external third-party packages.

## Architecture & Current Boundaries

- **Single operational authority:** The independent Rust runtime remains authoritative. This iOS app never embeds or launches the Rust daemon and never connects to `127.0.0.1`.
- **Current mode (Simulated Development):** Until the remote pairing and encrypted transport security gate passes review, this build runs against deterministic local fixtures (`SimulatedIOSRuntimeClient`) clearly labeled **Simulated Development Mode** throughout the UI.
- **Zero live provider credentials on iOS:** No OpenAI API keys, ChatGPT OAuth tokens, or provider credentials are stored on the iPhone.
- **Provisional UI:** Native iOS SwiftUI layout supporting Dynamic Type, VoiceOver, Light/Dark appearance, Reduced Motion, and safe-area/keyboard handling; final visual branding remains under Product Owner control.

## Project Structure

- `abyaAgentIOS.xcodeproj` — Native iOS application & unit test project linking local Swift package `..` (`clients/apple`).
- `Config/Base.xcconfig`, `Development.xcconfig`, `Distribution.xcconfig` — Build configurations with `CODE_SIGN_STYLE = Automatic`, empty `DEVELOPMENT_TEAM`, zero global ATS exceptions, and zero paid-membership capabilities.
- `HarnessIOSCore/` — Platform-independent iOS state, lifecycle coordinator, preferences store, redactor, and deterministic simulated streaming client.
- `HarnessIOSApp/` — Native iOS SwiftUI entry point and Command, Activity, Agents and Settings views.
- `HarnessIOSAppTests/` — Native iOS XCTest target.

## Targeted checks

From this directory with Xcode selected, run the following commands.

```sh
(cd .. && swift test -q --filter HarnessIOSCoreTests)
xcodebuild -quiet -project abyaAgentIOS.xcodeproj -scheme abyaAgentIOS -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -quiet -project abyaAgentIOS.xcodeproj -scheme abyaAgentIOS -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Generic destinations compile only. For XCTest select an installed iOS 18+ simulator or a signed, paired, unlocked iPhone and run Product → Test. Keep local signing settings in ignored Config/Local.xcconfig. In simulated mode start two chats, switch during a response, cancel one and check Activity. Enable the approval checkpoint in Message Options and decide in Activity. No inference should occur until Send. History, drafts and receipts belong to this fixture process only. Search covers active titles and latest previews.

## Physical iPhone Installation (Free Xcode Personal Team)

No paid Apple Developer membership or TestFlight is required.

1. **Open the project in Xcode:**
   Open `clients/apple/iOS/abyaAgentIOS.xcodeproj` in Xcode.
2. **Select your Personal Team:**
   - Select the `abyaAgentIOS` project in the Navigator -> `abyaAgentIOS` target -> **Signing & Capabilities**.
   - Ensure **Automatically manage signing** is checked and select your **Personal Team** under **Team**.
   - *(Optional)* If Xcode reports the default Bundle Identifier (`local.abya.abyaAgent.ios`) is already registered to another team, either append a personal suffix in Signing & Capabilities or create an untracked `clients/apple/iOS/Config/Local.xcconfig` file containing:
     ```xcconfig
     PRODUCT_BUNDLE_IDENTIFIER = local.abya.abyaAgent.ios.<your-suffix>
     ```
     (`Local.xcconfig` is `.gitignore`d so personal signing identifiers are never committed.)
3. **Pair your iPhone with your Mac:**
   Connect your iPhone via USB (or previously paired Wi-Fi) and tap **Trust This Computer** on the iPhone if prompted.
4. **Enable Developer Mode on iPhone:**
   On the iPhone, open **Settings -> Privacy & Security -> Developer Mode**, enable it, and restart the device if prompted.
5. **Select your physical iPhone as the build destination:**
   In Xcode's top toolbar, select the `abyaAgentIOS` scheme and choose your connected iPhone as the run destination.
6. **Build and install (`Command + R`):**
   - Press `Command + R` in Xcode.
   - On first install with a Personal Team, iOS will prompt you to trust your developer certificate: open **Settings -> General -> VPN & Device Management**, select your Apple ID developer app entry, and tap **Trust**.
7. **Weekly 7-day renewal:**
   Free Personal Team provisioning profiles expire after 7 days. Before expiry (or if the app refuses to launch after 7 days), reconnect the iPhone and press `Command + R` in Xcode to refresh the signature.
8. **Updating in place without losing local preferences:**
   Do **not** delete the app from the iPhone before rebuilding. Running `Command + R` with the same Bundle Identifier and Personal Team updates the app in place while preserving `UserDefaults` preferences (setup completion, selected tab, selected agent/conversation).

## Daily-Use Dogfooding Workflow

- **Version & build visibility:** Open **Settings -> Settings, Diagnostics & Feedback** to inspect the exact app version, build number, bundle ID, contract version, and lifecycle state.
- **Reporting usability issues:** Enter a short note in **Settings, Diagnostics & Feedback** and tap **Copy Redacted Report** or **Share Redacted Report**. Diagnostics are automatically redacted to strip secret patterns and personal paths.

### Private Wi-Fi trial

Build with `scripts/build-pairing-preview.sh /absolute/new/Preview.app` on a Mac with the development toolchain and cached dependencies. The preview uses a distinct bundle, a new temporary database on each launch, a bundled runtime, an in-memory credential store and disabled OpenAI routes. Quit the preview when done. Temporary synthetic files can remain until system cleanup.

1. Keep both devices on the same private IPv4 Wi-Fi network. Select **Sample park walk** on the Mac and choose **Create pairing code**.
2. In abya open **Pair with your Mac** and tap **Scan Mac code**. Allow camera and local network access. If the permission prompt interrupts pairing, create a fresh code. Scan the trusted Mac screen directly within two minutes.
3. Compare both six-digit codes before approving on the Mac. Expect two messages and a preference for walks under 30 minutes. Test **Send updated snapshot** and verify that leaving the phone view clears the display.
4. Keep the Mac view active. Test disconnect on lock, sleep and Wi-Fi loss. Sessions expire after ten minutes. Pair again to reconnect.

The phone holds a read-only snapshot in memory. No persistent device trust, automatic replication, inference or phone edits are enabled.
