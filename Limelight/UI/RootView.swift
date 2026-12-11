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
    @State private var hosts = HostStore()
    @State private var settings = SettingsStore()
    @State private var router = AppRouter()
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
        .sheet(item: $hosts.pairing) { _ in
            PairingSheet()
                .environment(hosts)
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
            hosts.startDiscovery()
            openPendingShortcut()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { _ in
            hosts.stopDiscovery()
        }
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
                .defaultVisibility(.hidden, for: .tabBar)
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
