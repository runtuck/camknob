// Update check helpers: version parsing, GitHub release parsing and the release-signature check. Pure, tested.

import CryptoKit
import Foundation

struct Version: Comparable, Equatable, Sendable, CustomStringConvertible {
    let major: Int, minor: Int, patch: Int

    init?(_ string: String) {
        var s = string.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") { s.removeFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 6, p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p) else { return nil }
            nums.append(n)
        }
        major = nums[0]; minor = nums[1]; patch = nums[2]
    }

    static func < (a: Version, b: Version) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }

    var description: String { "\(major).\(minor).\(patch)" }
}

struct ReleaseInfo: Equatable, Sendable {
    let version: Version
    let pageURL: URL
    let zipURL: URL
    let checksumURL: URL
    let signatureURL: URL
}

enum ReleaseCheck {
    static let apiURL = URL(string: "https://api.github.com/repos/runtuck/camknob/releases/latest")!
    static let downloadPrefix = "https://github.com/runtuck/camknob/releases/download/"
    static let pagePrefix = "https://github.com/runtuck/camknob/releases/"
    static let releasesPage = URL(string: "https://github.com/runtuck/camknob/releases")!

    /// Parses GitHub's latest-release JSON. Only accepts a plain vX.Y.Z tag, the expected asset names and
    /// download links inside this repository's releases.
    static func parse(_ data: Data) -> ReleaseInfo? {
        guard data.count < 2_000_000,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String, tag.hasPrefix("v"),
              let version = Version(tag),
              (json["draft"] as? Bool) != true, (json["prerelease"] as? Bool) != true,
              let page = json["html_url"] as? String, page.hasPrefix(pagePrefix), let pageURL = URL(string: page),
              let assets = json["assets"] as? [[String: Any]]
        else { return nil }
        let zipName = "Camknob-\(version).zip"
        func url(named name: String) -> URL? {
            guard let asset = assets.first(where: { ($0["name"] as? String) == name }),
                  let link = asset["browser_download_url"] as? String,
                  link == downloadPrefix + "v\(version)/" + name
            else { return nil }
            return URL(string: link)
        }
        guard let zip = url(named: zipName), let sum = url(named: zipName + ".sha256"),
              let sig = url(named: zipName + ".sig") else { return nil }
        return ReleaseInfo(version: version, pageURL: pageURL, zipURL: zip, checksumURL: sum, signatureURL: sig)
    }

    /// The maintainer's release signing key (Ed25519). Updates are only installed when their signature checks
    /// out against it, so a release swapped on GitHub by someone else is refused. See tools/sign_release.swift.
    static let publicKey = "wcanXhzXMp9ILk0M1oJrlXaJ9xy4WLUM6qlXiRYQWIE="

    /// What a release signature covers: the zip's name (so its version) and its SHA-256.
    static func signedMessage(fileName: String, sha256: String) -> Data {
        Data("camknob-release-v1\n\(fileName)\n\(sha256.lowercased())\n".utf8)
    }

    static func verifySignature(_ signatureText: String, fileName: String, sha256: String, publicKey: String = publicKey) -> Bool {
        guard signatureText.utf8.count < 512,
              let sig = Data(base64Encoded: signatureText.trimmingCharacters(in: .whitespacesAndNewlines)),
              let keyData = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else { return false }
        return key.isValidSignature(sig, for: signedMessage(fileName: fileName, sha256: sha256))
    }

    /// Hosts a download may be redirected to.
    static let allowedHosts: Set<String> = ["github.com", "api.github.com", "objects.githubusercontent.com",
                                            "release-assets.githubusercontent.com"]

    static func isAllowedRedirect(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return allowedHosts.contains(host)
    }

    /// Reads a `shasum -a 256` line ("<64 hex>  Camknob-1.0.0.zip") and returns the lowercase hash.
    static func checksum(from text: String, fileName: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            let hash = parts[0].lowercased()
            let name = parts[1].hasPrefix("*") ? String(parts[1].dropFirst()) : String(parts[1])
            guard name == fileName, hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { continue }
            return hash
        }
        return nil
    }

    static func isDue(lastCheck: Date?, now: Date, interval: TimeInterval = 86_400) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval || lastCheck > now
    }
}
