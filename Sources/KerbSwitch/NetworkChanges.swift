import Foundation
import KerbSwitchCore
import SystemConfiguration

/// Subscribe only to change notifications. Never request network addresses, SSIDs or VPN settings.
@MainActor
final class NetworkChanges: NSObject {
    private var store: SCDynamicStore?
    private var debounce: Task<Void, Never>?
    private var vpnChanged = false
    private let handler: (ObservationSource) -> Void
    var active: Bool { store != nil }

    init(handler: @escaping (ObservationSource) -> Void) {
        self.handler = handler
        super.init()
        let vpn = ["PPP", "IPSec", "VPN"]
        let callback: SCDynamicStoreCallBack = { _, changedKeys, _ in
            let keys = changedKeys as? [String] ?? []
            let vpn = keys.contains { $0.hasPrefix("State:/Network/Service/") }
            NotificationCenter.default.post(name: .networkRouteChanged, object: vpn)
        }
        guard let store = SCDynamicStoreCreate(nil, "KerbSwitch" as CFString, callback, nil) else { return }
        let ip = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]
        let services = vpn.map { "State:/Network/Service/[^/]+/" + $0 }
        guard SCDynamicStoreSetNotificationKeys(store, ip as CFArray, services as CFArray),
              SCDynamicStoreSetDispatchQueue(store, .main) else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)),
                                               name: .networkRouteChanged, object: nil)
        self.store = store
    }

    deinit {
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
    }

    @objc private func changed(_ note: Notification) {
        vpnChanged = vpnChanged || (note.object as? Bool == true)
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            guard let self else { return }
            self.handler(self.vpnChanged ? .vpn : .network)
            self.vpnChanged = false
        }
    }
}

private extension Notification.Name {
    static let networkRouteChanged = Notification.Name("KerbSwitch.networkRouteChanged")
}
