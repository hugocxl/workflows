// Writes the signed update feed (update.json, schema 1) of a paid Mac app from its release DMG.
//
//   swift scripts/update-feed.swift write <appID> <version> <dmg> <output>
//       Mounts the DMG read-only, reads the single app inside (bundle identifier, minimum macOS,
//       signing team) and writes the feed, signed with UPDATE_SIGNING_KEY: the app's Ed25519
//       private key, raw 32 bytes, base64 (hugocxl/workflows scripts/sync-apple-secrets.sh).
//   swift scripts/update-feed.swift verify <appID> <update.json> <public-key>
//       Checks a feed's signature against a base64 raw Ed25519 public key.
//   swift scripts/update-feed.swift self-test
//       Signs a feed for a throwaway DMG with a throwaway key and verifies it.
//
// Signed message, UTF-8, joined by "\n": "<appID>-update-1", version, url, sha256, size,
// minimumSystemVersion (empty when the app declares none).
//
// reusable-release-macos.yml carries a copy of this file, because a called workflow can't read
// the files of its own repository; scripts/embed-update-feed.py keeps the copy identical.
import CryptoKit
import Foundation
import Security

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw Failure(message()) }
}

func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
}

@discardableResult
func run(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    try require(
        process.terminationStatus == 0,
        "\(URL(fileURLWithPath: tool).lastPathComponent) \(arguments.first ?? "") failed: \(text)")
    return text
}

struct Bundle {
    let identifier: String
    let minimum: String
    let team: String?
}

/// Reads the single app of a DMG from a read-only mount that is gone when this returns.
func readBundle(dmg: URL) throws -> Bundle {
    let mount = FileManager.default.temporaryDirectory
        .appendingPathComponent("update-feed-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: mount) }
    try run(
        "/usr/bin/hdiutil",
        ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, dmg.path])
    defer {
        if (try? run("/usr/bin/hdiutil", ["detach", mount.path])) == nil {
            _ = try? run("/usr/bin/hdiutil", ["detach", "-force", mount.path])
        }
    }
    let apps = try FileManager.default.contentsOfDirectory(atPath: mount.path)
        .filter { $0.hasSuffix(".app") }
    try require(apps.count == 1, "The DMG must hold exactly one app; found \(apps.count)")
    let app = mount.appendingPathComponent(apps[0])
    let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
    guard
        let info = try PropertyListSerialization.propertyList(from: plist, format: nil)
            as? [String: Any],
        let identifier = info["CFBundleIdentifier"] as? String
    else { throw Failure("\(apps[0]) has no bundle identifier") }

    var team: String?
    var code: SecStaticCode?
    if SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code {
        var signing: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        if SecCodeCopySigningInformation(code, flags, &signing) == errSecSuccess {
            team = (signing as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        }
    }
    return Bundle(
        identifier: identifier, minimum: info["LSMinimumSystemVersion"] as? String ?? "",
        team: team)
}

func downloadURL(appID: String, version: String) -> String {
    "https://api.hugocxl.com/v1/downloads/\(appID)/\(version)"
}

func signedMessage(
    appID: String, version: String, url: String, sha256: String, size: Int, minimum: String
) -> Data {
    Data(["\(appID)-update-1", version, url, sha256, String(size), minimum]
        .joined(separator: "\n").utf8)
}

func privateKey(base64: String) throws -> Curve25519.Signing.PrivateKey {
    let text = base64.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw = Data(base64Encoded: text),
        let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { throw Failure("UPDATE_SIGNING_KEY must be a base64 raw Ed25519 private key") }
    return key
}

/// The feed's bytes. Every value is checked against a pattern that needs no JSON escaping.
func feed(
    appID: String, version: String, dmg: URL, key: Curve25519.Signing.PrivateKey,
    requireTeam: Bool = true
) throws -> Data {
    try require(matches(appID, "[a-z][a-z0-9-]*"), "Invalid app id \"\(appID)\"")
    try require(
        matches(version, #"[0-9]+\.[0-9]+\.[0-9]+(-beta\.[1-9][0-9]*)?"#),
        "The feed needs an X.Y.Z or X.Y.Z-beta.N version, not \"\(version)\"")
    try require(dmg.pathExtension == "dmg", "\(dmg.lastPathComponent) is not a .dmg")
    let size = try dmg.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    try require(size > 0 && size <= 4 * 1024 * 1024 * 1024, "Invalid DMG size \(size)")
    let file = try FileHandle(forReadingFrom: dmg)
    defer { try? file.close() }
    var hash = SHA256()
    while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
        hash.update(data: data)
    }
    let sha256 = hash.finalize().map { String(format: "%02x", $0) }.joined()

    let bundle = try readBundle(dmg: dmg)
    try require(
        matches(bundle.identifier, "[A-Za-z0-9.-]+"),
        "Unexpected bundle identifier \"\(bundle.identifier)\"")
    try require(
        bundle.minimum.isEmpty || matches(bundle.minimum, #"[0-9]+(\.[0-9]+){0,2}"#),
        "Unexpected LSMinimumSystemVersion \"\(bundle.minimum)\"")
    if let team = bundle.team {
        try require(matches(team, "[A-Z0-9]{10}"), "Unexpected team identifier \"\(team)\"")
    } else {
        try require(!requireTeam, "The app in the DMG is not signed by a team")
    }

    let url = downloadURL(appID: appID, version: version)
    let message = signedMessage(
        appID: appID, version: version, url: url, sha256: sha256, size: size,
        minimum: bundle.minimum)
    let signature = try key.signature(for: message).base64EncodedString()
    var lines = [
        "{",
        "  \"schema\": 1,",
        "  \"version\": \"\(version)\",",
        "  \"bundleIdentifier\": \"\(bundle.identifier)\",",
        "  \"teamID\": \(bundle.team.map { "\"\($0)\"" } ?? "null"),",
    ]
    if !bundle.minimum.isEmpty {
        lines.append("  \"minimumSystemVersion\": \"\(bundle.minimum)\",")
    }
    lines += [
        "  \"platforms\": {",
        "    \"macos-aarch64\": {",
        "      \"url\": \"\(url)\",",
        "      \"sha256\": \"\(sha256)\",",
        "      \"size\": \(size)",
        "    }",
        "  },",
        "  \"signature\": \"\(signature)\"",
        "}",
    ]
    return Data((lines.joined(separator: "\n") + "\n").utf8)
}

/// Checks a feed the way an app does: the signature covers the values the feed itself carries.
func verify(appID: String, feed: Data, publicKey: String) throws {
    guard let raw = Data(base64Encoded: publicKey),
        let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    else { throw Failure("The public key must be a base64 raw Ed25519 public key") }
    guard let object = try JSONSerialization.jsonObject(with: feed) as? [String: Any],
        object["schema"] as? Int == 1,
        let version = object["version"] as? String,
        let asset = (object["platforms"] as? [String: Any])?["macos-aarch64"] as? [String: Any],
        let url = asset["url"] as? String,
        let sha256 = asset["sha256"] as? String,
        let size = asset["size"] as? Int,
        let signature = (object["signature"] as? String).flatMap({ Data(base64Encoded: $0) })
    else { throw Failure("Not a signed schema 1 feed") }
    try require(
        url == downloadURL(appID: appID, version: version),
        "The feed's url is not \(downloadURL(appID: appID, version: version))")
    let message = signedMessage(
        appID: appID, version: version, url: url, sha256: sha256, size: size,
        minimum: object["minimumSystemVersion"] as? String ?? "")
    try require(key.isValidSignature(signature, for: message), "The feed's signature is not valid")
}

func selfTest() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("update-feed-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let key = Curve25519.Signing.PrivateKey()
    let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
    var checks = 0
    func check(_ condition: Bool, _ what: String) throws {
        try require(condition, "self-test: \(what)")
        checks += 1
    }
    func rejected(_ what: String, _ body: () throws -> Void) throws {
        var failed = false
        do { try body() } catch { failed = true }
        try check(failed, "\(what) must be rejected")
    }

    func makeDMG(_ name: String, minimum: String?, apps: Int = 1) throws -> URL {
        let volume = root.appendingPathComponent("\(name)-volume")
        for index in 0..<apps {
            let contents = volume.appendingPathComponent("Sample\(index).app/Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            var info: [String: Any] = ["CFBundleIdentifier": "com.hugocxl.sample"]
            info["LSMinimumSystemVersion"] = minimum
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        }
        let dmg = root.appendingPathComponent("\(name).dmg")
        try run(
            "/usr/bin/hdiutil",
            ["create", "-quiet", "-volname", "Sample", "-srcfolder", volume.path, "-format", "UDZO",
             dmg.path])
        return dmg
    }

    // A release feed: every field, the contract's message, and a signature the public key accepts.
    let dmg = try makeDMG("Sample", minimum: "27.0")
    let data = try feed(
        appID: "sample", version: "1.2.3-beta.45", dmg: dmg, key: key, requireTeam: false)
    let text = String(decoding: data, as: UTF8.self)
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    let asset = (object["platforms"] as? [String: Any])?["macos-aarch64"] as? [String: Any] ?? [:]
    let bytes = try Data(contentsOf: dmg)
    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    try check(object["schema"] as? Int == 1, "schema is 1")
    try check(object["version"] as? String == "1.2.3-beta.45", "version")
    try check(object["bundleIdentifier"] as? String == "com.hugocxl.sample", "bundle identifier")
    try check(object["teamID"] is NSNull, "an unsigned app has a null team")
    try check(object["minimumSystemVersion"] as? String == "27.0", "minimum macOS")
    try check(
        asset["url"] as? String == "https://api.hugocxl.com/v1/downloads/sample/1.2.3-beta.45",
        "download url")
    try check(asset["sha256"] as? String == digest, "sha256 of the DMG")
    try check(asset["size"] as? Int == bytes.count, "size of the DMG")
    try check(!text.contains("\\/"), "the url is written without escapes")
    let expected =
        "sample-update-1\n1.2.3-beta.45\nhttps://api.hugocxl.com/v1/downloads/sample/1.2.3-beta.45\n"
        + "\(digest)\n\(bytes.count)\n27.0"
    let signature = Data(base64Encoded: object["signature"] as? String ?? "") ?? Data()
    try check(
        key.publicKey.isValidSignature(signature, for: Data(expected.utf8)),
        "the signature covers the contract's message")
    try verify(appID: "sample", feed: data, publicKey: publicKey)
    checks += 1

    // The key travels as base64 of its raw bytes, as the repository secret holds it.
    let decoded = try privateKey(base64: key.rawRepresentation.base64EncodedString() + "\n")
    try check(decoded.publicKey.rawRepresentation == key.publicKey.rawRepresentation, "key decoding")
    try rejected("a key that is not 32 raw bytes") { _ = try privateKey(base64: "bm90IGEga2V5") }

    // Anything changed after signing, another app's id or another key fails verification.
    for (from, to) in [
        ("1.2.3-beta.45", "1.2.3-beta.46"), (digest, String(digest.reversed())),
        ("\"size\": \(bytes.count)", "\"size\": \(bytes.count + 1)"), ("27.0", "26.0"),
    ] {
        let tampered = Data(text.replacingOccurrences(of: from, with: to).utf8)
        try check(tampered != data, "the tampering of \(from) changes the feed")
        try rejected("a feed with \(from) changed") {
            try verify(appID: "sample", feed: tampered, publicKey: publicKey)
        }
    }
    try rejected("a feed checked as another app") {
        try verify(appID: "other", feed: data, publicKey: publicKey)
    }
    try rejected("a feed checked with another key") {
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        try verify(appID: "sample", feed: data, publicKey: other.base64EncodedString())
    }

    // An app without LSMinimumSystemVersion: the field is left out and signed as empty.
    let bare = try makeDMG("Bare", minimum: nil)
    let bareData = try feed(appID: "sample", version: "1.2.3", dmg: bare, key: key, requireTeam: false)
    let bareObject = try JSONSerialization.jsonObject(with: bareData) as? [String: Any] ?? [:]
    try check(bareObject["minimumSystemVersion"] == nil, "no minimum macOS when the app has none")
    try verify(appID: "sample", feed: bareData, publicKey: publicKey)
    checks += 1

    // What a release refuses.
    try rejected("an app that no team signed") {
        _ = try feed(appID: "sample", version: "1.2.3", dmg: dmg, key: key)
    }
    try rejected("a version that is not X.Y.Z or X.Y.Z-beta.N") {
        _ = try feed(appID: "sample", version: "1.2", dmg: dmg, key: key, requireTeam: false)
    }
    try rejected("an app id with other characters") {
        _ = try feed(appID: "Sample/1", version: "1.2.3", dmg: dmg, key: key, requireTeam: false)
    }
    let two = try makeDMG("Two", minimum: "27.0", apps: 2)
    try rejected("a DMG with two apps") {
        _ = try feed(appID: "sample", version: "1.2.3", dmg: two, key: key, requireTeam: false)
    }
    print("update-feed self-test: \(checks) checks passed")
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments.first {
    case "write" where arguments.count == 5:
        let secret = ProcessInfo.processInfo.environment["UPDATE_SIGNING_KEY"] ?? ""
        try require(!secret.isEmpty, "UPDATE_SIGNING_KEY is required")
        let data = try feed(
            appID: arguments[1], version: arguments[2], dmg: URL(fileURLWithPath: arguments[3]),
            key: privateKey(base64: secret))
        try data.write(to: URL(fileURLWithPath: arguments[4]), options: .atomic)
    case "verify" where arguments.count == 4:
        try verify(
            appID: arguments[1], feed: Data(contentsOf: URL(fileURLWithPath: arguments[2])),
            publicKey: arguments[3])
        print("The signature is valid")
    case "self-test" where arguments.count == 1:
        try selfTest()
    default:
        throw Failure(
            "usage: update-feed.swift write <appID> <version> <dmg> <output> | "
                + "verify <appID> <update.json> <public-key> | self-test")
    }
} catch {
    FileHandle.standardError.write(Data("update feed: \(error)\n".utf8))
    exit(1)
}
