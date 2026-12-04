import SwiftUI
import PlyxInputEngine

/// Generic vector controller diagram with crisp 8BitDo Ultimate-style callout leader lines (matte dark mode).
struct GenericControllerDiagramView: View {
    let raw: RawControllerSnapshot
    let processed: ProcessedInputState
    var accent: Color = .gfnGreen
    var onAccent: Color = .deckBlack
    let onSelectRegion: (ConfiguratorTab) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let cx = w * 0.5
            let cy = h * 0.54
            let bodyW = min(w * 0.37, 174)
            let bodyH = bodyW * 0.64

            ZStack {
                // Technical Callout Leader Lines
                Canvas { ctx, _ in
                    let lineColor = Color.white.opacity(0.22)
                    let activeColor = accent
                    func drawLeader(from start: CGPoint, bend: CGPoint, to end: CGPoint, active: Bool) {
                        var path = Path()
                        path.move(to: start)
                        path.addLine(to: bend)
                        path.addLine(to: end)
                        ctx.stroke(
                            path,
                            with: .color(active ? activeColor : lineColor),
                            lineWidth: active ? 1.8 : 1.0
                        )
                        let dot = CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)
                        ctx.fill(Path(ellipseIn: dot), with: .color(active ? activeColor : lineColor))
                    }

                    // Left side callouts: L2, L1, D-Pad, L3
                    let lx = cx - bodyW * 0.86
                    drawLeader(from: CGPoint(x: lx, y: cy - bodyH * 0.68), bend: CGPoint(x: cx - bodyW * 0.42, y: cy - bodyH * 0.68), to: CGPoint(x: cx - bodyW * 0.28, y: cy - bodyH * 0.46), active: raw.leftTrigger > 0.05)
                    drawLeader(from: CGPoint(x: lx, y: cy - bodyH * 0.40), bend: CGPoint(x: cx - bodyW * 0.45, y: cy - bodyH * 0.40), to: CGPoint(x: cx - bodyW * 0.34, y: cy - bodyH * 0.32), active: raw.pressedButtons.contains(.leftShoulder))
                    drawLeader(from: CGPoint(x: lx, y: cy - bodyH * 0.04), bend: CGPoint(x: cx - bodyW * 0.55, y: cy - bodyH * 0.04), to: CGPoint(x: cx - bodyW * 0.34, y: cy - bodyH * 0.04), active: !raw.pressedButtons.isDisjoint(with: [.dpadUp, .dpadDown, .dpadLeft, .dpadRight]))
                    drawLeader(from: CGPoint(x: lx, y: cy + bodyH * 0.36), bend: CGPoint(x: cx - bodyW * 0.36, y: cy + bodyH * 0.36), to: CGPoint(x: cx - bodyW * 0.18, y: cy + bodyH * 0.20), active: raw.leftStick.magnitude > 0.12 || raw.pressedButtons.contains(.leftThumbstickButton))

                    // Right side callouts: R2, R1, Face Buttons, R3
                    let rx = cx + bodyW * 0.86
                    drawLeader(from: CGPoint(x: rx, y: cy - bodyH * 0.68), bend: CGPoint(x: cx + bodyW * 0.42, y: cy - bodyH * 0.68), to: CGPoint(x: cx + bodyW * 0.28, y: cy - bodyH * 0.46), active: raw.rightTrigger > 0.05)
                    drawLeader(from: CGPoint(x: rx, y: cy - bodyH * 0.40), bend: CGPoint(x: cx + bodyW * 0.45, y: cy - bodyH * 0.40), to: CGPoint(x: cx + bodyW * 0.34, y: cy - bodyH * 0.32), active: raw.pressedButtons.contains(.rightShoulder))
                    drawLeader(from: CGPoint(x: rx, y: cy - bodyH * 0.04), bend: CGPoint(x: cx + bodyW * 0.55, y: cy - bodyH * 0.04), to: CGPoint(x: cx + bodyW * 0.34, y: cy - bodyH * 0.04), active: !raw.pressedButtons.isDisjoint(with: [.a, .b, .x, .y]))
                    drawLeader(from: CGPoint(x: rx, y: cy + bodyH * 0.36), bend: CGPoint(x: cx + bodyW * 0.36, y: cy + bodyH * 0.36), to: CGPoint(x: cx + bodyW * 0.18, y: cy + bodyH * 0.20), active: processed.rightStick.magnitude > 0.12 || raw.pressedButtons.contains(.rightThumbstickButton))
                }

                // Generic Vector Controller Body (Matte Graphite)
                ZStack {
                    // Triggers (L2 / R2)
                    HStack(spacing: bodyW * 0.42) {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(triggerColor(raw.leftTrigger, stage: processed.triggerStage))
                            .frame(width: bodyW * 0.22, height: 14)
                        RoundedRectangle(cornerRadius: 6)
                            .fill(raw.rightTrigger > 0.05 ? Color.gfnGreen : Color(hex: "#2F3542"))
                            .frame(width: bodyW * 0.22, height: 14)
                    }
                    .offset(y: -bodyH * 0.48)

                    // Shoulders (L1 / R1)
                    HStack(spacing: bodyW * 0.36) {
                        Capsule()
                            .fill(raw.pressedButtons.contains(.leftShoulder) ? Color.gfnGreen : Color(hex: "#383F4D"))
                            .frame(width: bodyW * 0.26, height: 12)
                        Capsule()
                            .fill(raw.pressedButtons.contains(.rightShoulder) ? Color.gfnGreen : Color(hex: "#383F4D"))
                            .frame(width: bodyW * 0.26, height: 12)
                    }
                    .offset(y: -bodyH * 0.38)

                    // Grips
                    HStack(spacing: bodyW * 0.44) {
                        Capsule()
                            .fill(Color(hex: "#252A34"))
                            .frame(width: bodyW * 0.28, height: bodyH * 0.84)
                            .rotationEffect(.degrees(14))
                        Capsule()
                            .fill(Color(hex: "#252A34"))
                            .frame(width: bodyW * 0.28, height: bodyH * 0.84)
                            .rotationEffect(.degrees(-14))
                    }
                    .offset(y: bodyH * 0.20)
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 5)

                    // Main Center Chassis
                    RoundedRectangle(cornerRadius: bodyH * 0.42, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: "#2E3440"), Color(hex: "#20242D")],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: bodyW, height: bodyH * 0.80)
                        .overlay(
                            RoundedRectangle(cornerRadius: bodyH * 0.42, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                        )

                    // D-Pad (Left)
                    ZStack {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(hex: "#12151B"))
                            .frame(width: 32, height: 10)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(hex: "#12151B"))
                            .frame(width: 10, height: 32)
                    }
                    .offset(x: -bodyW * 0.31, y: -bodyH * 0.05)

                    // Menu / View Pills (Center)
                    HStack(spacing: 10) {
                        Capsule()
                            .fill(raw.pressedButtons.contains(.options) ? Color.gfnGreen : Color(hex: "#4C5362"))
                            .frame(width: 14, height: 5)
                        Capsule()
                            .fill(raw.pressedButtons.contains(.menu) ? Color.gfnGreen : Color(hex: "#4C5362"))
                            .frame(width: 14, height: 5)
                    }
                    .offset(y: -bodyH * 0.05)

                    // Face Buttons (Right: Y / X / B / A)
                    ZStack {
                        faceDot("Y", active: raw.pressedButtons.contains(.y)).offset(y: -12)
                        faceDot("X", active: raw.pressedButtons.contains(.x)).offset(x: -12)
                        faceDot("B", active: raw.pressedButtons.contains(.b)).offset(x: 12)
                        faceDot("A", active: raw.pressedButtons.contains(.a)).offset(y: 12)
                    }
                    .offset(x: bodyW * 0.31, y: -bodyH * 0.05)

                    // Left & Right Analog Sticks (Live Deflection)
                    stickCap(vector: raw.leftStick, pressed: raw.pressedButtons.contains(.leftThumbstickButton))
                        .offset(x: -bodyW * 0.16, y: bodyH * 0.20)

                    stickCap(vector: processed.rightStick, pressed: raw.pressedButtons.contains(.rightThumbstickButton), tintGyro: processed.gyroActive)
                        .offset(x: bodyW * 0.16, y: bodyH * 0.20)
                }
                .position(x: cx, y: cy)

                // Interactive Callout Labels (Left Column)
                calloutPill("L2", detail: "\(Int(raw.leftTrigger * 100))%", active: raw.leftTrigger > 0.05) {
                    onSelectRegion(.triggers)
                }
                .position(x: cx - bodyW * 1.04, y: cy - bodyH * 0.68)

                calloutPill("L1", detail: nil, active: raw.pressedButtons.contains(.leftShoulder)) {
                    onSelectRegion(.buttons)
                }
                .position(x: cx - bodyW * 1.04, y: cy - bodyH * 0.40)

                calloutPill("D-Pad", detail: nil, active: !raw.pressedButtons.isDisjoint(with: [.dpadUp, .dpadDown, .dpadLeft, .dpadRight])) {
                    onSelectRegion(.buttons)
                }
                .position(x: cx - bodyW * 1.04, y: cy - bodyH * 0.04)

                calloutPill("L3", detail: nil, active: raw.leftStick.magnitude > 0.12) {
                    onSelectRegion(.sticks)
                }
                .position(x: cx - bodyW * 1.04, y: cy + bodyH * 0.36)

                // Interactive Callout Labels (Right Column)
                calloutPill("R2", detail: "\(Int(raw.rightTrigger * 100))%", active: raw.rightTrigger > 0.05) {
                    onSelectRegion(.triggers)
                }
                .position(x: cx + bodyW * 1.04, y: cy - bodyH * 0.68)

                calloutPill("R1", detail: nil, active: raw.pressedButtons.contains(.rightShoulder)) {
                    onSelectRegion(.buttons)
                }
                .position(x: cx + bodyW * 1.04, y: cy - bodyH * 0.40)

                calloutPill("ABXY", detail: nil, active: !raw.pressedButtons.isDisjoint(with: [.a, .b, .x, .y])) {
                    onSelectRegion(.buttons)
                }
                .position(x: cx + bodyW * 1.04, y: cy - bodyH * 0.04)

                calloutPill("R3", detail: processed.gyroActive ? "GYRO" : nil, active: processed.gyroActive || processed.rightStick.magnitude > 0.12) {
                    onSelectRegion(.gyro)
                }
                .position(x: cx + bodyW * 1.04, y: cy + bodyH * 0.36)
            }
        }
    }

    private func triggerColor(_ value: Float, stage: TriggerStage) -> Color {
        switch stage {
        case .fullPull: return accent
        case .softPull: return accent.opacity(0.65)
        case .idle: return value > 0.02 ? accent.opacity(0.45) : Color(hex: "#2B303A")
        }
    }

    private func faceDot(_ letter: String, active: Bool) -> some View {
        Circle()
            .fill(active ? accent : Color(hex: "#12151B"))
            .frame(width: 11, height: 11)
            .overlay(
                Text(letter)
                    .font(.system(size: 6, weight: .bold, design: .monospaced))
                    .foregroundStyle(active ? onAccent : Color.white.opacity(0.85))
            )
    }

    private func stickCap(vector: Vec2, pressed: Bool, tintGyro: Bool = false) -> some View {
        ZStack {
            Circle()
                .fill(Color(hex: "#111318"))
                .frame(width: 28, height: 28)
            Circle()
                .fill(pressed ? accent : (tintGyro ? accent : Color(hex: "#39404F")))
                .frame(width: 20, height: 20)
                .offset(x: CGFloat(vector.x) * 6, y: CGFloat(-vector.y) * 6)
        }
    }

    private func calloutPill(_ title: String, detail: String?, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title.uppercased())
                    .font(ConsoleType.label(10, weight: .bold))
                if let detail {
                    Text(detail)
                        .font(ConsoleType.mono(10, weight: .bold))
                        .foregroundStyle(active ? onAccent.opacity(0.85) : Color.white.opacity(0.48))
                }
            }
            .foregroundStyle(active ? onAccent : Color.white.opacity(0.88))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(active ? accent : Color.deckElevated, in: RoundedRectangle(cornerRadius: 2, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
