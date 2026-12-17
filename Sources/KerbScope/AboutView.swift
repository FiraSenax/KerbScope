import AppKit
import KerbScopeCore
import SwiftUI

enum Project {
    static let developer = URL(string: "https://github.com/FiraSenax")!
    static let repository = developer.appendingPathComponent("KerbScope")
    static let releases = repository.appendingPathComponent("releases")
    static let guide = repository.appendingPathComponent("blob/main/docs/usage.md")
    static let license = repository.appendingPathComponent("blob/main/LICENSE")
}

@MainActor
struct ProjectHeader: View {
    let iconSize: CGFloat
    private let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        .flatMap(UpdatePolicy.releaseVersion(forBuild:))

    var body: some View {
        VStack(spacing: 5) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: iconSize, height: iconSize).accessibilityHidden(true)
            Text("KerbScope").font(.title.bold())
            Text(version.map { "Version \($0)" } ?? "Development build").foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text("Created by")
                Link("Sven Frank (@FiraSenax)", destination: Project.developer)
            }
        }
    }
}

@MainActor
struct AboutView: View {
    var body: some View {
        VStack(spacing: 18) {
            ProjectHeader(iconSize: 96)
            Text("Inspect Kerberos tickets and troubleshoot Platform\u{00a0}SSO from the menu bar.")
                .multilineTextAlignment(.center)
            Link(destination: Project.repository) {
                Label("github.com/FiraSenax/KerbScope", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(.borderedProminent)
            Divider()
            HStack(spacing: 22) {
                Link("User Guide", destination: Project.guide)
                Link("Releases", destination: Project.releases)
                Link("MIT License", destination: Project.license)
            }
        }
        .padding(24)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
    }
}
