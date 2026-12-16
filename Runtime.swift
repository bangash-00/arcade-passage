import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import OSLog

enum LauncherStorage {
    // Preserve the storage location used by the first release.
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Windows Game Launcher", isDirectory: true)
}

private enum RuntimeError: LocalizedError {
    case busy, download(String, Int), checksum(String), unpack(String), incomplete

    var errorDescription: String? {
        switch self {
        case .busy: "Runtime setup is already running in another launcher window or copy."
        case let .download(name, code): "GitHub returned HTTP \(code) for \(name)."
        case let .checksum(name): "The \(name) download failed SHA-256 verification."
        case let .unpack(name): "The verified \(name) archive could not be extracted."
        case .incomplete: "The extracted runtime is missing required files."
        }
    }
}

private struct RuntimeAsset: Sendable {
    let name: String
    let url: URL
    let sha256: String

    init(_ name: String, _ releasePath: String, _ sha256: String) {
        self.name = name
        self.url = URL(string: "https://github.com/Gcenx/" + releasePath)!
        self.sha256 = sha256
    }

    static let wine = RuntimeAsset(
        "Wine Staging",
        "macOS_Wine_builds/releases/download/11.23/wine-staging-11.23-macos-x64.tar.xz",
        "a0ed1eb91bdb90e255c62c4ad60521ac4b7b88bbb8759775c61d8921ef5eed63"
    )
    static let dxvkFolder = "dxvk-macOS-async-v1.10.3-20230507-repack-builtin"
    static let dxvk = RuntimeAsset(
        "DXVK",
        "DXVK-macOS/releases/download/v1.10.3-20230507-repack/\(dxvkFolder).tar.gz",
        "810b1e5caf8ce975b784fae866a130ad23fa0ea233b0e5609cbc4a45f3ef6f00"
    )
}

struct SetupProgress: Sendable {
    let step: Int
    let title: String
    var fraction: Double? = nil
}

private enum RuntimeInstaller {
    static let parent = LauncherStorage.root.appendingPathComponent("Runtime", isDirectory: true)
    static let installed = parent.appendingPathComponent("wine-11.23_dxvk-1.10.3-20230507_1", isDirectory: true)
    static let winePath = "Wine Staging.app/Contents/Resources/wine"

    static var isInstalled: Bool {
        let files = FileManager.default
        return files.fileExists(atPath: installed.appendingPathComponent("installed").path)
            && files.isExecutableFile(atPath: installed.appendingPathComponent(winePath + "/bin/wine").path)
            && files.isExecutableFile(atPath: installed.appendingPathComponent(winePath + "/bin/wineserver").path)
    }

    static func install(report: @escaping @Sendable (SetupProgress) async -> Void) async throws {
        let files = FileManager.default
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let lock = Darwin.open(parent.appendingPathComponent("setup.lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw RuntimeError.busy }
        let staging = parent.appendingPathComponent(".partial", isDirectory: true)
        if files.fileExists(atPath: staging.path) { try files.removeItem(at: staging) }
        if isInstalled { return }
        try Task.checkCancellation()
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }

        let payload = staging.appendingPathComponent("payload", isDirectory: true)
        try files.createDirectory(at: payload, withIntermediateDirectories: false)
        for (index, asset) in [RuntimeAsset.wine, .dxvk].enumerated() {
            let step = index * 3
            let downloadTitle = "Downloading \(asset.name)"
            await report(SetupProgress(step: step, title: downloadTitle, fraction: 0))
            let archive = staging.appendingPathComponent("asset-\(index).tar")
            try await download(asset, to: archive, step: step, title: downloadTitle, report: report)
            await report(SetupProgress(step: step + 1, title: "Verifying \(asset.name) checksum"))
            try verify(archive, asset)
            await report(SetupProgress(step: step + 2, title: "Extracting \(asset.name)"))
            try await extract(archive, asset, at: index == 0 ? payload : staging)
            try files.removeItem(at: archive)
        }

        await report(SetupProgress(step: 6, title: "Preparing the DirectX runtime"))
        let wine = payload.appendingPathComponent(winePath, isDirectory: true)
        guard files.isExecutableFile(atPath: wine.appendingPathComponent("bin/wine").path),
              files.isExecutableFile(atPath: wine.appendingPathComponent("bin/wineserver").path),
              files.fileExists(atPath: wine.appendingPathComponent("lib/libMoltenVK.dylib").path)
        else { throw RuntimeError.incomplete }

        // This upstream DXVK repack supplies Wine builtin DLLs. Wine's DXGI stays in place.
        for architecture in ["i386-windows", "x86_64-windows"] {
            for dll in ["d3d10core.dll", "d3d11.dll"] {
                let relativePath = "\(architecture)/\(dll)"
                let source = staging.appendingPathComponent(RuntimeAsset.dxvkFolder + "/" + relativePath)
                let target = wine.appendingPathComponent("lib/wine/" + relativePath)
                _ = try files.replaceItemAt(target, withItemAt: source)
            }
        }

        try Task.checkCancellation()
        if files.fileExists(atPath: installed.path) { try files.removeItem(at: installed) }
        try Data().write(to: payload.appendingPathComponent("installed"))
        try files.moveItem(at: payload, to: installed)
    }

    private static func download(
        _ asset: RuntimeAsset, to archive: URL, step: Int, title: String,
        report: @escaping @Sendable (SetupProgress) async -> Void
    ) async throws {
        try Task.checkCancellation()
        let (results, result) = AsyncThrowingStream<Void, Error>.makeStream()
        let request = URLRequest(url: asset.url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 120)
        let task = URLSession.shared.downloadTask(with: request) { temporary, response, error in
            do {
                if let error { throw error }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status), let temporary else {
                    throw RuntimeError.download(asset.name, status)
                }
                try FileManager.default.moveItem(at: temporary, to: archive)
                result.yield(())
                result.finish()
            } catch {
                result.finish(throwing: error)
            }
        }

        // Wait for the completion callback even when cancelled. It owns the temporary file.
        let completion = Task.detached {
            for try await _ in results {}
        }
        let progress = Task {
            while !Task.isCancelled {
                let expected = task.countOfBytesExpectedToReceive
                let fraction = expected > 0 ? min(1, Double(task.countOfBytesReceived) / Double(expected)) : nil
                await report(SetupProgress(step: step, title: title, fraction: fraction))
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
            }
        }
        defer { progress.cancel() }

        try await withTaskCancellationHandler {
            task.resume()
            try await completion.value
            try Task.checkCancellation()
        } onCancel: {
            task.cancel()
        }
    }

    private static func verify(_ archive: URL, _ asset: RuntimeAsset) throws {
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        var digest = SHA256()
        while let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            digest.update(data: block)
        }
        let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == asset.sha256 else { throw RuntimeError.checksum(asset.name) }
    }

    private static func extract(_ archive: URL, _ asset: RuntimeAsset, at directory: URL) async throws {
        try Task.checkCancellation()
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xf", archive.path, "-C", directory.path, "--no-same-owner", "--no-same-permissions"]
        tar.standardOutput = FileHandle.nullDevice
        tar.standardError = FileHandle.nullDevice
        try tar.run()
        do {
            while tar.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        } catch {
            if tar.isRunning { tar.terminate() }
            tar.waitUntilExit()
            throw error
        }
        guard tar.terminationStatus == 0 else { throw RuntimeError.unpack(asset.name) }
    }
}

@MainActor
final class RuntimeSetup: ObservableObject {
    enum State {
        case checking, rosetta, installing(SetupProgress), cancelling, stopped(String), ready
    }

    @Published private(set) var state: State = .checking
    private var work: Task<Void, Never>?
    private let logger = Logger(subsystem: "local.windows-game-launcher", category: "runtime")

    var directory: URL? {
        if case .ready = state { return RuntimeInstaller.installed }
        return nil
    }

    func start() {
        guard work == nil else { return }
        state = .checking
        work = Task { [self] in
            defer { work = nil }
            let translated = await Task.detached { Self.hasRosetta() }.value
            guard translated else {
                state = .rosetta
                return
            }
            if RuntimeInstaller.isInstalled {
                logger.info("Reusing installed runtime")
                state = .ready
                return
            }
            state = .installing(SetupProgress(step: -1, title: "Starting runtime setup"))
            let install = Task.detached { [weak self] in
                try await RuntimeInstaller.install { [weak self] progress in
                    await self?.show(progress)
                }
            }
            do {
                try await withTaskCancellationHandler {
                    try await install.value
                } onCancel: {
                    install.cancel()
                }
                logger.info("Runtime setup finished")
                state = .ready
            } catch is CancellationError {
                state = .stopped("Runtime setup was cancelled.")
            } catch {
                let underlying = error as NSError
                logger.error("Runtime setup stopped (\(underlying.domain, privacy: .public):\(underlying.code)): \(underlying.localizedDescription, privacy: .private)")
                state = Task.isCancelled
                    ? .stopped("Runtime setup was cancelled.")
                    : .stopped(error.localizedDescription)
            }
        }
    }

    func cancel() {
        guard case .installing = state else { return }
        state = .cancelling
        work?.cancel()
    }

    func openRosettaInstaller() {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Rosetta Setup.app")
        NSWorkspace.shared.openApplication(at: helper, configuration: .init()) { _, error in
            if error != nil { NSWorkspace.shared.open(URL(string: "https://support.apple.com/102527")!) }
        }
    }

    nonisolated private static func hasRosetta() -> Bool {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/arch")
        probe.arguments = ["-x86_64", "/usr/bin/true"]
        probe.standardError = FileHandle.nullDevice
        do {
            try probe.run()
            probe.waitUntilExit()
            return probe.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func show(_ progress: SetupProgress) {
        guard case let .installing(current) = state, progress.step >= current.step else { return }
        if progress.step == current.step, let old = current.fraction,
           let new = progress.fraction, old > new { return }
        if progress.step > current.step { logger.info("\(progress.title, privacy: .public)") }
        state = .installing(progress)
    }
}
