// Signs a release zip so Camknob's updater can tell it came from the maintainer, not just from GitHub.
//
//   swift tools/sign_release.swift generate            create the key (once) and print the public key
//   swift tools/sign_release.swift sign <zip> <sha256>  write <zip>.sig
//
// The private key is read from $CAMKNOB_SIGNING_KEY (base64) or ~/.config/runtuck/camknob-signing.key.
// Never commit it. The public key is ReleaseCheck.publicKey in Source/ReleaseCheck.swift.

import CryptoKit
import Foundation

let keyFile = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/runtuck/camknob-signing.key")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func loadKey() -> Curve25519.Signing.PrivateKey {
    let text: String
    if let env = ProcessInfo.processInfo.environment["CAMKNOB_SIGNING_KEY"], !env.isEmpty {
        text = env
    } else if let file = try? String(contentsOf: keyFile, encoding: .utf8) {
        text = file
    } else {
        fail("No signing key: set CAMKNOB_SIGNING_KEY or create \(keyFile.path) with `generate`.")
    }
    guard let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("The signing key is not valid.") }
    return key
}

/// Must match ReleaseCheck.signedMessage in Source/ReleaseCheck.swift.
func message(fileName: String, sha256: String) -> Data {
    Data("camknob-release-v1\n\(fileName)\n\(sha256.lowercased())\n".utf8)
}

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "generate":
    if FileManager.default.fileExists(atPath: keyFile.path) { fail("\(keyFile.path) already exists; not replacing it.") }
    let key = Curve25519.Signing.PrivateKey()
    try FileManager.default.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    guard FileManager.default.createFile(atPath: keyFile.path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                                         attributes: [.posixPermissions: 0o600]) else { fail("couldn't write \(keyFile.path)") }
    print("Private key: \(keyFile.path) (back it up somewhere safe)")
    print("Public key:  \(key.publicKey.rawRepresentation.base64EncodedString())")
case "public":
    print(loadKey().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    let rest = Array(args.dropFirst())
    guard rest.count == 2 else { fail("usage: sign <zip> <sha256 hex>") }
    let zip = URL(fileURLWithPath: rest[0])
    // Hash the zip here too, so a stale or wrong checksum is never signed.
    let actual = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
    guard actual == rest[1].lowercased() else { fail("sha256 doesn't match \(zip.lastPathComponent)") }
    let signature = try loadKey().signature(for: message(fileName: zip.lastPathComponent, sha256: actual))
    try Data(signature.base64EncodedString().utf8).write(to: URL(fileURLWithPath: zip.path + ".sig"))
    print("Signed \(zip.lastPathComponent)")
default:
    fail("usage: sign_release.swift generate | public | sign <zip> <sha256>")
}
