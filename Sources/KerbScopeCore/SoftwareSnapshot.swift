import Foundation

/// Product names always come from the built-in catalog. No custom pins, identifiers,
/// paths or process strings survive a reading. These hints never authorize app launches.
public struct SoftwareSnapshot: Encodable, Equatable, Sendable {
    public struct Product: Encodable, Equatable, Sendable {
        public let name, category: String
        public let running: Bool
        /// nil for clients where we only check activity.
        public let installed: Bool?
    }

    private struct Target: Sendable {
        let name, category: String
        let bundleIDs: [String]

        init(_ name: String, _ category: String, _ bundleIDs: String...) {
            self.name = name
            self.category = category
            self.bundleIDs = bundleIDs
        }
    }

    // Top-level applications only. An extension, VPN service or login plug-in can
    // have a similar identifier and does not establish that its client is running.
    private static let targets = [
        Target(ClientActivity.loginClientName, "SSO", ClientActivity.loginClientID),
        Target("Microsoft Company Portal", "SSO", "com.microsoft.CompanyPortalMac"),
        Target("Okta Verify", "SSO", "com.okta.mobile"),
        Target("Workspace ONE Intelligent Hub", "SSO", "com.ws1.hub.mac", "com.vmware.hub.mac"),
        Target("Jamf Self Service+", "SSO", "com.jamf.selfserviceplus"),
        Target("Cisco Secure Client / AnyConnect", "VPN", "com.cisco.anyconnect.gui"),
        Target("GlobalProtect", "VPN", "com.paloaltonetworks.GlobalProtect.client"),
        Target("FortiClient", "VPN", "com.fortinet.FortiClient"),
        Target("Zscaler Client Connector", "VPN", "com.zscaler.zscaler"),
        Target("OpenVPN Connect", "VPN", "org.openvpn.client.app"),
        Target("Tailscale", "VPN", "io.tailscale.ipn.macos", "io.tailscale.ipn.macsys"),
        Target("WireGuard", "VPN", "com.wireguard.macos"),
        Target("Tunnelblick", "VPN", "net.tunnelblick.tunnelblick")
    ]

    public static let installationIDs = targets.flatMap(\.bundleIDs)
    public let scope = "Installation checks cover selected SSO and VPN apps. Running hints cannot confirm sign-in or a VPN connection."
    public let products: [Product]

    public init(activity: ClientActivity, installedBundleIDs: Set<String>) {
        let installed = Set(installedBundleIDs.map { $0.lowercased() })
        var matches: [Product] = []
        for target in Self.targets {
            let present = target.bundleIDs.contains { installed.contains($0.lowercased()) }
            let running = target.bundleIDs.contains(where: activity.includes(bundleID:))
                || (target.bundleIDs.contains(ClientActivity.loginClientID) && activity.loginClient)
            if running || present {
                matches.append(Product(name: target.name, category: target.category,
                                       running: running, installed: present))
            }
        }
        for profile in ClientProfile.allCases where activity.includes(profile.identity) {
            let category: String
            switch profile {
            case .safari, .chrome, .edge, .firefox: category = "Browser"
            case .windows, .sapGUI: category = "Application"
            }
            matches.append(Product(name: profile.rawValue, category: category, running: true, installed: nil))
        }
        products = matches
    }
}
