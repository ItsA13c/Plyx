import SwiftUI

private enum SetupStep: Int, CaseIterable, Identifiable {
    case accent = 0
    case input = 1
    case gfn = 2
    case moonlight = 3
    case artwork = 4

    var id: Int { rawValue }

    var railTitle: String {
        switch self {
        case .accent: return "Accent"
        case .input: return "Controller"
        case .gfn: return "GeForce NOW"
        case .moonlight: return "Moonlight"
        case .artwork: return "Artwork"
        }
    }

    var icon: String {
        switch self {
        case .accent: return "paintbrush"
        case .input: return "gamecontroller"
        case .gfn: return "cloud"
        case .moonlight: return "desktopcomputer"
        case .artwork: return "photo"
        }
    }

    var headline: String {
        switch self {
        case .accent: return "Choose an Accent"
        case .input: return "Controller & Gyro"
        case .gfn: return "GeForce NOW"
        case .moonlight: return "Moonlight PC"
        case .artwork: return "SteamGridDB Artwork"
        }
    }
}

/// Calm, matte dark-gray setup flow with full gamepad navigation:
/// LB/RB or Up/Down switch steps, Left/Right pick accent or step actions, A confirms/advances, B goes back, Y skips.
struct OnboardingWizardView: View {
    @Bindable var store: AppStore
    @State private var currentStep: SetupStep = .accent
    @State private var moonlightAddress: String = ""
    @State private var gfnButtonIndex: Int = 0 // 0 = Sign In, 1 = Browse Catalog, 2 = Continue
    @State private var moonlightButtonIndex: Int = 0 // 0 = Open Pairing, 1 = Continue

    private var showFocusRing: Bool {
        store.inputManager.isControllerNavigating
    }

    private var isOnboardingNavActive: Bool {
        !store.showSettingsSheet && !store.showGFNSignInSheet && !store.showGFNCatalogSheet
    }

    var body: some View {
        let margins = LandscapeMargins.forOrientation(store.inputManager.currentOrientation)

        HStack(spacing: 0) {
            // Left Matte Gray Step Sidebar
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Plyx")
                        .font(ConsoleType.display(22, weight: .bold))
                        .foregroundStyle(Color.matteInk)
                    Text("Setup")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.matteMuted)
                }
                .padding(.leading, margins.leading)
                .padding(.top, 18)
                .padding(.bottom, 18)

                VStack(spacing: 4) {
                    ForEach(SetupStep.allCases) { step in
                        let isActive = step == currentStep
                        Button {
                            currentStep = step
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: step.icon)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(isActive ? store.accentColor : Color.matteMuted)
                                    .frame(width: 18)
                                Text(step.railTitle)
                                    .font(.subheadline.weight(isActive ? .semibold : .regular))
                                    .foregroundStyle(isActive ? Color.matteInk : Color.matteMuted)
                                Spacer()
                                if isActive {
                                    Circle()
                                        .fill(store.accentColor)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                isActive ? Color.deckElevated : Color.clear,
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, margins.leading - 12)
                .padding(.trailing, 14)

                Spacer()

                Button("Skip Setup") {
                    completeOnboarding()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.matteMuted)
                .padding(.leading, margins.leading)
                .padding(.bottom, max(16, margins.bottom + 4))
                .buttonStyle(.plain)
            }
            .frame(width: 204 + margins.leading)
            .background(Color.deckSurface)

            // Right Matte Charcoal Canvas + Footer
            VStack(alignment: .leading, spacing: 0) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Step \(currentStep.rawValue + 1) of \(SetupStep.allCases.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(store.accentColor)

                        Text(currentStep.headline)
                            .font(ConsoleType.display(26, weight: .bold))
                            .foregroundStyle(Color.matteInk)

                        stepBody
                    }
                    .padding(.leading, 28)
                    .padding(.trailing, margins.trailing)
                    .padding(.top, 22)
                    .padding(.bottom, 16)
                }

                Spacer(minLength: 0)

                HStack(spacing: 12) {
                    if let prev = SetupStep(rawValue: currentStep.rawValue - 1) {
                        Button("Back") {
                            currentStep = prev
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.matteInk)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.deckSurface, in: Capsule())
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Button("Skip") {
                        advanceStep()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.matteMuted)
                    .buttonStyle(.plain)

                    let continueFocused = showFocusRing && (
                        currentStep == .accent ||
                        currentStep == .input ||
                        currentStep == .artwork ||
                        (currentStep == .gfn && gfnButtonIndex == 2) ||
                        (currentStep == .moonlight && moonlightButtonIndex == 1)
                    )
                    Button(currentStep == .artwork ? "Open Home" : "Continue") {
                        advanceStep()
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(store.accentColorChoice.onAccentForeground)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(store.accentColor, in: Capsule())
                    .controllerCapsuleFocusRing(continueFocused, accent: .white)
                    .buttonStyle(.plain)
                }
                .padding(.leading, 28)
                .padding(.trailing, margins.trailing)
                .padding(.vertical, 14)
                .padding(.bottom, max(0, margins.bottom - 2))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.deckBlack)
        }
        .background(Color.deckBlack.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        .onControllerNav(store.inputManager, isActive: isOnboardingNavActive) { event in
            handleNav(event)
        }
    }

    private func handleNav(_ event: ControllerNavEvent) -> Bool {
        switch event {
        case .filterPrev, .up:
            if let prev = SetupStep(rawValue: currentStep.rawValue - 1) {
                currentStep = prev
            }
            return true
        case .filterNext, .down:
            if let next = SetupStep(rawValue: currentStep.rawValue + 1) {
                currentStep = next
            }
            return true
        case .left:
            switch currentStep {
            case .accent:
                let all = AppAccentColor.allCases
                if let idx = all.firstIndex(of: store.accentColorChoice) {
                    store.accentColorChoice = all[(idx - 1 + all.count) % all.count]
                }
            case .gfn:
                gfnButtonIndex = (gfnButtonIndex - 1 + 3) % 3
            case .moonlight:
                moonlightButtonIndex = (moonlightButtonIndex - 1 + 2) % 2
            default:
                break
            }
            return true
        case .right:
            switch currentStep {
            case .accent:
                let all = AppAccentColor.allCases
                if let idx = all.firstIndex(of: store.accentColorChoice) {
                    store.accentColorChoice = all[(idx + 1) % all.count]
                }
            case .gfn:
                gfnButtonIndex = (gfnButtonIndex + 1) % 3
            case .moonlight:
                moonlightButtonIndex = (moonlightButtonIndex + 1) % 2
            default:
                break
            }
            return true
        case .confirm:
            switch currentStep {
            case .gfn:
                if gfnButtonIndex == 0 {
                    store.showGFNSignInSheet = true
                } else if gfnButtonIndex == 1 {
                    store.showGFNCatalogSheet = true
                } else {
                    advanceStep()
                }
            case .moonlight:
                if moonlightButtonIndex == 0 {
                    store.showSettingsSheet = true
                } else {
                    advanceStep()
                }
            default:
                advanceStep()
            }
            return true
        case .back:
            if let prev = SetupStep(rawValue: currentStep.rawValue - 1) {
                currentStep = prev
            }
            return true
        case .secondaryAction:
            advanceStep()
            return true
        case .menu:
            completeOnboarding()
            return true
        case .tertiaryAction:
            return true
        }
    }

    @ViewBuilder
    private var stepBody: some View {
        switch currentStep {
        case .accent:
            Text("Used in small touches for active indicators, focus rings, and toggles. You can change it anytime in Settings.")
                .font(.caption)
                .foregroundStyle(Color.matteMuted)

            HStack(spacing: 10) {
                ForEach(AppAccentColor.allCases) { option in
                    let selected = store.accentColorChoice == option
                    Button {
                        store.accentColorChoice = option
                    } label: {
                        VStack(spacing: 8) {
                            Circle()
                                .fill(option.color)
                                .frame(width: 30, height: 30)
                                .overlay {
                                    if selected {
                                        Circle()
                                            .strokeBorder(Color.matteInk, lineWidth: 2)
                                            .padding(-4)
                                    }
                                }
                            Text(option.name)
                                .font(.caption.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Color.matteInk : Color.matteMuted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            selected ? Color.deckElevated : Color.deckSurface,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .controllerFocusRing(showFocusRing && selected, accent: option.color, cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                }
            }

        case .input:
            Text("Connect your USB-C or Bluetooth controller. Plyx blends hardware sticks and triggers with the iPhone IMU at 120 Hz.")
                .font(.caption)
                .foregroundStyle(Color.matteMuted)

            VStack(spacing: 10) {
                hardwareReadoutRow(
                    label: "Controller",
                    value: store.inputManager.connectedControllerName ?? "None detected (connect anytime)",
                    active: store.inputManager.isControllerConnected
                )
                hardwareReadoutRow(
                    label: "IMU Gyro",
                    value: store.inputManager.isMotionActive ? "CoreMotion 120 Hz · Player Space" : "Requires physical iPhone",
                    active: store.inputManager.isMotionActive
                )
            }
            .padding(14)
            .background(Color.deckSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        case .gfn:
            Text("Sign in once to share WebKit cookies and pull your GFN library, or pin games directly from NVIDIA's live catalog.")
                .font(.caption)
                .foregroundStyle(Color.matteMuted)

            HStack(spacing: 10) {
                Button {
                    store.showGFNSignInSheet = true
                } label: {
                    Text("Sign In to GeForce NOW")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color(hex: "#121510"))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.gfnGreen, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(showFocusRing && gfnButtonIndex == 0 ? Color.white : Color.clear, lineWidth: 2.5)
                        )
                }
                .buttonStyle(.plain)

                Button {
                    store.showGFNCatalogSheet = true
                } label: {
                    Text("Browse Catalog")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.matteInk)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .controllerFocusRing(showFocusRing && gfnButtonIndex == 1, accent: store.accentColor, cornerRadius: 11)
                }
                .buttonStyle(.plain)

                if store.syncedGFNCount > 0 {
                    Text("\(store.syncedGFNCount) synced")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(store.accentColor)
                }
            }

        case .moonlight:
            Text("Discovers Sunshine and Apollo hosts on LAN via mDNS, or connects over Tailscale with a 4-digit PIN.")
                .font(.caption)
                .foregroundStyle(Color.matteMuted)

            HStack(spacing: 8) {
                TextField("100.x.y.z or LAN IP", text: $moonlightAddress)
                    .textFieldStyle(.plain)
                    .font(ConsoleType.mono(12))
                    .foregroundStyle(Color.matteInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.deckSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                Button("Open Pairing") {
                    store.showSettingsSheet = true
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.matteInk)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .controllerFocusRing(showFocusRing && moonlightButtonIndex == 0, accent: store.accentColor, cornerRadius: 11)
                .buttonStyle(.plain)
            }

            if !store.pairedMoonlightHosts.isEmpty {
                Text("Paired: \(store.pairedMoonlightHosts.map(\.name).joined(separator: ", ")) (\(store.syncedMoonlightCount) apps)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(store.accentColor)
            }

        case .artwork:
            Text("Optional. Without a SteamGridDB key, non-Moonlight covers stay clean matte gray. You can add this later in Settings.")
                .font(.caption)
                .foregroundStyle(Color.matteMuted)

            SecureField("Paste SteamGridDB API v2 Bearer Token", text: $store.steamGridDBAPIKey)
                .textFieldStyle(.plain)
                .font(ConsoleType.mono(12))
                .foregroundStyle(Color.matteInk)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(Color.deckSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
    }

    private func hardwareReadoutRow(label: String, value: String, active: Bool) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(active ? store.accentColor : Color.matteMuted.opacity(0.4))
                .frame(width: 8, height: 8)
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.matteMuted)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.matteInk)
                .lineLimit(1)
            Spacer()
        }
    }

    private func advanceStep() {
        if let next = SetupStep(rawValue: currentStep.rawValue + 1) {
            currentStep = next
        } else {
            completeOnboarding()
        }
    }

    private func completeOnboarding() {
        store.hasCompletedOnboarding = true
        store.activeScreen = .home
        Task { await store.enrichLibrary(forceRefresh: !store.steamGridDBAPIKey.isEmpty) }
    }
}
