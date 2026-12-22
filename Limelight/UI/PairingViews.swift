import SwiftUI
import UIKit

/// Add a PC: pick one found on the network, or type its address.
struct AddPCSheet: View {
    @Environment(HostStore.self) private var hosts
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var isAdding = false
    @State private var error: String?
    @FocusState private var addressFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    let found = hosts.hosts.filter { !$0.isPaired && $0.status == .online }
                    if found.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Looking for PCs…")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(found) { host in
                            Button {
                                router.pairAfterAdding = host.id
                                dismiss()
                            } label: {
                                HStack {
                                    Text(host.name)
                                    Spacer()
                                    Text("Pair")
                                        .foregroundStyle(Color.moonlightAccent)
                                }
                            }
                            .tint(.primary)
                        }
                    }
                } header: {
                    Text("On This Network")
                } footer: {
                    Text("PCs running Sunshine or GeForce Experience show up here.")
                }

                Section {
                    TextField("IP Address or Hostname", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($addressFocused)
                        .submitLabel(.go)
                        .onSubmit(add)
                    Button(action: add) {
                        HStack {
                            Text("Add PC")
                            if isAdding {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isAdding)
                } header: {
                    Text("Add Manually")
                } footer: {
                    if let error {
                        Text(error)
                            .foregroundStyle(.red)
                    } else {
                        Text("Find your PC's address in Sunshine's web UI. Add a port after a colon if it isn't the default.")
                    }
                }

                Section {
                    Link(destination: URL(string: "https://github.com/moonlight-stream/moonlight-docs/wiki/Setup-Guide")!) {
                        Text("Setup Guide")
                    }
                    Link(destination: URL(string: "https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting")!) {
                        Text("Troubleshooting")
                    }
                }
            }
            .navigationTitle("Add PC")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .tint(.moonlightAccent)
        .presentationDetents([.medium, .large])
        .solidSheetBackground()
    }

    private func add() {
        guard !isAdding, !address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isAdding = true
        error = nil
        Task {
            let before = Set(hosts.hosts.map(\.id))
            error = await hosts.addHost(address: address)
            isAdding = false
            guard error == nil else { return }
            // Pair right away if the PC is new and not paired yet
            if let added = hosts.hosts.first(where: { !before.contains($0.id) }), !added.isPaired {
                router.pairAfterAdding = added.id
            }
            dismiss()
        }
    }
}

/// Shows the PIN to enter on the PC while pairing runs.
struct PairingSheet: View {
    @Environment(HostStore.self) private var hosts
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                if let session = hosts.pairing {
                    content(session)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Pair with \(hosts.pairing?.hostName ?? "")")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if hosts.pairing?.phase == .paired {
                        Button("Done") { hosts.pairing = nil }
                    } else {
                        Button("Cancel") { hosts.cancelPairing() }
                    }
                }
            }
        }
        .tint(.moonlightAccent)
        .presentationDetents([.medium, .large])
        .solidSheetBackground()
        .interactiveDismissDisabled(isWaiting)
        .onDisappear {
            if hosts.pairing != nil && hosts.pairing?.phase != .paired {
                hosts.cancelPairing()
            }
        }
    }

    private var isWaiting: Bool {
        if case .waitingForPIN = hosts.pairing?.phase { return true }
        return false
    }

    @ViewBuilder
    private func content(_ session: PairingSession) -> some View {
        switch session.phase {
        case .connecting:
            Spacer()
            ProgressView()
                .controlSize(.large)
            Text("Connecting to the PC…")
                .foregroundStyle(.secondary)
            Spacer()

        case .waitingForPIN(let pin):
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Enter this PIN on your PC")
                        .font(.title2.weight(.bold))
                    Text("Open Sunshine's web UI on the PC, usually at localhost:47990, and go to PIN. With GeForce Experience, a prompt appears instead.")
                        .foregroundStyle(.secondary)
                }

                PINDigits(pin: pin)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("PIN \(pin.map(String.init).joined(separator: " "))")

                HStack(spacing: 8) {
                    ProgressView()
                    Text("Waiting for the PC…")
                        .foregroundStyle(.secondary)
                    #if os(iOS)
                    Spacer()
                    Button("Copy PIN") { UIPasteboard.general.string = pin }
                        .buttonStyle(.bordered)
                    #endif
                }
            }
            .frame(maxWidth: 480, maxHeight: .infinity, alignment: .topLeading)

        case .paired:
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("Paired")
                .font(.title2.weight(.bold))
            Text("Your games will show up in a moment.")
                .foregroundStyle(.secondary)
            Spacer()

        case .failed(let message):
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("Pairing Failed")
                .font(.title2.weight(.bold))
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Try Again") {
                hosts.pair(session.hostID)
            }
            .prominentButtonStyle()
            Spacer()
        }
    }
}

/// The PIN, big enough to read from across the desk.
private struct PINDigits: View {
    let pin: String
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 72

    var body: some View {
        Text(pin)
            .font(.system(size: size, weight: .semibold))
            .monospacedDigit()
            .tracking(size * 0.16)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }
}
