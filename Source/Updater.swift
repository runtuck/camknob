// Optional update check against GitHub Releases of runtuck/camknob, and the in-place update.
//
// This is Camknob's only network code. Automatic checks (once a day) can be switched off in Settings.

import AppKit
import CryptoKit
import Observation

@MainActor @Observable
final class Updater {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Version)
        case downloading
        case failed(String)
    }

    private(set) var state: State = .idle
    /// The last check was one you asked for (so the panel may say "Up to date" or show the error).
    private(set) var lastWasManual = false
    private(set) var latest: ReleaseInfo?
    @ObservationIgnored private let store: Store
    private(set) var lastCheck: Date? {
        get { store.settings.lastUpdateCheck }
        set { store.settings.lastUpdateCheck = newValue }
    }
    var automatic: Bool {
        get { store.settings.autoCheckUpdates }
        set {
            store.settings.autoCheckUpdates = newValue
            if newValue { checkIfDue() }
        }
    }

    #if SNAPSHOT
    let current = Version("1.0.1")!
    #else
    let current: Version = Version(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") ?? Version("0.0.0")!
    #endif
    @ObservationIgnored private var timer: Timer?

    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 300
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": "Camknob-Updater", "Accept": "application/vnd.github+json"]
        return URLSession(configuration: config, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    init(store: Store) {
        self.store = store
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        // The first automatic check waits a few minutes, so you can switch it off first if you like.
        DispatchQueue.main.asyncAfter(deadline: .now() + (store.settings.lastUpdateCheck == nil ? 300 : 30)) { [weak self] in self?.checkIfDue() }
    }

    #if SNAPSHOT
    func demo(_ state: State) { self.state = state }
    #endif

    var updateAvailable: Version? {
        if case .available(let v) = state { return v }
        return nil
    }

    func checkIfDue() {
        guard automatic, ReleaseCheck.isDue(lastCheck: lastCheck, now: Date()) else { return }
        check(manual: false)
    }

    /// Background checks never open a window: a result only shows in the panel and in Settings.
    func check(manual: Bool = true) {
        if state == .checking || state == .downloading { return }
        lastWasManual = manual
        state = .checking
        Task {
            do {
                var request = URLRequest(url: ReleaseCheck.apiURL)
                request.httpShouldHandleCookies = false
                let (data, response) = try await session.data(for: request)
                lastCheck = Date()
                guard data.count < 2_000_000 else { state = .failed("GitHub didn’t answer as expected."); return }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    state = (response as? HTTPURLResponse)?.statusCode == 404 ? .upToDate : .failed("GitHub didn’t answer as expected.")
                    return
                }
                guard let info = ReleaseCheck.parse(data) else { state = .failed("The latest release looks wrong, so it was ignored."); return }
                latest = info
                state = info.version > current ? .available(info.version) : .upToDate
            } catch {
                state = .failed("Couldn’t reach GitHub.")
            }
        }
    }

    func openReleasePage() {
        NSWorkspace.shared.open(latest?.pageURL ?? ReleaseCheck.releasesPage)
    }

    /// Downloads the release zip and its checksum, verifies both, swaps the app in place and relaunches.
    func update() {
        guard let info = latest, info.version > current, state != .downloading else { return }
        let appURL = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path) else {
            state = .failed("Camknob can’t replace itself in this folder. Download the new version from the release page.")
            return
        }
        state = .downloading
        Task {
            do {
                let (fresh, work) = try await download(info)
                do {
                    try install(fresh, replacing: appURL)
                } catch {
                    try? FileManager.default.removeItem(at: work)
                    throw error
                }
                try? FileManager.default.removeItem(at: work)
                relaunch(appURL)
            } catch let error as UpdateError {
                state = .failed(error.message)
            } catch {
                state = .failed("The update failed: \(error.localizedDescription)")
            }
        }
    }

    struct UpdateError: Error { let message: String }

    private func fetch(_ url: URL, limit: Int) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, ReleaseCheck.isAllowedRedirect(http.url),
              data.count < limit else { throw UpdateError(message: "A release file is missing or unexpected.") }
        return data
    }

    /// Downloads and checks an update. The zip must match its SHA-256 and that hash must carry the maintainer's
    /// Ed25519 signature; the app inside must be a real bundle with the right id, version and a valid signature
    /// with the hardened runtime. Returns the checked app inside a private work folder.
    private func download(_ info: ReleaseInfo) async throws -> (app: URL, work: URL) {
        let zipName = "Camknob-\(info.version).zip"
        let sumText = String(decoding: try await fetch(info.checksumURL, limit: 4096), as: UTF8.self)
        guard let expected = ReleaseCheck.checksum(from: sumText, fileName: zipName) else {
            throw UpdateError(message: "The release’s checksum file is unreadable.")
        }
        let sigText = String(decoding: try await fetch(info.signatureURL, limit: 512), as: UTF8.self)
        guard ReleaseCheck.verifySignature(sigText, fileName: zipName, sha256: expected) else {
            throw UpdateError(message: "The release isn’t signed by Camknob’s maintainer, so it was not installed.")
        }

        // A private folder (0700) for everything that follows.
        var template = Array((FileManager.default.temporaryDirectory.path + "/camknob-update-XXXXXX").utf8CString)
        guard let made = mkdtemp(&template) else { throw UpdateError(message: "Couldn’t make a folder for the update.") }
        let work = URL(fileURLWithPath: String(cString: made), isDirectory: true)
        do {
            let (tmpZip, zipResponse) = try await session.download(from: info.zipURL)
            guard let http = zipResponse as? HTTPURLResponse, http.statusCode == 200, ReleaseCheck.isAllowedRedirect(http.url) else {
                throw UpdateError(message: "The download failed.")
            }
            let zip = work.appendingPathComponent(zipName)
            try FileManager.default.moveItem(at: tmpZip, to: zip)
            let size = (try? FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? Int) ?? 0
            guard size > 0, size < 100_000_000 else { throw UpdateError(message: "The download has an unexpected size.") }
            guard try sha256(of: zip) == expected else {
                throw UpdateError(message: "The download doesn’t match its checksum, so it was not installed.")
            }
            let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
            try await run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
            // Exactly one top-level item, a real folder named Camknob.app, and no links pointing out of it.
            let top = try FileManager.default.contentsOfDirectory(atPath: unpacked.path).filter { $0 != "__MACOSX" }
            let app = unpacked.appendingPathComponent("Camknob.app")
            var isDir: ObjCBool = false
            guard top == ["Camknob.app"], (try? app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  FileManager.default.fileExists(atPath: app.path, isDirectory: &isDir), isDir.boolValue,
                  linksStayInside(app) else {
                throw UpdateError(message: "The download doesn’t contain a normal Camknob.app.")
            }
            guard let bundle = Bundle(url: app),
                  bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
                  (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) == info.version.description
            else { throw UpdateError(message: "The downloaded app isn’t the expected Camknob version.") }
            try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
            let signature = try await output("/usr/bin/codesign", ["-d", "--verbose=2", app.path])
            let flags = signature.split(separator: "\n").first(where: { $0.hasPrefix("CodeDirectory ") }) ?? ""
            guard flags.contains("(runtime)") || flags.contains(",runtime") else {
                throw UpdateError(message: "The downloaded app isn’t signed with the hardened runtime.")
            }
            // A release must be signed by the same certificate as the running copy (skipped for ad-hoc dev builds).
            let current = try await output("/usr/bin/codesign", ["-d", "-r-", Bundle.main.bundlePath])
            if let line = current.split(separator: "\n").first(where: { $0.hasPrefix("designated => ") }),
               line.contains("certificate leaf") {
                let requirement = String(line.dropFirst("designated => ".count))
                try await run("/usr/bin/codesign", ["--verify", "--strict", "-R=" + requirement, app.path])
            }
            return (app, work)
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    private func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func linksStayInside(_ root: URL) -> Bool {
        let rootPath = root.resolvingSymlinksInPath().path + "/"
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return false }
        for case let url as URL in e where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            // Absolute links would dangle (or point elsewhere) once the app is moved: refuse them.
            if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path), dest.hasPrefix("/") { return false }
            guard url.resolvingSymlinksInPath().path.hasPrefix(rootPath) else { return false }
        }
        return true
    }

    /// Swaps the new app in. It is first copied next to the old one (same volume), then exchanged atomically,
    /// so a failure leaves the old app where it was.
    private func install(_ fresh: URL, replacing appURL: URL) throws {
        let staged = appURL.deletingLastPathComponent().appendingPathComponent(".Camknob-update-\(UUID().uuidString).app")
        do {
            try FileManager.default.copyItem(at: fresh, to: staged)
            _ = try FileManager.default.replaceItemAt(appURL, withItemAt: staged, backupItemName: nil, options: [])
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw UpdateError(message: "Couldn’t put the new version in place. Your current Camknob is unchanged.")
        }
    }

    private func relaunch(_ appURL: URL) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait (at most 30 s) for this copy to quit, then open the new one.
        task.arguments = ["-c", "i=0; while /bin/kill -0 \"$1\" 2>/dev/null && [ $i -lt 150 ]; do /bin/sleep 0.2; i=$((i+1)); done; /usr/bin/open \"$2\"",
                          "camknob-relaunch", String(ProcessInfo.processInfo.processIdentifier), appURL.path]
        try? task.run()
        NSApp.terminate(nil)
    }

    // ditto and codesign run off the main thread, so the menu bar stays responsive while an update unpacks.
    private func output(_ tool: String, _ args: [String]) async throws -> String {
        try await Task.detached { try Updater.outputSync(tool, args) }.value
    }

    private func run(_ tool: String, _ args: [String]) async throws {
        try await Task.detached { try Updater.runSync(tool, args) }.value
    }

    nonisolated private static func outputSync(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data.prefix(65_536), as: UTF8.self)
    }

    nonisolated private static func runSync(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError(message: "Checking the downloaded app failed (\(URL(fileURLWithPath: tool).lastPathComponent)).") }
    }
}

/// Only lets downloads be redirected (over HTTPS) to GitHub's own hosts.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        ReleaseCheck.isAllowedRedirect(request.url) ? request : nil
    }
}
