# Project Handoff: Unified iOS Game Streaming Client with Native Gyro Engine

## 1. Temporary Name Ideas
* **KinetiCast** — Highlights motion/gyro + game streaming.
* **AxisStream** — Clean, technical, references multi-axis gyro + streaming.
* **VectraPlay** — Evokes motion vectors and cross-platform play.
* **GyroDeck** — Gives a handheld-console feel to a phone + telescopic controller setup.
* **TetherMotion** — Plays on tethered USB-C controllers + CoreMotion fusion.
* **PrismPlay** — Represents splitting/routing a single unified input pipeline into two streaming backends (GFN + Moonlight).

---

## 2. Executive Summary & Vision
Build a native iOS application (Swift + C/Obj-C++ bridging) that unifies **GeForce NOW (WebRTC)** and **Moonlight/Sunshine (native streaming)** under a single roof, powered by a shared **Unified Input & Gyroscope Engine**.

### Core Problem Solved
Telescopic mobile controllers (e.g., GameSir X5 Lite Xbox Edition) often lack built-in gyroscopes and rear paddles, and iOS restricts background input remapping. Furthermore:
1. **GeForce NOW on iOS** runs in WebKit, strips controller motion data, and lacks Pointer Lock support.
2. **Moonlight on iOS** requires specialized forks (like VoidLink) to forward iPhone `CoreMotion` data as DualShock 4 (`DS4`) telemetry or mouse deltas.

This app solves both by capturing physical `GCController` inputs and `CoreMotion` sensor data natively, processing them through a configurable signal pipeline (supporting two-stage analog triggers, activation gating, and anti-deadzone curves), and routing the output to either backend.

---

## 3. High-Level Architecture

```text
+-------------------------------------------------------------------+
|                     HARDWARE INPUT LAYER (iOS)                    |
|  - GCController (Buttons, Sticks, Hall Effect Analog Triggers)    |
|  - CoreMotion (CMDeviceMotion: Gyroscope + Gravity/Attitude)      |
+---------------------------------+---------------------------------+
                                  |
                                  v
+-------------------------------------------------------------------+
|               UNIFIED INPUT & GYRO ENGINE (Swift)                 |
|  - Activation Gating: Always-On, Hold, Toggle, Pause/Ratchet      |
|  - Analog Trigger Splitter: Soft-Pull (e.g., 15%) vs Full-Pull    |
|  - Signal Shaping: Sensitivity, Smoothing, Anti-Deadzone, Curves  |
|  - Output Translators:                                            |
|      [A] Raw DS4 Motion Packets (Pitch/Yaw/Roll + Accel)          |
|      [B] Relative Mouse Deltas (dx, dy)                           |
|      [C] Mixed Right-Stick Vector (Stick + Clamped Gyro)          |
+-----------------+-------------------------------+-----------------+
                  |                               |
                  v                               v
+---------------------------------+ +-------------------------------+
|    BACKEND 1: GEFORCE NOW       | |    BACKEND 2: MOONLIGHT       |
|  - WKWebView Wrapper            | |  - Embedded moonlight-core-c  |
|  - WKUserScript JS Bridge:      | |  - VideoToolbox HW Decoding   |
|    * Spoofs navigator           | |  - Virtual DS4 Emulation      |
|      .getGamepads()             | |    (Sends native motion data  |
|    * Spoofs Pointer Lock API    | |     to Sunshine host)         |
|      & injects MouseEvents      | |  - Native Mouse Delta packets |
+---------------------------------+ +-------------------------------+
```

---

## 4. Technical Requirements & Module Breakdown

### Module A: Unified Input & Gyro Engine
* **Controller Capture (`GameController` framework):**
  * Poll or observe `GCExtendedGamepad` states at high frequency (matching display refresh rate, 60Hz–120Hz).
  * **Two-Stage Trigger Logic:** Because target controllers lack rear paddles, support splitting analog triggers (`leftTrigger` / `rightTrigger`):
    * *Soft Pull Threshold (configurable, default ~0.15):* Activates gyro output without firing the underlying digital trigger press (or outputs a separate virtual trigger threshold).
    * *Full Pull Threshold (configurable, default ~0.85):* Registers full trigger press to the host while keeping gyro active.
* **Motion Capture (`CoreMotion`):**
  * Use `CMMotionManager` with `deviceMotionUpdateInterval` set to `1.0 / 120.0` (or `1.0 / 60.0` fallback).
  * Read `rotationRate` (rad/s) for camera aiming, transformed to account for landscape orientation (Left vs. Right USB-C port orientation).
* **Output Modes:**
  1. **Native DS4 Motion (Moonlight):** Package gyro/accelerometer vectors into Sunshine-compatible DualShock 4 motion reports.
  2. **Gyro-to-Mouse (Moonlight & GFN Pointer-Lock mode):** Convert angular velocity to `(dx, dy)` pixel deltas with configurable sensitivity and low-pass smoothing.
  3. **Gyro-to-Right-Stick (GFN Gamepad mode):** Add gyro velocity vector to physical right-stick `(x, y)` axes, applying an **anti-deadzone offset** so micro-movements overcome in-game stick deadzones, clamped to `[-1.0, 1.0]`.

### Module B: GeForce NOW WebKit Wrapper (`WKWebView`)
* **Target URL:** `https://play.geforcenow.com` (with custom User-Agent handling if required for desktop/iPad-class WebRTC stream profiles).
* **Gamepad API Override (`WKUserScript` at `.atDocumentStart`):**
  * Intercept `navigator.getGamepads()`.
  * Receive high-frequency state updates from Swift (via `WKScriptMessageHandler` or synchronous/ring-buffer shared state evaluation) and return a compliant `Gamepad` array containing the mixed stick + gyro axes and threshold-adjusted trigger values.
* **Pointer Lock & Mouse Injection (Optional/Advanced Mode):**
  * Polyfill `Element.prototype.requestPointerLock` and `document.pointerLockElement` in JS so GFN accepts mouse-look in FPS games.
  * Dispatch synthetic `MouseEvent('mousemove', { movementX, movementY })` driven by gyro deltas.

### Module C: Embedded Moonlight Client
* **Core Integration:** Embed `moonlight-common-c` (or fork `moonlight-ios` / VoidLink CoreMotion PR architecture) as a native module inside the app.
* **Video/Audio Pipeline:** Hardware-accelerated H.264 / HEVC / AV1 decoding via Apple `VideoToolbox` and `AVFoundation` / `AudioToolbox`.
* **Input Forwarding:** Bypass WebKit completely; feed the Unified Input Engine's **Native DS4 Motion** or **Relative Mouse** stream directly into `LiSendControllerMotionEvent` / `LiSendMouseMoveEvent`.

### Module D: Per-Game Profiles & UI
* Clean SwiftUI launcher dashboard with two primary tabs/sections: **Local PC (Moonlight)** and **Cloud (GeForce NOW)**.
* **Input Profile Manager:** Save per-game presets (e.g., *DOOM Eternal* preset with LT Soft-Pull Gyro + Full-Pull Weapon Mod, sensitivity multipliers, and output mode selection).
* **In-Stream Overlay HUD:** Minimalist slide-over drawer to tweak gyro sensitivity, invert axes, or recalibrate zero-drift mid-game.

---

## 5. Implementation Phases for Planning
1. **Phase 1 — Input Engine Sandbox:** Build a standalone SwiftUI diagnostic screen displaying live `GCController` inputs, two-stage trigger states, and `CoreMotion` gyro vectors (visualized as a virtual crosshair/stick).
2. **Phase 2 — GFN WebKit Prototype:** Wrap `play.geforcenow.com` in `WKWebView`, inject the `navigator.getGamepads()` override, and validate mixed right-stick + gyro aiming and anti-deadzone tuning in an FPS.
3. **Phase 3 — Moonlight Core Integration:** Integrate `moonlight-common-c` + `VideoToolbox` renderer and wire up `LiSendControllerMotionEvent` (DS4 gyro passthrough to Sunshine).
4. **Phase 4 — Unified Profile System & Polish:** Add per-game profile persistence, Pointer Lock mouse injection for GFN, and iOS Game Mode / idle-timer suppression.
