import SwiftUI

/// First run: what Moonlight does, why it needs the local network, then finding and pairing a PC.
struct OnboardingView: View {
    enum Page {
        case welcome, network, findPC, done
    }

    @Environment(HostStore.self) private var hosts
    let finish: () -> Void

    @State private var page = Page.welcome
    @State private var address = ""
    @State private var isAdding = false
    @State private var addError: String?

    var body: some View {
        ZStack {
            // A full-screen cover is see-through on tvOS
            Color.black.ignoresSafeArea()
            switch page {
            case .welcome: welcome
            case .network: network
            case .findPC: findPC
            case .done: done
            }
        }
        .animation(.smooth, value: page)
        .tint(.moonlightAccent)
        .sheet(item: Bindable(hosts).pairing) { _ in
            PairingSheet()
                .environment(hosts)
        }
        .onChange(of: hosts.pairing?.phase) { _, phase in
            if phase == .paired {
                page = .done
            }
        }
    }

    // MARK: Pages

    private var welcome: some View {
        OnboardingPage(
            symbol: "moon.stars.fill",
            title: "Welcome to Moonlight",
            message: "Play the games on your PC from this device, at home or away."
        ) {
            VStack(alignment: .leading, spacing: 18) {
                FeatureRow(symbol: "gamecontroller.fill", title: "Your whole library", detail: "Every game from every PC, in one place.")
                FeatureRow(symbol: "bolt.fill", title: "Stream profiles", detail: "Different quality for Wi-Fi at home and on the go.")
                FeatureRow(symbol: "keyboard", title: "Touch, controller or keyboard", detail: "Use what you have, and open the stream menu any time.")
            }
        } actions: {
            Button { page = .network } label: { WideLabel("Continue") }
                .prominentButtonStyle()
        }
    }

    private var network: some View {
        OnboardingPage(
            symbol: "wifi",
            title: "Find PCs on Your Network",
            message: "Moonlight looks for PCs running Sunshine or GeForce Experience on your local network. You'll be asked to allow this next."
        ) {
            EmptyView()
        } actions: {
            Button {
                hosts.isDiscoveryAllowed = true
                hosts.startDiscovery()
                page = .findPC
            } label: {
                WideLabel("Continue")
            }
            .prominentButtonStyle()
        }
    }

    private var findPC: some View {
        OnboardingPage(
            symbol: "desktopcomputer",
            title: "Pair a PC",
            message: "Pick your PC. Moonlight then shows a PIN to enter in Sunshine's web UI."
        ) {
            VStack(spacing: 10) {
                let found = hosts.hosts.filter { $0.status == .online }
                if found.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Looking for PCs…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(.background.secondary, in: .rect(cornerRadius: 14, style: .continuous))
                } else {
                    ForEach(found) { host in
                        Button {
                            if host.isPaired {
                                page = .done
                            } else {
                                hosts.pair(host.id)
                            }
                        } label: {
                            HStack {
                                Label(host.name, systemImage: "desktopcomputer")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(host.isPaired ? "Paired" : "Pair")
                                    .foregroundStyle(Color.moonlightAccent)
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 56)
                            .background(.background.secondary, in: .rect(cornerRadius: 14, style: .continuous))
                            .contentShape(.rect)
                        }
                        .rowButtonStyle()
                    }
                }

                HStack(spacing: 8) {
                    TextField("Or type its address", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(add)
                        #if os(iOS)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 48)
                        .background(.background.secondary, in: .rect(cornerRadius: 14, style: .continuous))
                        #endif
                    Button(action: add) {
                        if isAdding {
                            ProgressView()
                        } else {
                            Text("Add")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isAdding)
                }
                .padding(.top, 6)

                if let addError {
                    Text(addError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } actions: {
            Button("Set Up Later", action: finish)
                .buttonStyle(.borderless)
        }
    }

    private var done: some View {
        OnboardingPage(
            symbol: "checkmark.circle.fill",
            title: "You're All Set",
            message: "Your games are in Library. Swipe from the left edge or tap the handle at the top while playing to open the stream menu."
        ) {
            EmptyView()
        } actions: {
            Button(action: finish) { WideLabel("Start Playing") }
                .prominentButtonStyle()
        }
    }

    private func add() {
        guard !isAdding, !address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isAdding = true
        addError = nil
        Task {
            let before = Set(hosts.hosts.map(\.id))
            addError = await hosts.addHost(address: address)
            isAdding = false
            if addError == nil, let added = hosts.hosts.first(where: { !before.contains($0.id) }), !added.isPaired {
                hosts.pair(added.id)
            }
        }
    }
}

/// A first-run page: a symbol, a title and message, its content and its buttons.
private struct OnboardingPage<Content: View, Actions: View>: View {
    #if os(tvOS)
    static var contentWidth: CGFloat { 900 }
    static var buttonWidth: CGFloat { 560 }
    #else
    static var contentWidth: CGFloat { 480 }
    static var buttonWidth: CGFloat { 360 }
    #endif

    let symbol: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 14) {
                        Image(systemName: symbol)
                            .font(.system(size: 56, weight: .medium))
                            .foregroundStyle(Color.moonlightAccent)
                            .frame(height: 64)
                            .accessibilityHidden(true)
                        Text(title)
                            .font(.largeTitle.weight(.bold))
                            .multilineTextAlignment(.center)
                        Text(message)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    content
                }
                .frame(maxWidth: Self.contentWidth)
                .padding(.horizontal, 24)
                .padding(.top, 48)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack {
                actions
                    .controlSize(.large)
                    .frame(maxWidth: Self.buttonWidth)
            }
            .padding(24)
        }
        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
    }
}

private struct FeatureRow: View {
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(Color.moonlightAccent)
                #if os(tvOS)
                .frame(width: 72)
                #else
                .frame(width: 36)
                #endif
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WideLabel: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity)
    }
}
