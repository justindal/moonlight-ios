import SwiftUI

/// First run: what's needed and why iOS asks about the local network, then finding and pairing a PC.
struct OnboardingView: View {
    enum Page {
        case welcome, findPC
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
            #if os(tvOS)
            Color.black.ignoresSafeArea()
            #else
            Color(.systemBackground).ignoresSafeArea()
            #endif
            switch page {
            case .welcome: welcome
            case .findPC: findPC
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
                hosts.pairing = nil
                finish()
            }
        }
    }

    // MARK: Pages

    private var welcome: some View {
        OnboardingPage(
            title: "Play your PC games here",
            message: "Moonlight streams games from your PC to this device, at home or away."
        ) {
            VStack(alignment: .leading, spacing: 24) {
                RequirementRow(title: "Sunshine on the PC", detail: "The free app that sends your games to Moonlight. GeForce Experience works too.") {
                    #if os(iOS)
                    Link("Get Sunshine", destination: URL(string: "https://github.com/LizardByte/Sunshine")!)
                    #endif
                }
                RequirementRow(title: "Access to your local network", detail: "You'll be asked to allow this next. Moonlight uses it to find your PC.") {
                    EmptyView()
                }
            }
        } actions: {
            Button {
                hosts.isDiscoveryAllowed = true
                hosts.startDiscovery()
                page = .findPC
            } label: {
                WideLabel("Find My PC")
            }
            .prominentButtonStyle()
        }
    }

    private var findPC: some View {
        OnboardingPage(
            title: "Choose your PC",
            message: "You'll get a PIN to enter in Sunshine on the PC."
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
                    .background(.background.secondary, in: .rect(cornerRadius: Metrics.panelRadius))
                } else {
                    ForEach(found) { host in
                        Button {
                            if host.isPaired {
                                finish()
                            } else {
                                hosts.pair(host.id)
                            }
                        } label: {
                            HStack {
                                Text(host.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(host.isPaired ? "Continue" : "Pair")
                                    .foregroundStyle(Color.moonlightAccent)
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 56)
                            .background(.background.secondary, in: .rect(cornerRadius: Metrics.panelRadius))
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
                        .background(.background.secondary, in: .rect(cornerRadius: Metrics.panelRadius))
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
                .secondaryButtonStyle()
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

/// A first-run page: a title and message, its content and its buttons.
private struct OnboardingPage<Content: View, Actions: View>: View {
    #if os(tvOS)
    static var contentWidth: CGFloat { 900 }
    static var buttonWidth: CGFloat { 560 }
    #else
    static var contentWidth: CGFloat { 480 }
    static var buttonWidth: CGFloat { 480 }
    #endif

    let title: LocalizedStringKey
    let message: LocalizedStringKey
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(title)
                            .font(.largeTitle.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(message)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    content
                }
                .frame(maxWidth: Self.contentWidth, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 72)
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

/// Something needed before the first stream, why, and where to get it.
private struct RequirementRow<Action: View>: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    @ViewBuilder let action: Action

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
            Text(detail)
                .foregroundStyle(.secondary)
            action
                .padding(.top, 4)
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
