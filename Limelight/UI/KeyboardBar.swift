import SwiftUI
import UIKit

/// The bar above the on-screen keyboard during a stream: keys the iOS keyboard doesn't have,
/// modifiers that stick for the next key or lock with a double tap, F-keys and common shortcuts.
@MainActor
@objc final class KeyboardBarController: NSObject {
    /// The bar, sized for a keyboard's inputAccessoryView.
    @objc let view: UIView

    private let model: KeyboardBarModel
    private let host: UIHostingController<KeyboardBar>

    /// `sendKey` presses (true) or releases (false) a Windows virtual-key code on the PC.
    @objc init(sendKey: @escaping (Int16, Bool) -> Void, done: @escaping () -> Void) {
        model = KeyboardBarModel(sendKey: sendKey, done: done)
        host = UIHostingController(rootView: KeyboardBar(model: model))
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 52)
        host.view.autoresizingMask = [.flexibleWidth]
        view = host.view
        super.init()
    }

    /// Releases modifiers that were set for one key, after a key is typed on the keyboard.
    @objc func keyWasTyped() {
        model.releaseLatched()
    }

    /// Lets go of every modifier, when the keyboard closes.
    @objc func releaseAll() {
        model.releaseAll()
    }
}

/// Windows virtual-key codes.
enum VirtualKey {
    static let escape: Int16 = 0x1B
    static let tab: Int16 = 0x09
    static let windows: Int16 = 0x5B
    static let control: Int16 = 0xA2
    static let alt: Int16 = 0xA4
    static let shift: Int16 = 0xA0
    static let delete: Int16 = 0x2E
    static let left: Int16 = 0x25
    static let up: Int16 = 0x26
    static let right: Int16 = 0x27
    static let down: Int16 = 0x28
    static let home: Int16 = 0x24
    static let end: Int16 = 0x23
    static let pageUp: Int16 = 0x21
    static let pageDown: Int16 = 0x22
    static let printScreen: Int16 = 0x2C
    static func function(_ number: Int) -> Int16 { Int16(0x70 + number - 1) }
    static func letter(_ character: Character) -> Int16 { Int16(character.asciiValue ?? 0x41) }
}

@MainActor
@Observable
final class KeyboardBarModel {
    enum ModifierState {
        case off
        /// Held for the next key, then released.
        case latched
        /// Held until tapped again.
        case locked
    }

    static let modifiers: [(code: Int16, title: String)] = [
        (VirtualKey.control, "Ctrl"), (VirtualKey.alt, "Alt"), (VirtualKey.shift, "Shift"), (VirtualKey.windows, "Win"),
    ]

    private(set) var states: [Int16: ModifierState] = [:]
    var showsFunctionKeys = false

    private let sendKey: (Int16, Bool) -> Void
    let done: () -> Void
    private var lastTap: (code: Int16, date: Date)?

    init(sendKey: @escaping (Int16, Bool) -> Void, done: @escaping () -> Void) {
        self.sendKey = sendKey
        self.done = done
    }

    func state(_ code: Int16) -> ModifierState {
        states[code, default: .off]
    }

    /// One tap holds it for the next key, a quick second tap locks it, another tap lets go.
    func tapModifier(_ code: Int16) {
        let isDoubleTap = lastTap.map { $0.code == code && Date.now.timeIntervalSince($0.date) < 0.35 } ?? false
        lastTap = (code, .now)
        switch state(code) {
        case .off:
            states[code] = .latched
            sendKey(code, true)
        case .latched:
            if isDoubleTap {
                states[code] = .locked
            } else {
                states[code] = .off
                sendKey(code, false)
            }
        case .locked:
            states[code] = .off
            sendKey(code, false)
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// Presses and releases a key, with any held modifiers.
    func press(_ code: Int16) {
        sendKey(code, true)
        sendKey(code, false)
        releaseLatched()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Presses keys in order and releases them in reverse, like Alt+Tab.
    func combo(_ codes: [Int16]) {
        for code in codes where state(code) == .off { sendKey(code, true) }
        for code in codes.reversed() where state(code) == .off { sendKey(code, false) }
        releaseLatched()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func releaseLatched() {
        for (code, state) in states where state == .latched {
            states[code] = .off
            sendKey(code, false)
        }
    }

    func releaseAll() {
        for (code, state) in states where state != .off {
            sendKey(code, false)
        }
        states = [:]
    }
}

struct KeyboardBar: View {
    let model: KeyboardBarModel

    private static let combos: [(title: String, keys: [Int16])] = [
        ("Alt+Tab", [VirtualKey.alt, VirtualKey.tab]),
        ("Alt+F4", [VirtualKey.alt, VirtualKey.function(4)]),
        ("Win+D", [VirtualKey.windows, VirtualKey.letter("D")]),
        ("Ctrl+C", [VirtualKey.control, VirtualKey.letter("C")]),
        ("Ctrl+V", [VirtualKey.control, VirtualKey.letter("V")]),
        ("Ctrl+Z", [VirtualKey.control, VirtualKey.letter("Z")]),
        ("Win+Shift+S", [VirtualKey.windows, VirtualKey.shift, VirtualKey.letter("S")]),
    ]

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    if model.showsFunctionKeys {
                        functionRow
                    } else {
                        mainRow
                    }
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.hidden)

            Button {
                model.showsFunctionKeys.toggle()
            } label: {
                Text(model.showsFunctionKeys ? "abc" : "Fn")
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 36, minHeight: 36)
            }
            .buttonStyle(KeyStyle(isOn: model.showsFunctionKeys))
            .accessibilityLabel(model.showsFunctionKeys ? "Main Keys" : "Function Keys and Shortcuts")

            Button {
                model.releaseAll()
                model.done()
            } label: {
                Image(systemName: "keyboard.chevron.compact.down")
                    .frame(minWidth: 36, minHeight: 36)
            }
            .buttonStyle(KeyStyle(isOn: false))
            .accessibilityLabel("Hide Keyboard")
            .padding(.trailing, 8)
        }
        .frame(height: 52)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder
    private var mainRow: some View {
        key("Esc", VirtualKey.escape)
        key("Tab", VirtualKey.tab)
        ForEach(KeyboardBarModel.modifiers, id: \.code) { modifier in
            ModifierKey(title: modifier.title, state: model.state(modifier.code)) {
                model.tapModifier(modifier.code)
            }
        }
        key("Del", VirtualKey.delete)
        key(symbol: "arrow.left", label: "Left Arrow", VirtualKey.left)
        key(symbol: "arrow.up", label: "Up Arrow", VirtualKey.up)
        key(symbol: "arrow.down", label: "Down Arrow", VirtualKey.down)
        key(symbol: "arrow.right", label: "Right Arrow", VirtualKey.right)
        key("Home", VirtualKey.home)
        key("End", VirtualKey.end)
        key("PgUp", VirtualKey.pageUp)
        key("PgDn", VirtualKey.pageDown)
    }

    @ViewBuilder
    private var functionRow: some View {
        ForEach(1...12, id: \.self) { number in
            key("F\(number)", VirtualKey.function(number))
        }
        key("PrtSc", VirtualKey.printScreen)
        ForEach(Self.combos, id: \.title) { combo in
            Button {
                model.combo(combo.keys)
            } label: {
                Text(verbatim: combo.title)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 6)
                    .frame(minHeight: 36)
            }
            .buttonStyle(KeyStyle(isOn: false))
        }
    }

    private func key(_ title: String, _ code: Int16) -> some View {
        Button {
            model.press(code)
        } label: {
            Text(verbatim: title)
                .font(.footnote.weight(.medium))
                .frame(minWidth: 36, minHeight: 36)
                .padding(.horizontal, 4)
        }
        .buttonStyle(KeyStyle(isOn: false))
    }

    private func key(symbol: String, label: LocalizedStringKey, _ code: Int16) -> some View {
        Button {
            model.press(code)
        } label: {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .frame(minWidth: 36, minHeight: 36)
        }
        .buttonStyle(KeyStyle(isOn: false))
        .accessibilityLabel(label)
    }
}

private struct ModifierKey: View {
    let title: String
    let state: KeyboardBarModel.ModifierState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(verbatim: title)
                if state == .locked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .font(.footnote.weight(.medium))
            .frame(minWidth: 36, minHeight: 36)
            .padding(.horizontal, 4)
        }
        .buttonStyle(KeyStyle(isOn: state != .off))
        .accessibilityValue(state == .locked ? Text("Locked") : state == .latched ? Text("On for the next key") : Text("Off"))
        .accessibilityHint("Tap to hold for the next key. Double-tap quickly to lock.")
    }
}

/// A key cap: raised when off, filled with the accent when held.
private struct KeyStyle: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOn ? Color.black : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isOn ? AnyShapeStyle(Color.moonlightAccent) : AnyShapeStyle(.fill.secondary))
            )
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

#Preview {
    VStack {
        Spacer()
        KeyboardBar(model: KeyboardBarModel(sendKey: { _, _ in }, done: {}))
    }
}
