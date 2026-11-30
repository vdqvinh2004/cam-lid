import Foundation
import AppKit

struct AgentInstallationSnapshot: Sendable, Equatable {
    let cliDetected: Set<String>
    let appDetected: Set<String>
    var allDetected: Set<String> { cliDetected.union(appDetected) }
}

/// Installation checks never execute a provider or infer its work state.
enum AgentCLIInstallation {
    static func detected(directories: [String]? = nil,
        orcaExecutable: String = OrcaPoller.bundledExecutable.path,
        applicationDetector: @escaping @Sendable (String) -> Bool = Self.applicationInstalled) -> Set<String> {
        snapshot(directories: directories, orcaExecutable: orcaExecutable,
                 applicationDetector: applicationDetector).allDetected
    }

    /// Directories a CLI may be installed in: this process's PATH plus the usual install locations. A GUI app gets
    /// launchd's PATH, which has no shell-managed bin, so the places the installers themselves use are listed too.
    static func searchDirectories(home: String, environmentPath: String) -> [String] {
        Array(Set(environmentPath.split(separator: ":").map(String.init) + [
            "/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.opencode/bin",
            home + "/.bun/bin", home + "/.npm-global/bin", home + "/.cargo/bin", home + "/go/bin",
            home + "/.volta/bin", home + "/.yarn/bin", home + "/.local/share/pnpm",
            home + "/.local/share/mise/shims", home + "/.asdf/shims",
            // freebuff's native build; its npm shim (under nvm) runs it, but only a shell has that bin on PATH
            home + "/.config/manicode",
        ] + versionedBins(home: home)))
    }

    /// Node version managers keep one bin per installed Node, and `npm install -g` agents (Gemini, Qwen, Copilot…) land
    /// there. Only a shell has the active one on PATH, so every installed version is searched.
    private static func versionedBins(home: String) -> [String] {
        [(home + "/.nvm/versions/node", "/bin"), (home + "/Library/Application Support/fnm/node-versions", "/installation/bin")]
            .flatMap { root, tail in
                ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).map { root + "/" + $0 + tail }
            }
    }

    static func snapshot(directories: [String]? = nil,
        orcaExecutable: String = OrcaPoller.bundledExecutable.path,
        applicationDetector: @escaping @Sendable (String) -> Bool = Self.applicationInstalled) -> AgentInstallationSnapshot {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = directories ?? searchDirectories(home: home, environmentPath: ProcessInfo.processInfo.environment["PATH"] ?? "")
        var cli = Set<String>()
        var apps = Set<String>()

        for provider in AgentProviderCatalog.providers where provider.supportsDetection {
            if provider.cliNames.contains(where: { name in
                paths.contains { directory in isExecutable(directory + "/" + name) }
            }) {
                cli.insert(provider.id)
            }
            if provider.id == "orca", isExecutable(orcaExecutable) {
                cli.insert(provider.id)
            }
            if provider.applicationBundleIDs.contains(where: applicationDetector) {
                apps.insert(provider.id)
            }
        }
        return AgentInstallationSnapshot(cliDetected: cli, appDetected: apps)
    }

    private static func applicationInstalled(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    private static func isExecutable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }
}
