import SwiftUI

/// A gamepad button the PC understands, named for Xbox and PlayStation controllers
struct GamepadButton: Identifiable, Hashable {
    let flag: Int
    let name: LocalizedStringKey
    let playStationName: LocalizedStringKey?

    var id: Int { flag }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.flag == rhs.flag }
    func hash(into hasher: inout Hasher) { hasher.combine(flag) }

    // Values match the button flags in Limelight.h
    static let all: [GamepadButton] = [
        .init(flag: 0x1000, name: "A", playStationName: "Cross"),
        .init(flag: 0x2000, name: "B", playStationName: "Circle"),
        .init(flag: 0x4000, name: "X", playStationName: "Square"),
        .init(flag: 0x8000, name: "Y", playStationName: "Triangle"),
        .init(flag: 0x0100, name: "LB", playStationName: "L1"),
        .init(flag: 0x0200, name: "RB", playStationName: "R1"),
        .init(flag: 0x0040, name: "Left Stick", playStationName: "L3"),
        .init(flag: 0x0080, name: "Right Stick", playStationName: "R3"),
        .init(flag: 0x0001, name: "D-Pad Up", playStationName: nil),
        .init(flag: 0x0002, name: "D-Pad Down", playStationName: nil),
        .init(flag: 0x0004, name: "D-Pad Left", playStationName: nil),
        .init(flag: 0x0008, name: "D-Pad Right", playStationName: nil),
        .init(flag: 0x0020, name: "View", playStationName: "Create"),
        .init(flag: 0x0010, name: "Menu", playStationName: "Options"),
        .init(flag: 0x0400, name: "Guide", playStationName: "PS"),
        .init(flag: 0x200000, name: "Share", playStationName: "Mute"),
        .init(flag: 0x100000, name: "Touchpad", playStationName: nil),
        .init(flag: 0x010000, name: "Paddle 1", playStationName: nil),
        .init(flag: 0x020000, name: "Paddle 2", playStationName: nil),
        .init(flag: 0x040000, name: "Paddle 3", playStationName: nil),
        .init(flag: 0x080000, name: "Paddle 4", playStationName: nil),
    ]
}

/// Lets each controller button send a different button to the PC, or nothing
struct ControllerButtonsView: View {
    static let storageKey = "buttonRemap"
    private static let disabled = 0

    @State private var remap: [String: Int] = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: Int] ?? [:]

    var body: some View {
        Form {
            Section {
                ForEach(GamepadButton.all) { button in
                    Picker(selection: binding(for: button)) {
                        Text("Same Button").tag(button.flag)
                        Text("Nothing").tag(Self.disabled)
                        Divider()
                        ForEach(GamepadButton.all.filter { $0 != button }) { target in
                            label(for: target).tag(target.flag)
                        }
                    } label: {
                        label(for: button)
                    }
                }
            } footer: {
                Text("Pick what the PC gets when you press each button. Applies to every controller, from the next stream.")
            }

            if !remap.isEmpty {
                Section {
                    Button("Reset All Buttons", role: .destructive) {
                        remap = [:]
                        save()
                    }
                }
            }
        }
        .formTint()
        .navigationTitle("Controller Buttons")
        .inlineNavigationTitle()
    }

    private func label(for button: GamepadButton) -> some View {
        Group {
            if let playStationName = button.playStationName {
                Text(button.name) + Text(" / ") + Text(playStationName)
            } else {
                Text(button.name)
            }
        }
    }

    private func binding(for button: GamepadButton) -> Binding<Int> {
        Binding {
            remap[String(button.flag)] ?? button.flag
        } set: { target in
            remap[String(button.flag)] = target == button.flag ? nil : target
            save()
        }
    }

    private func save() {
        if remap.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.storageKey)
        } else {
            UserDefaults.standard.set(remap, forKey: Self.storageKey)
        }
    }
}
