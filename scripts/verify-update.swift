// Public verification of the signed checksums, feed and archive. No SDK or keychain required.
import CryptoKit
import Foundation

func require(_ condition: Bool, _ message: String) {
    guard condition else {
        FileHandle.standardError.write(Data("Release verification failed. \(message)\n".utf8))
        exit(1)
    }
}

func read(_ name: String) throws -> Data {
    let url = URL(fileURLWithPath: name)
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    require(values.isRegularFile == true && values.isSymbolicLink == false, "Invalid release file.")
    return try Data(contentsOf: url)
}

func verify(version: String, revision: String, publicKey: String) throws {
    let release = #/((?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))(?:-rc\.([1-9][0-9]{0,2}))?/#
    guard version.utf8.count <= 64, let match = version.wholeMatch(of: release),
          match.1.split(separator: ".").allSatisfy({ UInt64($0) != nil }),
          revision.wholeMatch(of: #/[a-f0-9]{40}/#) != nil else { throw CocoaError(.fileReadCorruptFile) }
    let build = String(match.1) + (match.2.map { "fc\($0)" } ?? "")
    if let candidate = match.2 { require(UInt8(candidate) != nil, "Invalid release candidate number.") }
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: publicKey) ?? Data())
    let manifest = try read("SHA256SUMS.txt")
    let signature = String(decoding: try read("SHA256SUMS.txt.sig"), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let payload = Data("KerbScope release checksums v1\nv\(version)\n".utf8) + manifest
    require(key.isValidSignature(Data(base64Encoded: signature) ?? Data(), for: payload), "Invalid checksum signature.")
    let names = ["KerbScope.dmg", "KerbScope.zip", "KerbScope.cdx.json", "SOURCE_COMMIT.txt",
                 "THIRD_PARTY_LICENSES.txt", "appcast.xml"]
    let expected = try names.map { name -> String in
        let hash = SHA256.hash(data: try read(name)).map { String(format: "%02x", $0) }.joined()
        return "\(hash)  \(name)\n"
    }.joined()
    require(manifest == Data(expected.utf8), "Files differ from signed manifest.")
    let source = try read("SOURCE_COMMIT.txt")
    require(source == Data("\(revision)\n".utf8), "Wrong source revision.")

    let xml = try read("appcast.xml")
    let marker = Data("<!-- sparkle-signatures:\n".utf8)
    guard let split = xml.range(of: marker, options: .backwards) else { throw CocoaError(.fileReadCorruptFile) }
    let body = xml[..<split.lowerBound]
    let trailer = String(decoding: xml[split.upperBound...], as: UTF8.self).components(separatedBy: "\n")
    require(trailer.count == 4 && trailer[0].hasPrefix("edSignature: ") && trailer[1] == "length: \(body.count)"
            && trailer[2] == "-->" && trailer[3].isEmpty, "Invalid Sparkle signature block.")
    let feedSignature = Data(base64Encoded: String(trailer[0].dropFirst("edSignature: ".count))) ?? Data()
    require(key.isValidSignature(feedSignature, for: body), "Invalid appcast signature.")
    let doc = try XMLDocument(data: body, options: .nodeLoadExternalEntitiesNever)
    func element(_ parent: XMLElement?, _ name: String) throws -> XMLElement {
        let children = parent?.children?.compactMap { $0 as? XMLElement }.filter { $0.name == name } ?? []
        guard children.count == 1, let child = children.first else { throw CocoaError(.fileReadCorruptFile) }
        return child
    }
    let channel = try element(doc.rootElement(), "channel")
    let item = try element(channel, "item")
    let bundle = try element(channel, "sparkle:bundleIdentifier").stringValue
    let feedVersion = try element(item, "sparkle:version").stringValue
    let shortVersion = try element(item, "sparkle:shortVersionString").stringValue
    let minimum = try element(item, "sparkle:minimumSystemVersion").stringValue
    let channels = item.children?.compactMap { $0 as? XMLElement }.filter { $0.localName == "channel" } ?? []
    if match.2 == nil {
        require(channels.isEmpty, "Stable release has a channel.")
    } else {
        require(channels.count == 1 && channels[0].name == "sparkle:channel" && channels[0].stringValue == "rc"
                && channels[0].uri == "http://www.andymatuschak.org/xml-namespaces/sparkle",
                "Missing or incorrect release candidate channel.")
    }
    require(bundle == "io.github.kerbswitch" && feedVersion == build && shortVersion == version && minimum == "13.0",
            "Wrong appcast identifier, version or system requirement.")
    let file = try element(item, "enclosure")
    let archive = try read("KerbScope.zip")
    let url = "https://github.com/FiraSenax/KerbScope/releases/download/v\(version)/KerbScope.zip"
    require(file.attribute(forName: "url")?.stringValue == url && (1...50*1024*1024).contains(archive.count)
            && file.attribute(forName: "length")?.stringValue == String(archive.count), "Invalid archive reference.")
    let zipSignature = Data(base64Encoded: file.attribute(forName: "sparkle:edSignature")?.stringValue ?? "") ?? Data()
    require(key.isValidSignature(zipSignature, for: archive), "Invalid archive signature.")
}

let args = CommandLine.arguments
require(args.count == 4, "Expected version, commit and public key.")
do {
    try verify(version: args[1], revision: args[2], publicKey: args[3])
    print("Verified KerbScope \(args[1]), its release files and Sparkle signatures.")
} catch {
    require(false, "Invalid release data or public key.")
}
