import SwiftUI

struct RelayPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.84 : 1)
            .animation(reduced ? nil : .spring(duration: 0.16, bounce: 0.12), value: configuration.isPressed)
    }
}

// Animate just the outline. Text and app artwork keep their native proportions.
struct NotchOutline: Shape {
    var width: CGFloat
    var height: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(width, height) }
        set { width = newValue.first; height = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let h = max(0, height)
        let left = rect.midX - width / 2
        let right = rect.midX + width / 2
        let shoulder = min(14, h * 0.25)
        let radius = min(28, h * 0.55)
        var p = Path()
        p.move(to: CGPoint(x: left - shoulder, y: 0))
        p.addCurve(to: CGPoint(x: left, y: shoulder),
                   control1: CGPoint(x: left - shoulder * 0.28, y: 0),
                   control2: CGPoint(x: left, y: shoulder * 0.28))
        p.addLine(to: CGPoint(x: left, y: h - radius))
        p.addCurve(to: CGPoint(x: left + radius, y: h),
                   control1: CGPoint(x: left, y: h - radius * 0.28),
                   control2: CGPoint(x: left + radius * 0.28, y: h))
        p.addLine(to: CGPoint(x: right - radius, y: h))
        p.addCurve(to: CGPoint(x: right, y: h - radius),
                   control1: CGPoint(x: right - radius * 0.28, y: h),
                   control2: CGPoint(x: right, y: h - radius * 0.28))
        p.addLine(to: CGPoint(x: right, y: shoulder))
        p.addCurve(to: CGPoint(x: right + shoulder, y: 0),
                   control1: CGPoint(x: right, y: shoulder * 0.28),
                   control2: CGPoint(x: right + shoulder * 0.28, y: 0))
        return p
    }
}

struct NotchShell<Content: View>: View {
    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewBuilder var content: () -> Content

    var body: some View {
        let stage = model.notch
        let hidden = stage == .hidden
        let open = stage == .open
        let caught = stage == .caught
        let armed = stage == .target && model.hovering
        let compact = model.page.compact
        let openWidth: CGFloat = model.page == .choosing ? model.pickerWidth : (compact ? 300 : 410)
        let width: CGFloat = hidden ? model.notchWidth : open ? openWidth : caught ? 350 : armed ? 410 : 360
        let height: CGFloat = hidden ? 0 : open ? (compact ? 126 : model.panelHeight) : caught ? 126 : armed ? 158 : 142
        let shell = NotchOutline(width: width, height: height)
        let resize: Animation? = reduced ? nil : hidden ? .easeIn(duration: 0.15)
            : caught ? .easeOut(duration: 0.105) : .spring(duration: open ? 0.22 : 0.26, bounce: 0.13)
        GeometryReader { _ in
            ZStack(alignment: .top) {
                LinearGradient(colors: [.black, Color(white: 0.053)], startPoint: .top, endPoint: .bottom)
                content()
                    .animation(nil, value: model.page)
                    .frame(width: 410, height: 432, alignment: .top)
                    .offset(y: open || reduced ? 0 : -10)
                    .opacity(open ? 1 : 0)
                    .animation(reduced ? nil : .easeOut(duration: open ? 0.17 : 0.09), value: open)
                    .allowsHitTesting(open)
                    .accessibilityHidden(!open)
                DropMark(stage: stage, armed: armed, pointer: reduced ? 0 : model.pointer, source: model.dragSource)
                    .frame(width: 410, height: 164, alignment: .top)
                    .opacity(hidden || open ? 0 : 1)
                    .animation(reduced ? nil : .easeOut(duration: open ? 0.065 : 0.12), value: stage)
                    .accessibilityHidden(open || hidden)
                    .allowsHitTesting(false)
            }
            .frame(width: 438, height: 432, alignment: .top)
            .clipShape(shell)
            .overlay {
                shell.stroke(LinearGradient(colors: [.clear, armed ? lilac.opacity(0.8) : .white.opacity(0.14)],
                                             startPoint: .top, endPoint: UnitPoint(x: 0.5, y: armed ? 0.36 : 1)), lineWidth: armed ? 1.7 : 1)
                    .allowsHitTesting(false)
            }
            .animation(resize, value: width)
            .animation(resize, value: height)
        }
    }
}

private struct DropMark: View {
    let stage: NotchStage
    let armed: Bool
    let pointer: CGFloat
    let source: Client?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let caught = stage == .caught
        let active = stage == .target
        let spread: CGFloat = reduced ? 67 : caught ? 10 : !active ? 34 : armed ? 84 : 67
        let motion: Animation? = reduced ? nil : caught ? .easeIn(duration: 0.1) : .spring(duration: 0.235, bounce: 0.21)
        let drift = pointer * (armed ? 11 : 4)
        ZStack(alignment: .top) {
            Rectangle().fill(RadialGradient(colors: [lilac.opacity(caught ? 0.44 : armed ? 0.29 : 0.11), .clear],
                                          center: .center, startRadius: 0, endRadius: 128))
                .frame(width: 310, height: 264)
                .offset(x: drift * 3, y: -90)
            ForEach([-1.0, 1.0], id: \.self) { direction in
                ForEach(0..<4, id: \.self) { i in
                    Circle().fill(lilac.opacity(armed ? 0.92 - Double(i) * 0.17 : 0.36))
                        .frame(width: 3, height: 3)
                        .offset(x: drift + direction * (armed ? 30 + Double(i) * 8 : 29 + Double(i) * 5),
                                y: armed ? 47 : 42)
                        .opacity(active ? 1 : 0)
                        .animation(reduced ? nil : .easeOut(duration: 0.13).delay(Double(i) * 0.018), value: armed)
                }
            }
            ForEach([-1, 1], id: \.self) { position in
                let side = CGFloat(position)
                let lift: CGFloat = position < 0 ? -3 : 1
                Group {
                    if position < 0 {
                        AppIcon(client:source ?? .external,size:49)
                    } else {
                        HStack(spacing:-13) {
                            ForEach(Client.supported.filter { $0 != source },id: \.self) { app in
                                AppIcon(client:app,size:33).shadow(color:.black.opacity(0.65),radius:3,x:-2)
                            }
                        }.frame(height:46)
                    }
                }
                    .rotationEffect(.degrees(reduced ? 0 : side * (armed ? 12 : 6)))
                    .offset(x: side * spread + drift, y: reduced ? 19 : caught ? 28 : active ? (armed ? 22 + lift : 17) : -14)
                    .opacity(caught ? 0.12 : 1)
            }
            ZStack {
                Circle().fill(Color(red: 0.105, green: 0.089, blue: 0.16))
                Circle().stroke(lilac.opacity(armed ? 0.89 : 0.36), lineWidth: 1)
                Image(systemName: caught ? "bubble.left.fill" : armed ? "tray.and.arrow.down.fill" : "arrow.left.arrow.right")
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                    .font(.system(size: armed ? 19 : 16, weight: .semibold)).foregroundStyle(lilac)
            }
            .frame(width: 40, height: 40)
            .scaleEffect(armed && !reduced ? 1.05 : 1)
            .offset(x: drift, y: reduced ? 23 : caught ? 36 : armed ? 28 : 23)
            VStack(spacing: 5) {
                Text(armed || caught ? "Release to choose" : "Drop a conversation")
                    .contentTransition(.opacity)
                    .font(.system(size: 17, weight: .semibold))
                Text("Pick an app after you drop").font(.system(size: 12)).foregroundStyle(Color(white: 0.65))
            }
            .offset(y: reduced ? 81 : armed ? 92 : 80)
            .opacity(active ? 1 : 0)
            .animation(reduced ? nil : .easeOut(duration: 0.11).delay(active ? 0.045 : 0), value: active)
        }
        .frame(width: 410, height: 164, alignment: .top)
        .animation(reduced ? nil : .smooth(duration: 0.12), value: pointer)
        .animation(motion, value: armed)
        .animation(motion, value: stage)
    }
}
