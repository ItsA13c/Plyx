# Plyx — Technical Specification & Architecture

> **Status:** Locked v1 Spec (Ready for Phase 1 Implementation)
> **Platform:** iOS 17.0+ / iOS 18.0+ (iPhone Primary, Landscape-First Handheld Console)
> **Distribution:** Personal Sideload / TestFlight First
> **Original Handoff:** [unified_ios_cloud_local_streaming_client_handoff.md](./unified_ios_cloud_local_streaming_client_handoff.md)

---

## 1. Product Vision & Scope

**Plyx** is a native iOS handheld game launcher and streaming client that unifies **GeForce NOW (WebRTC)** and **Moonlight / Sunshine (Native PC Streaming)** into a single console-grade interface powered by a shared **Unified Input & Gyroscope Engine**.

### Core Problems Solved
1. **Telescopic Controller Limitations:** Controllers like the GameSir X5 Lite Xbox Edition have Hall Effect analog triggers but no built-in gyroscope or rear paddles, and iOS prohibits background input remapping. Plyx fuses physical `GCController` inputs with the iPhone's `CoreMotion` IMU natively inside the active streaming app.
2. **Unified Console Launcher:** Merges games from GeForce NOW and Moonlight/Sunshine into one deduplicated, controller-navigable Console Shelf UI enriched with Steam metadata and SteamGridDB artwork, offering direct backend launch choices on every Game Detail Card.
3. **Universal Gyro Aiming:** Supports **Gyro-to-Right-Stick** as the universal default on *both* GeForce NOW and Moonlight (so every controller game works without native gyro or mixed KBM support), while also offering **Native DS4 Motion** (Moonlight) and **Gyro-to-Mouse / Pointer Lock** (Moonlight + GeForce NOW) as per-profile upgrades.

### Explicit v1 Scope Boundaries
* **In Scope (v1):**
  * iPhone-primary landscape-first Console Shelf launcher (full `GCController` navigation + touch).
  * Unified Input & Gyro Engine (`PlyxInputEngine`) with Player Space / Local Space, two-stage analog trigger gating, full signal shaping, and Taptic Engine detents.
  * GeForce NOW `WKWebView` wrapper (`PlyxGFN`) with hybrid library sync, Gamepad API override, and Pointer Lock / mouse injection.
  * Embedded Moonlight/Sunshine client (`PlyxMoonlight`) built on `moonlight-common-c` with GameStream TLS/PIN pairing, `/applist` + `/appasset`, VideoToolbox H.264/HEVC (up to 120fps, HDR10/EDR, custom iPhone native resolutions), AudioToolbox/Opus, and rumble forwarding.
  * Metadata & artwork pipeline (`PlyxMetadata`) using Steam Store APIs (`Decky-Metadata` pattern) + SteamGridDB API v2 (optional API key).
  * JSON-backed per-game input profiles (`PlyxProfiles`) with Global Default inheritance, starter presets, and import/export.
  * 4-step skippable onboarding wizard and slide-over in-stream tuning HUD.
* **Explicitly Deferred (Post-v1):**
  * Launching native iOS / Apple Arcade games (via URL schemes / Shortcuts). *Architecture Note:* The launcher data model keeps an extensible `GameSource` enum so `.nativeIOS` can be added without refactoring.
  * AV1 hardware decoding and 5.1/7.1 surround audio in Moonlight.
  * iPad-specific adaptive layouts and App Store review compliance.

---

## 2. Project Structure & Build System

Managed via **XcodeGen** (`project.yml`) with modular local **Swift Packages** so all core math, state machines, profile schemas, and metadata parsers are unit-testable on macOS with `swift test`.

```text
Plyx/
├── project.yml                      # XcodeGen definition (iOS 17+ App target)
├── SPEC.md                          # This specification
├── Packages/
│   ├── PlyxInputEngine/            # Pure Swift core math & state machines (macOS + iOS testable)
│   │   ├── Sources/PlyxInputEngine/
│   │   │   ├── Types/               # RawControllerSnapshot, IMUSample, ProcessedInputState
│   │   │   ├── CoordinateSpace/     # PlayerSpaceMapper, LocalSpaceMapper, OrientationResolver
│   │   │   ├── Triggers/            # TwoStageTriggerProcessor (soft/full thresholds, suppression)
│   │   │   ├── Activation/          # GyroActivationGate (SoftPull, Hold, Toggle, Ratchet)
│   │   │   ├── Shaping/             # AntiDeadzone, ResponseCurve, SteadyAimFilter, AutoCalibrator
│   │   │   └── Translators/         # RightStickMixer, MouseDeltaTranslator, DS4MotionPacker
│   │   └── Tests/PlyxInputEngineTests/
│   ├── PlyxProfiles/               # Codable JSON profile models, inheritance, presets, I/O
│   ├── PlyxMetadata/               # UnifiedGame deduplicator, Steam Store client, SteamGridDB v2
│   ├── PlyxGFN/                    # WKWebView wrapper, WKUserScript bridges, hybrid library sync
│   └── PlyxMoonlight/              # C/Obj-C++ moonlight-common-c, TLS/PIN pairing, VT/Opus
└── App/                             # Thin SwiftUI iOS App Target
    ├── PlyxApp.swift
    ├── Navigation/                  # ControllerFocusEngine (GCController D-pad/Stick/A/B/LB/RB)
    ├── Onboarding/                  # 4-step skippable setup wizard
    ├── Launcher/                    # Console Shelf Home, Game Detail Card, Settings
    ├── Sandbox/                     # Phase 1 Live Input & Gyro Diagnostic Visualizer
    └── StreamHUD/                   # Slide-over tuning drawer + FPS/ping mini stats bar
```

---

## 3. Module Specifications

### 3.1 Module A: Unified Input & Gyro Engine (`PlyxInputEngine`)

#### Hardware Capture Layer (iOS App Adapter → Pure Swift Engine)
* **Controller (`GameController`):** Polls/observes `GCExtendedGamepad` at display refresh rate (`CADisplayLink`, 60Hz–120Hz) or dedicated input tick. Captures all buttons, thumbsticks, and Hall Effect analog triggers (`0.0 ... 1.0`).
* **Motion (`CoreMotion`):** `CMMotionManager` running `startDeviceMotionUpdates(using: .xArbitraryZVertical)` at `1.0 / 120.0` (automatic fallback to device max rate / 60Hz) on a dedicated high-priority `OperationQueue`. Reads `rotationRate` (rad/s) and `gravity` (normalized 3D vector).
* **Orientation Resolver:** Auto-detects `landscapeLeft` vs `landscapeRight` (supporting USB-C ports on either left or right side of telescopic controllers like the GameSir X5 Lite) and transforms IMU axes consistently.

#### Gyro Coordinate Spaces (Per-Profile Selectable)
1. **Player Space (Default):** Projects 3D `rotationRate` onto the gravity-aligned world-up vector (`dot(rotationRate, -gravity)`) for horizontal yaw and the device's local pitch axis for vertical pitch. Eliminates roll/yaw confusion regardless of whether the phone is held upright or angled in the lap.
2. **Local Yaw:** Device-frame yaw + pitch.
3. **Local Roll:** Device-frame roll (steering-wheel style horizontal aim) + pitch.

#### Activation Gating & Two-Stage Analog Triggers
Supports **all 4 activation modes** per profile:
1. **Two-Stage Analog Trigger (LT or RT):**
   * Configurable `softPullThreshold` (default `0.15`) and `fullPullThreshold` (default `0.85`).
   * **Configurable Suppression Range:**
     * `suppressDuringSoftPull == true` (e.g., *DOOM Eternal* Weapon Mod on LT): Between `softPullThreshold` and `fullPullThreshold`, gyro is **active** while the forwarded trigger output is **suppressed to `0.0`**. Once trigger crosses `fullPullThreshold`, forwarded trigger jumps/ramps to `1.0` while gyro remains active.
     * `suppressDuringSoftPull == false` (Pass-Through ADS): Gyro activates at `softPullThreshold` while analog trigger values pass straight through normally.
   * **Haptic Detents (Optional):** Fires subtle `UIImpactFeedbackGenerator` / `CHHapticEngine` taps on the iPhone Taptic Engine when crossing the soft-pull and full-pull thresholds (with hysteresis to prevent chatter), simulating physical dual-stage trigger clicks.
2. **Hold Button:** Gyro active while a chosen button/bumper/trigger is held.
3. **Toggle Button:** Press once to toggle gyro active state on/off (with optional HUD indicator).
4. **Always-On + Ratchet Pause:** Gyro continuously active; holding the configured ratchet button pauses gyro output so the player can recenter their wrists.

#### Signal Shaping & Zero-Drift Calibration
* **Auto + Manual Calibration:**
  * Tracks short stillness windows (low angular velocity variance) to estimate residual zero-bias drift automatically.
  * Exposes an instant one-tap / controller-shortcut **Recalibrate** action in the in-stream HUD.
* **Steady-Aim Smoothing (Tightening):** Thresholded low-pass / speed-dependent filter that dampens hand tremor during micro-aiming without adding lag to fast flicks.
* **Gyro-to-Right-Stick Mixer (Universal Default on Both Backends):**
  * Converts shaped 2D gyro velocity `(gx, gy)` into stick deflection with configurable sensitivity (X/Y independent + invert flags), response curve exponent, and **anti-deadzone compensation** supporting both **Circular** and **Axial (Square)** deadzone geometries plus outer deadzone cap.
  * Mixes additively with physical right-stick input `(rx, ry)` and clamps safely to `[-1.0, 1.0]` (preserving radial magnitude so diagonal aiming isn't over-clamped).
* **Output Translators:**
  1. **`RightStick` (Default — GFN & Moonlight):** Outputs mixed right-stick `(x, y)` + gated trigger/button state.
  2. **`NativeDS4Motion` (Moonlight upgrade):** Packages calibrated gyro (deg/s) and accelerometer vectors for `LiSendControllerMotionEvent` against a Sunshine virtual DualShock 4.
  3. **`RelativeMouse` (Moonlight + GFN Pointer Lock upgrade):** Converts angular velocity into sub-pixel accumulated `(dx, dy)` mouse deltas.

---

### 3.2 Module B: GeForce NOW Backend (`PlyxGFN`)

#### Streaming Wrapper (`WKWebView`)
* **Target:** `https://play.geforcenow.com` using persistent `WKWebsiteDataStore.default()` so login cookies/session persist across launches.
* **User-Agent:** iOS Safari PWA-compatible User-Agent by default (unlocking native iOS GFN WebRTC streaming profiles), with an optional User-Agent override in Settings.
* **Direct Game Launching:** Loads `https://play.geforcenow.com/games?game-id=<uuid>&utm_source=plyx`. Includes a per-settings **"Auto-Click Play"** toggle (default off or configurable) so users can either confirm storefront or jump straight into launch.

#### `WKUserScript` Injection Bridge (`.atDocumentStart`)
1. **Gamepad API Override (Phase 2a):**
   * Overrides `navigator.getGamepads()` to return a spec-compliant virtual `Gamepad` (`mapping: "standard"`, 4 axes, 17 buttons, monotonic `timestamp`) populated from `PlyxInputEngine`'s mixed right-stick + gated triggers.
   * Dispatches synthetic `gamepadconnected` / `gamepaddisconnected` events when physical controllers connect.
   * Uses a low-allocation compact numeric array push (`window.__plyxUpdateGamepad(...)`) synchronized to `CADisplayLink` to avoid JSON serialization overhead and GC pauses.
2. **Pointer Lock & Mouse Injection (Phase 2b — Prioritized):**
   * Polyfills `Element.prototype.requestPointerLock`, `document.exitPointerLock`, `document.pointerLockElement`, and `pointerlockchange` events.
   * Dispatches synthetic `MouseEvent('mousemove', { movementX, movementY })` driven by `PlyxInputEngine`'s `RelativeMouse` translator for FPS games supporting mixed gamepad + mouse or gyro-to-mouse.

#### Hybrid GFN Library Sync
1. **Authenticated "My Library" Sync (Primary):** Reuses the signed-in `WKWebView` session to observe/query NVIDIA's `games.geforce.com/graphql` (`panels` / `MY_LIBRARY`) feed, automatically importing the user's synced GFN titles, storefront variants, and `game-id` UUIDs.
2. **Public Catalog Search & Pinning (Fallback + Discovery):** Fetches NVIDIA's public supported-game catalog (`gfnpc.json` / public GraphQL) so users can search and pin any GFN title manually even if NVIDIA alters an authenticated GraphQL schema.

---

### 3.3 Module C: Embedded Moonlight / Sunshine Client (`PlyxMoonlight`)

* **Core Engine:** Clean Swift / Obj-C++ module wrapping `moonlight-common-c` (no legacy `moonlight-ios` UIKit dependencies).
* **Host Discovery & Pairing:**
  * Automatic LAN discovery via Bonjour / mDNS (`_nvstream._tcp`).
  * Manual IP / hostname entry supporting Tailscale, ZeroTier, and remote WAN hosts.
  * Standard GameStream HTTPS TLS certificate generation, client pinning, and 4-digit PIN pairing against Sunshine / Apollo.
  * Fetches host game list via `/applist` (backed by Sunshine's `apps.json`) and host box art via `/appasset`.
* **Video & Audio Pipeline:**
  * **Video:** Hardware-accelerated **H.264** and **HEVC** decoding via Apple `VideoToolbox` rendered through `AVSampleBufferDisplayLayer` (low-latency frame pacing, up to **120fps**, **HDR10 / EDR** support).
  * **Custom Resolutions:** Sends exact `mode=<width>x<height>x<fps>` in `/launch` and `/resume` — includes a one-tap **"Match iPhone Native Display"** preset (ideal for Apollo virtual displays and Sunshine display switching) plus standard 16:9 and custom manual dimensions.
  * **Audio:** Low-latency stereo Opus decoding (`libopus`) routed through `AudioToolbox` / `AVAudioEngine`.
* **Input & Rumble:**
  * Forwards `PlyxInputEngine` outputs directly to `LiSendMultiControllerEvent` (universal **Gyro-to-Right-Stick** default), `LiSendControllerMotionEvent` (**Native DS4 Motion** mode), and `LiSendMouseMoveEvent` (**Gyro-to-Mouse** mode).
  * Receives host rumble callbacks from `moonlight-common-c` and forwards them to `GCController.haptics` (with optional iPhone Taptic Engine fallback for controllers lacking rumble motors).

---

### 3.4 Module D: Metadata, Artwork & Unified Deduplication (`PlyxMetadata`)

* **Unified Game Model (`UnifiedGame`):**
  * Merges matching entries from Moonlight and GeForce NOW into a single launcher item using normalized title matching + Steam App ID resolution (with manual link/unlink override if needed).
  * Holds an array of available launch targets (`LaunchTarget`: `.geforceNow(gameId, stores)` and/or `.moonlight(hostId, appId)`), plus future-ready `.nativeIOS` extensibility.
* **Steam Metadata (`beallio/Decky-Metadata` pattern):**
  * Resolves titles to Steam App IDs via `store.steampowered.com/api/storesearch` and caches full details from `store.steampowered.com/api/appdetails` (summary, developer, publisher, release date, genres, screenshots, controller support tags) + optional HowLongToBeat completion times.
* **SteamGridDB Artwork (`SteamGridDB API v2`):**
  * Optional free user API key stored securely in Keychain / Settings.
  * Fetches **Vertical Grids** (600×900 posters for shelves), **Heroes** (full-bleed blurred backdrops), and **Transparent Logos** (for the Game Detail Card).
  * **When API Key is Unset:** Clearly communicates during onboarding and in Settings that artwork for non-Moonlight sources remains blank (Moonlight still shows `/appasset` art from Sunshine if available; typography fallback tiles keep cards readable).

---

### 3.5 Module E: Profiles & Persistence (`PlyxProfiles`)

* **Format:** Human-readable JSON files stored in Application Support (`profiles/*.json`) for trivial backup, sharing, and import/export via iOS Share Sheet / Files.
* **Inheritance:** Every `UnifiedGame` inherits the **Global Default** profile unless customized. Edits made inside the In-Stream Tuning HUD automatically save to the active game's override profile.
* **Built-In Starter Presets:**
  1. **Universal FPS (Soft-Pull ADS):** Player Space, Right-Stick output, LT soft-pull (15%) pass-through, moderate sensitivity, circular anti-deadzone.
  2. **Dual-Stage Tactical (DOOM Style):** Player Space, Right-Stick output, LT soft-pull (15%–85%) **suppressed** + Taptic click detents, full-pull fires LT.
  3. **Always-On + Ratchet:** Player Space, Right-Stick output, Always-On gyro, hold LB (or configurable button) to ratchet/recenter.
  4. **Moonlight Native DS4:** Raw calibrated DS4 motion passthrough for Sunshine/Steam Input games with native gyro support.

---

## 4. UI / UX & Ergonomics Specification

### 4.1 Console Shelf Home (Landscape-First — Playnite / Tomb Raider Reference)
* **Full-Bleed Hero Canvas:** Uncluttered edge-to-edge SteamGridDB Hero artwork of the focused game with a clean floating transparent Game Logo on the left-middle and minimal top-right clock/status.
* **Compact Right-Edge Metadata Pill:** Translucent dark floating pill on the right edge showing quick stats (playtime / HLTB, genre, active gyro profile, source availability) without obscuring the hero art.
* **Bottom Vertical Cover Strip:** Single horizontal row of SteamGridDB 2:3 vertical posters with a thin left-edge vertical platform/source spine (GeForce NOW green, Moonlight grey, or split when available on both) and a crisp white rounded selection frame on the focused card.
* **Controller Focus Engine:** Full `GCController` D-Pad / Left-Stick focus navigation, `A` to open Game Card, `B` to go back, `LB`/`RB` to filter sources, `Y` for search/sandbox, plus seamless touch support.

### 4.2 Controller & Gyro Configurator / Sandbox (8BitDo Ultimate Reference)
* **Hardware-Utility Layout:** Clean top horizontal icon tab bar (`Mapping` · `Sticks` · `Triggers` · `Gyro` · `Presets`) with profile selector dropdown and Reset action.
* **Generic Controller Diagram:** Clean vector generic controller illustration with crisp callout leader lines (`L2`, `L1`, `R2`, `R1`, D-pad, `L3`, `R3`, `A/B/X/Y`) that highlight live from `GCController` inputs and let you tap any input (e.g., `L2`) to tune it.
* **Right-Hand Tuning Panel:** Contextual precision controls for the active tab (two-stage trigger soft/full sliders & suppression bar with live Taptic Engine detent clicks, circular/axial anti-deadzone reticle, Player Space / Local Space gyro preview).

### 4.2 Unified Game Detail Card
* **Hero Header:** SteamGridDB Hero banner + crisp transparent Game Logo overlay (or clean display typography fallback).
* **Primary Action Row:**
  * When available on both backends: **Green Play Button (GeForce NOW logo)** + **Grey Play Button (Moonlight logo)** side-by-side so you pick cloud or local PC in one press.
  * When available on one backend: Single branded Play button.
  * **Gyro Profile Pill:** Displays active preset/profile name (e.g., `Dual-Stage Tactical · Right Stick`) and opens quick profile picker/editor before launch.
* **Metadata Panel:** Steam description, developer/publisher, release year, genre tags, optional HLTB playtime, and horizontal screenshot strip.

### 4.3 First-Launch Onboarding Wizard (4 Steps, All Skippable)
1. **Controller & Gyro Check:** Detects attached `GCController`, shows live analog trigger bars + gyro crosshair tilt preview.
2. **GeForce NOW Sign-In:** Embedded `WKWebView` sign-in to `play.geforcenow.com` → triggers initial "My Library" sync.
3. **Moonlight / Sunshine Host Pairing:** Discovers LAN hosts via mDNS (or manual IP/Tailscale entry) → 4-digit PIN pairing → pulls Sunshine `/applist`.
4. **SteamGridDB Artwork Key (Optional):** Explains how to paste a free API key, explicitly noting that skipping leaves non-Moonlight artwork blank until added later in Settings.

### 4.4 In-Stream Overlay HUD & System Ergonomics
* **Summon Gesture:** Swipe inward from the right screen edge **OR** hold configurable controller chord (default: `View + Menu` for `0.6s`).
* **Slide-Over Tuning Drawer (Glassmorphism Panel):**
  * Live **Output Mode** toggle (Right Stick / DS4 Motion / Mouse).
  * Live sliders: **Sensitivity (X/Y)**, **Anti-Deadzone**, **Soft/Full Trigger Range** (+ Suppress toggle), **Steady-Aim Smoothing**.
  * Quick toggles: **Invert X / Y**, **Coordinate Space (Player / Local Yaw / Local Roll)**, **Taptic Detents**.
  * One-tap **Recalibrate Zero-Drift** button + live mini gyro vector reticle.
  * **Disconnect / Exit Stream** button.
* **Optional Mini Telemetry Bar:** Collapsible corner pill displaying live FPS, ping (ms), bitrate/packet loss, and active gyro state indicator dot.
* **iOS System Ergonomics:** Requests iOS Game Mode, disables idle timer (`isIdleTimerDisabled = true`), auto-hides home indicator, and defers system screen-edge gestures during active streams.

---

## 5. Phased Delivery Roadmap

### Phase 1 — Scaffold, Input Engine & Sandbox
* Create `project.yml` (XcodeGen) + local Swift Packages (`PlyxInputEngine`, `PlyxProfiles`, `PlyxMetadata`, `PlyxGFN`, `PlyxMoonlight`).
* Implement complete `PlyxInputEngine` (Player/Local space, two-stage trigger suppression, 4 activation modes, circular/axial anti-deadzone, steady-aim filter, auto-calibrator, Right-Stick / Mouse / DS4 translators) with comprehensive `swift test` unit tests.
* Implement `PlyxProfiles` JSON persistence, Global Default inheritance, 4 starter presets, and import/export.
* Build the SwiftUI **Input & Gyro Diagnostic Sandbox** (live stick/trigger/gyro reticle visualizer + Taptic detent test), **Console Shelf** UI shell with mock data, and **4-step Onboarding** skeleton.

### Phase 2 — GeForce NOW Backend & Metadata Engine
* Implement `PlyxGFN`: `WKWebView` container, persistent cookies, iOS PWA UA, deep-link game launch + optional auto-click Play.
* Implement `WKUserScript` bridges:
  * **2a:** High-frequency `navigator.getGamepads()` override driven by `PlyxInputEngine`.
  * **2b:** Pointer Lock polyfill + synthetic `mousemove` injection for gyro-to-mouse.
* Implement Hybrid GFN Library Sync (authenticated GraphQL "My Library" + `gfnpc.json` public catalog fallback).
* Implement `PlyxMetadata`: Steam Store metadata fetcher, SteamGridDB v2 artwork client, local cache, and deduplicated **Unified Game Detail Card** with Green (GFN) + Grey (Moonlight) Play buttons.

### Phase 3 — Embedded Moonlight / Sunshine Client
* Integrate `moonlight-common-c` + `libopus` into `PlyxMoonlight`.
* Implement mDNS discovery + manual IP/Tailscale entry, GameStream TLS/PIN pairing, and `/applist` + `/appasset` sync.
* Implement `VideoToolbox` H.264/HEVC decoder (`AVSampleBufferDisplayLayer`, 120fps, HDR10/EDR, custom iPhone native resolutions) and `AudioToolbox` Opus playback.
* Wire `PlyxInputEngine` to `LiSendMultiControllerEvent` (Right-Stick default), `LiSendControllerMotionEvent` (DS4 Motion), `LiSendMouseMoveEvent`, and host rumble → controller/Taptic haptics.

### Phase 4 — In-Stream HUD, Controller Polish & Verification
* Build the slide-over In-Stream Tuning HUD (right-edge swipe + configurable `View + Menu` chord) + optional FPS/ping telemetry bar.
* Polish full `GCController` focus navigation across all launcher screens, onboarding, and settings.
* Enable iOS Game Mode, edge-gesture deferral, idle-timer suppression, and complete on-device tuning with GameSir X5 Lite.
