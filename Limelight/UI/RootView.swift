import Combine
import SwiftUI
import UIKit

/// A PC to show in a navigation stack.
struct PCRoute: Hashable {
    let hostID: String
}

enum AppTab: Hashable {
    case home
    case library
    case settings
    case pc(String)
}

/// Which tab is showing and where each stack is.
@MainActor
@Observable
final class AppRouter {
    var tab: AppTab = .home
    var homePath = NavigationPath()
    var libraryPath = NavigationPath()
    var isAddingPC = false
    /// Set by a controller's Y button to start a library search.
    var isSearchRequested = false
    /// A PC to pair once the Add PC sheet has gone away.
    var pairAfterAdding: String?

    /// Shows a PC, on the Home tab, or in the sidebar on iPad.
    func show(pc hostID: String, sidebar: Bool) {
        if sidebar {
            tab = .pc(hostID)
        } else {
            tab = .home
            homePath = NavigationPath()
            homePath.append(PCRoute(hostID: hostID))
        }
    }
}

/// The app's root: Home, Library and Settings, with the PCs in the sidebar on iPad.
struct RootView: View {
    @State private var hosts: HostStore
    @State private var settings = SettingsStore()
    @State private var router = AppRouter()
    @State private var isOnboarding = false
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false

    init() {
        MoonlightTips.configure()
        let hosts = HostStore()
        if !UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") {
            if hosts.hosts.isEmpty {
                // Hold discovery until first run has explained the local network prompt
                hosts.isDiscoveryAllowed = false
                _isOnboarding = State(initialValue: true)
            } else {
                // Already set up before first run existed
                UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
            }
        }
        _hosts = State(initialValue: hosts)
    }
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        TabView(selection: $router.tab) {
            Tab("Home", systemImage: "house", value: AppTab.home) {
                NavigationStack(path: $router.homePath) {
                    HomeView()
                        .pcDestination()
                }
            }

            Tab("Library", systemImage: "square.grid.2x2", value: AppTab.library) {
                NavigationStack(path: $router.libraryPath) {
                    LibraryView()
                        .pcDestination()
                }
            }

            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView(store: settings, showsDoneButton: false)
            }

            // The tab bar can't hide these on iPhone, so only iPad gets them
            if UIDevice.current.userInterfaceIdiom == .pad {
                computersSection
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .controllerInputGoesToNavigator()
        .tint(.moonlightAccent)
        .environment(hosts)
        .environment(settings)
        .environment(router)
        .sheet(isPresented: $router.isAddingPC, onDismiss: {
            if let id = router.pairAfterAdding {
                router.pairAfterAdding = nil
                hosts.pair(id)
            }
        }) {
            AddPCSheet()
                .environment(hosts)
                .environment(router)
        }
        // First run pairs from its own sheet
        .sheet(item: isOnboarding ? .constant(nil) : $hosts.pairing) { _ in
            PairingSheet()
                .environment(hosts)
        }
        .sheet(item: $hosts.optionsGame) { game in
            GameOptionsSheet(game: game)
                .environment(hosts)
                .environment(settings)
        }
        .overlay(alignment: .top) {
            if let waking = hosts.waking {
                WakingCard(progress: waking) { hosts.cancelWake() }
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if let banner = hosts.banner {
                BannerView(message: banner) { hosts.banner = nil }
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: banner.id) {
                        try? await Task.sleep(for: .seconds(8))
                        withAnimation { hosts.banner = nil }
                    }
            }
        }
        .animation(.spring(duration: 0.4), value: hosts.banner?.id)
        .animation(.spring(duration: 0.4), value: hosts.waking)
        .fullScreenCover(isPresented: $isOnboarding) {
            OnboardingView {
                hasCompletedOnboarding = true
                hosts.isDiscoveryAllowed = true
                hosts.startDiscovery()
                isOnboarding = false
            }
            .environment(hosts)
        }
        .onAppear {
            ControllerNavigator.shared.start(router: router, hosts: hosts)
            HostStore.current = hosts
            if let gameID = HostStore.launchGameID {
                HostStore.launchGameID = nil
                hosts.playWhenReady(gameID: gameID)
            }
            hosts.profileName = { [settings] game in
                settings.refresh()
                return settings.streamingProfile(hostID: game.hostID, gameID: game.id)?.name
            }
            hosts.lowerBitrate = { [settings] game, kbps in
                settings.lowerBitrate(hostID: game.hostID, gameID: game.id, gameName: game.name, to: kbps)
            }
        }
        .alert(item: $hosts.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
        // scenePhase isn't reliable under a UIKit scene delegate, so follow the scene directly
        .onAppear {
            hosts.startDiscovery()
            openPendingShortcut()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
            // A Focus may have changed the stream profile while away
            settings.refresh()
            hosts.startDiscovery()
            openPendingShortcut()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { _ in
            hosts.stopDiscovery()
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: .openPCRequested)) { _ in
            openPendingShortcut()
        }
        #endif
    }

    private var computersSection: some TabContent<AppTab> {
        TabSection("Computers") {
            ForEach(hosts.hosts) { host in
                Tab(value: AppTab.pc(host.id)) {
                    NavigationStack {
                        PCDetailView(hostID: host.id)
                    }
                } label: {
                    Label(host.name, systemImage: "desktopcomputer")
                }
                #if os(iOS)
                .defaultVisibility(.hidden, for: .tabBar)
                #endif
            }
        }
        .sectionActions {
            Button {
                router.isAddingPC = true
            } label: {
                Label("Add PC", systemImage: "plus")
            }
        }
    }

    /// Opens the PC from a home screen quick action.
    private func openPendingShortcut() {
        guard let appDelegate = UIApplication.shared.delegate as? AppDelegate, let uuid = appDelegate.pcUuidToLoad else { return }
        appDelegate.pcUuidToLoad = nil
        let found = hosts.host(uuid) != nil
        if found {
            router.show(pc: uuid, sidebar: sizeClass == .regular)
        }
        appDelegate.shortcutCompletionHandler?(found)
        appDelegate.shortcutCompletionHandler = nil
    }
}

private extension View {
    func pcDestination() -> some View {
        navigationDestination(for: PCRoute.self) { route in
            PCDetailView(hostID: route.hostID)
        }
    }
}

/// Hosts RootView for the scene delegate.
@objc final class RootViewFactory: NSObject {
    @MainActor @objc static func makeRootViewController() -> UIViewController {
        UIHostingController(rootView: RootView())
    }
}

/// A message that slides in from the top, such as why a stream ended.
/// Shows a PC waking up, with how long it's been and a way to stop waiting.
private struct WakingCard: View {
    let progress: WakeProgress
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text("Waking \(progress.hostName)…")
                    .font(.subheadline.weight(.semibold))
                Group {
                    if let game = progress.game {
                        Text("\(game.name) starts when it's ready. \(elapsed)")
                    } else {
                        Text("This can take up to a minute. \(elapsed)")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
            Spacer(minLength: 0)
            Button("Cancel", action: cancel)
                .font(.subheadline.weight(.medium))
                #if os(iOS)
                .buttonStyle(.borderless)
                #endif
        }
        .padding(14)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: .rect(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
        .padding(.horizontal)
        .accessibilityElement(children: .contain)
    }

    private var elapsed: Text {
        Text(progress.started, style: .timer)
    }
}

private struct BannerView: View {
    let message: AlertMessage
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(message.title)
                    .font(.subheadline.weight(.semibold))
                Text(message.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss")
        }
        .padding(14)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: .rect(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
        .padding(.horizontal)
    }
}
