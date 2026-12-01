import AppKit
import Foundation

/// Checks GitHub releases for a newer Antimatter build and, when one exists,
/// downloads and installs it in place before relaunching the app.
@MainActor
final class UpdateCenter {
    static let shared = UpdateCenter()

    private var isChecking = false
    private let session: URLSession
    private let currentVersion: () -> String
    private let bundleURL: () -> URL

    init(session: URLSession = .shared,
         currentVersion: @escaping () -> String = { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" },
         bundleURL: @escaping () -> URL = { Bundle.main.bundleURL }) {
        self.session = session
        self.currentVersion = currentVersion
        self.bundleURL = bundleURL
    }

    struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case assets
        }
    }

    enum UpdateError: LocalizedError {
        case alreadyChecking
        case invalidResponse
        case noReleaseAsset
        case checksumMismatch
        case invalidArtifact(String)
        case installFailed(String)

        var errorDescription: String? {
            switch self {
            case .alreadyChecking: return "Already checking for updates."
            case .invalidResponse: return "Couldn't read the latest release."
            case .noReleaseAsset: return "Latest release has no downloadable app."
            case .checksumMismatch: return "Downloaded update failed checksum verification."
            case .invalidArtifact(let message): return message
            case .installFailed(let message): return message
            }
        }
    }

    func checkForUpdates(userInitiated: Bool) {
        guard !isChecking else {
            if userInitiated { NoticeCenter.shared.show("Already checking for updates…") }
            return
        }
        isChecking = true
        if userInitiated { NoticeCenter.shared.show("Checking for updates…") }

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isChecking = false }
            do {
                let result = try await self.performCheck()
                switch result {
                case .upToDate(let version):
                    if userInitiated {
                        NoticeCenter.shared.show("Antimatter \(version) is up to date.")
                    }
                case .installed(let version):
                    NoticeCenter.shared.show("Updated to \(version). Relaunching…")
                    self.relaunchApp()
                }
            } catch {
                let message = error.localizedDescription.isEmpty ? "Update failed." : error.localizedDescription
                NoticeCenter.shared.show(message)
                DebugLog.log("update failed — \(message)")
            }
        }
    }

    private enum CheckResult {
        case upToDate(String)
        case installed(String)
    }

    private func performCheck() async throws -> CheckResult {
        let release = try await fetchLatestRelease()
        let latest = Self.normalizedVersion(from: release.tagName)
        let current = Self.normalizedVersion(from: currentVersion())
        guard Self.isVersion(latest, newerThan: current) else {
            return .upToDate(current.isEmpty ? currentVersion() : current)
        }

        try await downloadAndInstall(release: release, version: latest)
        return .installed(latest)
    }

    private func fetchLatestRelease() async throws -> Release {
        let url = URL(string: "https://api.github.com/repos/hxmbl/antimatter/releases/latest")!
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Antimatter/\(currentVersion())", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw UpdateError.invalidResponse
        }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    private func downloadAndInstall(release: Release, version: String) async throws {
        guard let zipAsset = Self.preferredZipAsset(in: release.assets) else {
            throw UpdateError.noReleaseAsset
        }
        let checksumAsset = release.assets.first(where: { $0.name == zipAsset.name + ".sha256" })

        let (zipURL, _) = try await session.download(for: authorizedRequest(url: zipAsset.browserDownloadURL))
        defer { try? FileManager.default.removeItem(at: zipURL) }

        if let checksumAsset {
            let (checksumData, _) = try await session.data(for: authorizedRequest(url: checksumAsset.browserDownloadURL))
            guard let expected = Self.parseSHA256(checksumData) else {
                throw UpdateError.checksumMismatch
            }
            let actual = try await Self.sha256(of: zipURL)
            guard actual.lowercased() == expected.lowercased() else {
                throw UpdateError.checksumMismatch
            }
        }

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("antimatter-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)

        try await Self.unzip(zipURL, to: tempDir)
        let apps = try fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard let app = Self.preferredAppBundle(in: apps, destination: bundleURL()) else {
            throw UpdateError.noReleaseAsset
        }

        let staged = fm.temporaryDirectory.appendingPathComponent("antimatter-update-staged-\(UUID().uuidString).app")
        if fm.fileExists(atPath: staged.path) { try? fm.removeItem(at: staged) }
        try fm.copyItem(at: app, to: staged)
        try? fm.removeItem(at: tempDir)

        do {
            try await Self.validateStagedApp(staged, destination: bundleURL())
            await Self.removeQuarantine(at: staged)
            try await Self.install(stagedApp: staged, destination: bundleURL())
        } catch {
            try? fm.removeItem(at: staged)
            throw error
        }
    }

    private func relaunchApp() {
        NSApplication.shared.terminate(nil)
    }

    nonisolated static func install(stagedApp: URL, destination: URL) async throws {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        let backup = parent.appendingPathComponent(".\(destination.deletingPathExtension().lastPathComponent)-backup-\(UUID().uuidString).app")
        let script = fm.temporaryDirectory.appendingPathComponent("antimatter-update-\(UUID().uuidString).sh")

        let contents = """
        #!/bin/bash
        set -euo pipefail
        sleep 2
        rm -rf "$3"
        if ! mv "$2" "$3"; then
          rm -rf "$1"
          exit 1
        fi
        if ! ditto "$1" "$2"; then
          rm -rf "$2"
          mv "$3" "$2" || true
          rm -rf "$1"
          exit 1
        fi
        xattr -dr com.apple.quarantine "$2" >/dev/null 2>&1 || true
        if ! open -n "$2"; then
          rm -rf "$2"
          mv "$3" "$2" || true
          rm -rf "$1"
          exit 1
        fi
        # Keep the backup until the replacement is confirmed running. If launch
        # fails, restore the previous app so a bad update cannot strand users.
        app_exec="$2/Contents/MacOS/$(basename "$2" .app)"
        launched=0
        for _ in 1 2 3 4 5 6 7 8 9 10; do
          sleep 1
          if pgrep -f "$app_exec" >/dev/null 2>&1; then
            launched=1
            break
          fi
        done
        if [ "$launched" -ne 1 ]; then
          rm -rf "$2"
          mv "$3" "$2" || true
          rm -rf "$1"
          exit 1
        fi
        rm -rf "$3"
        rm -rf "$1"
        """
        try contents.write(to: script, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        do {
            try await Task.detached(priority: .userInitiated) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/bash")
                process.arguments = [script.path, stagedApp.path, destination.path, backup.path]
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    let output = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "No error output"
                    throw UpdateError.installFailed("Update failed: \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
                }
            }.value
            try? fm.removeItem(at: script)
        } catch {
            try? fm.removeItem(at: script)
            throw error
        }
    }

    private func authorizedRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Antimatter/\(currentVersion())", forHTTPHeaderField: "User-Agent")
        return request
    }

    nonisolated static func normalizedVersion(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    nonisolated static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let left = versionParts(lhs)
        let right = versionParts(rhs)
        let count = max(left.count, right.count)
        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l > r }
        }
        return false
    }

    nonisolated private static func versionParts(_ version: String) -> [Int] {
        normalizedVersion(from: version)
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
    }

    nonisolated static func parseSHA256(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let token = text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
        guard let token, token.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) != nil else { return nil }
        return token.lowercased()
    }

    nonisolated static func sha256(of url: URL) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
            process.arguments = ["-a", "256", url.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw UpdateError.installFailed("Couldn't verify update checksum.")
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let hash = parseSHA256(data) else {
                throw UpdateError.installFailed("Couldn't verify update checksum.")
            }
            return hash
        }.value
    }

    nonisolated private static func unzip(_ zipURL: URL, to directory: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", zipURL.path, directory.path]
            let err = Pipe()
            process.standardError = err
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let message = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw UpdateError.installFailed(message?.isEmpty == false ? message! : "Couldn't extract update.")
            }
        }.value
    }

    nonisolated static func preferredZipAsset(in assets: [Release.Asset]) -> Release.Asset? {
        let zips = assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        if let exact = zips.first(where: { $0.name.lowercased().hasPrefix("antimatter-") }) {
            return exact
        }
        if zips.count == 1 { return zips[0] }
        return nil
    }

    nonisolated static func preferredAppBundle(in apps: [URL], destination: URL) -> URL? {
        let expectedID = Bundle(url: destination)?.bundleIdentifier ?? "com-stormofthoughts.antimatter"
        if let match = apps.first(where: { Bundle(url: $0)?.bundleIdentifier == expectedID }) {
            return match
        }
        if let named = apps.first(where: { $0.deletingPathExtension().lastPathComponent == "Antimatter" }) {
            return named
        }
        return apps.count == 1 ? apps[0] : nil
    }

    nonisolated static func validateStagedApp(_ stagedApp: URL, destination: URL) async throws {
        let expectedID = Bundle(url: destination)?.bundleIdentifier ?? "com-stormofthoughts.antimatter"
        guard let stagedBundle = Bundle(url: stagedApp),
              let stagedID = stagedBundle.bundleIdentifier,
              stagedID == expectedID else {
            throw UpdateError.invalidArtifact("Update bundle identifier doesn't match the installed app.")
        }

        guard let executable = stagedBundle.executableURL else {
            throw UpdateError.invalidArtifact("Update is missing its executable.")
        }
        try await validateExecutableCompatibility(executable)

        try await validateCodeSignature(stagedApp: stagedApp, destination: destination)
    }

    nonisolated private static func validateExecutableCompatibility(_ executable: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
            process.arguments = ["-archs", executable.path]
            let out = Pipe()
            let err = Pipe()
            process.standardOutput = out
            process.standardError = err
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw UpdateError.invalidArtifact("Couldn't verify update compatibility.")
            }
            let archs = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .split(whereSeparator: \.isWhitespace)
                .map(String.init) ?? []
            let supported = Set(archs)
            #if arch(arm64)
            let compatible = supported.contains("arm64")
            #elseif arch(x86_64)
            let compatible = supported.contains("x86_64")
            #else
            let compatible = !supported.isEmpty
            #endif
            guard compatible else {
                throw UpdateError.invalidArtifact("Update isn't compatible with this Mac.")
            }
        }.value
    }

    nonisolated private static func validateCodeSignature(stagedApp: URL, destination: URL) async throws {
        let expectedTeam = try await codeSigningTeamIdentifier(for: destination)
        try await Task.detached(priority: .userInitiated) {
            let verify = Process()
            verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            verify.arguments = ["--verify", "--deep", "--strict", stagedApp.path]
            let verifyErr = Pipe()
            verify.standardError = verifyErr
            verify.standardOutput = Pipe()
            try verify.run()
            verify.waitUntilExit()
            guard verify.terminationStatus == 0 else {
                let message = String(data: verifyErr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw UpdateError.invalidArtifact(message?.isEmpty == false ? "Update signature is invalid: \(message!)" : "Update signature is invalid.")
            }
        }.value

        guard let expectedTeam else { return }
        let stagedTeam = try await codeSigningTeamIdentifier(for: stagedApp)
        guard stagedTeam == expectedTeam else {
            throw UpdateError.invalidArtifact("Update signing team doesn't match the installed app.")
        }
    }

    nonisolated private static func codeSigningTeamIdentifier(for url: URL) async throws -> String? {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            process.arguments = ["-dv", "--verbose=4", url.path]
            let err = Pipe()
            process.standardError = err
            process.standardOutput = Pipe()
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let output = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            for line in output.split(separator: "\n") {
                if line.hasPrefix("TeamIdentifier=") {
                    let value = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    return value == "not set" ? nil : value
                }
            }
            return nil
        }.value
    }

    nonisolated private static func removeQuarantine(at url: URL) async {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
            process.arguments = ["-dr", "com.apple.quarantine", url.path]
            try? process.run()
            process.waitUntilExit()
        }.value
    }
}
