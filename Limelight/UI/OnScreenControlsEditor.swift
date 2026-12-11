import SwiftUI
import UIKit

/// Where on-screen controls go, how big they are and how see-through. OnScreenControls reads it.
struct OnScreenLayout: Equatable {
    /// Matches LayoutKey in OnScreenControls.m.
    static let storageKey = "onScreenLayout"

    enum Control: String, CaseIterable, Identifiable {
        case dpad, face, leftStick, rightStick, select, start, l1, l2, r1, r2
        var id: String { rawValue }
    }

    /// Centers as fractions of the control area.
    var positions: [Control: CGPoint] = [:]
    var scale: Double = 1
    var opacity: Double = 1

    var isDefault: Bool { positions.isEmpty && scale == 1 && opacity == 1 }

    static func load() -> OnScreenLayout {
        var layout = OnScreenLayout()
        guard let saved = UserDefaults.standard.dictionary(forKey: storageKey) else { return layout }
        if let positions = saved["positions"] as? [String: [Double]] {
            for (key, point) in positions where point.count == 2 {
                if let control = Control(rawValue: key) {
                    layout.positions[control] = CGPoint(x: point[0], y: point[1])
                }
            }
        }
        layout.scale = saved["scale"] as? Double ?? 1
        layout.opacity = saved["opacity"] as? Double ?? 1
        return layout
    }

    func save() {
        guard !isDefault else {
            UserDefaults.standard.removeObject(forKey: Self.storageKey)
            return
        }
        UserDefaults.standard.set([
            "positions": Dictionary(uniqueKeysWithValues: positions.map { ($0.key.rawValue, [Double($0.value.x), Double($0.value.y)]) }),
            "scale": scale,
            "opacity": opacity,
        ], forKey: Self.storageKey)
    }

    func position(_ control: Control, iPad: Bool) -> CGPoint {
        positions[control] ?? Self.defaultPosition(control, iPad: iPad)
    }

    /// Full controls' default spots, from setupComplexControls in OnScreenControls.m.
    static func defaultPosition(_ control: Control, iPad: Bool) -> CGPoint {
        switch control {
        case .dpad: CGPoint(x: 0.1, y: 0.6)
        case .face: CGPoint(x: 0.9, y: 0.6)
        case .leftStick: iPad ? CGPoint(x: 0.22, y: 0.8) : CGPoint(x: 0.35, y: 0.75)
        case .rightStick: iPad ? CGPoint(x: 0.77, y: 0.8) : CGPoint(x: 0.65, y: 0.75)
        case .select: CGPoint(x: 0.1, y: 0.9)
        case .start: CGPoint(x: 0.9, y: 0.9)
        case .l1: CGPoint(x: iPad ? 0.05 : 0.1, y: 0.27)
        case .l2: CGPoint(x: iPad ? 0.05 : 0.1, y: 0.1)
        case .r1: CGPoint(x: iPad ? 0.95 : 0.9, y: 0.27)
        case .r2: CGPoint(x: iPad ? 0.95 : 0.9, y: 0.1)
        }
    }

    /// The part of the screen controls are laid out in, from updateControlArea in OnScreenControls.m.
    static func controlArea(in size: CGSize, iPad: Bool) -> CGRect {
        if iPad {
            return CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2)
        }
        let inset = size.width * 0.05
        return CGRect(x: inset, y: 0, width: size.width - inset * 2, height: size.height)
    }
}

/// Drag on-screen controls where your thumbs want them, and set their size and opacity.
struct OnScreenControlsEditor: View {
    /// Called after saving, so a running stream can redraw its controls.
    var onSave: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var layout = OnScreenLayout.load()
    @State private var dragging: (control: OnScreenLayout.Control, start: CGPoint)?

    private let iPad = UIDevice.current.userInterfaceIdiom == .pad

    var body: some View {
        GeometryReader { proxy in
            let area = OnScreenLayout.controlArea(in: proxy.size, iPad: iPad)
            ZStack {
                ForEach(OnScreenLayout.Control.allCases) { control in
                    let point = layout.position(control, iPad: iPad)
                    ControlArt(control: control)
                        .scaleEffect(layout.scale)
                        .opacity(layout.opacity)
                        .padding(8)
                        .contentShape(.rect)
                        .position(x: area.minX + point.x * area.width, y: area.minY + point.y * area.height)
                        .gesture(drag(control, in: area))
                        .accessibilityLabel(label(control))
                        .accessibilityHint("Drag to move.")
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .background {
            ZStack {
                Color.black
                Text("Drag the controls to move them")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.35))
            }
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) { panel }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    private var panel: some View {
        VStack(spacing: 10) {
            HStack(spacing: 16) {
                Button("Reset") {
                    withAnimation(.snappy) { layout = OnScreenLayout() }
                }
                .disabled(layout.isDefault)
                Spacer()
                Text("On-Screen Controls")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    layout.save()
                    onSave()
                    dismiss()
                }
                .fontWeight(.semibold)
            }
            HStack(spacing: 20) {
                LabeledSlider(title: "Size", value: $layout.scale, range: 0.6...1.6, systemImage: "arrow.up.left.and.arrow.down.right")
                LabeledSlider(title: "Opacity", value: $layout.opacity, range: 0.15...1, systemImage: "circle.lefthalf.filled")
            }
        }
        .padding(14)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: .rect(cornerRadius: 20, style: .continuous))
        .tint(.moonlightAccent)
        .padding(.top, 8)
        .padding(.horizontal)
    }

    private func drag(_ control: OnScreenLayout.Control, in area: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let start = dragging?.control == control ? dragging!.start : layout.position(control, iPad: iPad)
                if dragging?.control != control {
                    dragging = (control, start)
                }
                let x = start.x + value.translation.width / area.width
                let y = start.y + value.translation.height / area.height
                layout.positions[control] = CGPoint(x: min(max(x, 0.02), 0.98), y: min(max(y, 0.02), 0.98))
            }
            .onEnded { _ in
                dragging = nil
                UISelectionFeedbackGenerator().selectionChanged()
            }
    }

    private func label(_ control: OnScreenLayout.Control) -> Text {
        switch control {
        case .dpad: Text("D-Pad")
        case .face: Text("A, B, X and Y")
        case .leftStick: Text("Left Stick")
        case .rightStick: Text("Right Stick")
        case .select: Text("Select")
        case .start: Text("Start")
        case .l1: Text(verbatim: "L1")
        case .l2: Text(verbatim: "L2")
        case .r1: Text(verbatim: "R1")
        case .r2: Text(verbatim: "R2")
        }
    }
}

private struct LabeledSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let systemImage: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(value: $value, in: range)
                .accessibilityLabel(Text(title))
        }
    }
}

/// A control drawn with the same images the stream uses, spaced as OnScreenControls.m spaces them.
private struct ControlArt: View {
    let control: OnScreenLayout.Control

    var body: some View {
        switch control {
        case .dpad:
            cross(up: "UpButton", down: "DownButton", left: "LeftButton", right: "RightButton", gap: 10)
        case .face:
            cross(up: "YButton", down: "AButton", left: "XButton", right: "BButton", gap: 20)
        case .leftStick, .rightStick:
            ZStack {
                art("StickOuter")
                art("StickInner")
            }
        case .select: art("SelectButton")
        case .start: art("StartButton")
        case .l1: art("L1")
        case .l2: art("L2")
        case .r1: art("R1")
        case .r2: art("R2")
        }
    }

    private func art(_ name: String) -> some View {
        Image(name)
    }

    /// Four images around a center, each `gap` points out from it.
    private func cross(up: String, down: String, left: String, right: String, gap: CGFloat) -> some View {
        let size = { (name: String) in UIImage(named: name)?.size ?? CGSize(width: 40, height: 40) }
        let reach = max(size(up).height, size(down).height, size(left).width, size(right).width) + gap
        return ZStack {
            art(up).offset(y: -(gap + size(up).height / 2))
            art(down).offset(y: gap + size(down).height / 2)
            art(left).offset(x: -(gap + size(left).width / 2))
            art(right).offset(x: gap + size(right).width / 2)
        }
        .frame(width: reach * 2, height: reach * 2)
    }
}

#Preview {
    OnScreenControlsEditor()
}
