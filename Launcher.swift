import AppKit
import Combine
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

private let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
    ?? "Arcade Passage"

struct Game: Codable, Identifiable, Equatable {
    var id: String { executablePath }
    var name: String
    var executablePath: String
    var folderPath: String
    var forceDirect3D11 = false

    var executable: URL { URL(fileURLWithPath: executablePath) }
    var folder: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var games: [Game] = []
    @Published var selectedID: Game.ID?
    @Published private(set) var runningID: Game.ID?
    @Published private(set) var status: String?
    @Published var problem: String?

    let runtime = RuntimeSetup()

    private let defaults = UserDefaults.standard
    private let files = FileManager.default
    private var process: Process?

    var selected: Game? { games.first { $0.id == selectedID } }

    init() {
        if let data = defaults.data(forKey: "gameLibrary"),
           let saved = try? JSONDecoder().decode([Game].self, from: data) {
            games = saved
        }
        selectedID = games.first?.id
    }

    func addGame() {
        let picker = NSOpenPanel()
        picker.title = "Choose a Windows game"
        picker.prompt = "Add Game"
        picker.allowedContentTypes = [UTType(filenameExtension: "exe") ?? .data]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        guard picker.runModal() == .OK, let chosen = picker.url else { return }

        _ = importGame(chosen)
    }

    func importGame(_ choice: URL) -> Game? {
        let executable = choice.resolvingSymlinksInPath()
        guard executable.pathExtension.lowercased() == "exe",
              files.isReadableFile(atPath: executable.path) else {
            problem = "Choose a readable Windows .exe file."
            return nil
        }
        if !games.contains(where: { $0.id == executable.path }) {
            let name = executable.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "_", with: " ")
            games.append(Game(name: name, executablePath: executable.path,
                              folderPath: executable.deletingLastPathComponent().path))
            save()
        }
        selectedID = executable.path
        return selected
    }

    func chooseFolder(for game: Game) {
        let picker = NSOpenPanel()
        picker.title = "Choose the game’s installation folder"
        picker.prompt = "Use Folder"
        picker.directoryURL = game.folder
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        guard picker.runModal() == .OK, let choice = picker.url else { return }

        let folder = choice.resolvingSymlinksInPath()
        guard game.executablePath.hasPrefix(folderPrefix(folder)) else {
            problem = "The selected folder must contain the game’s .exe."
            return
        }
        update(game) { $0.folderPath = folder.path }
    }

    func setDirect3D11(_ enabled: Bool, for game: Game) {
        update(game) { $0.forceDirect3D11 = enabled }
    }

    func remove(_ game: Game) {
        games.removeAll { $0.id == game.id }
        selectedID = games.first?.id
        save()
    }

    func openLog(for game: Game) {
        NSWorkspace.shared.open(log(for: game))
    }

    func hasLog(for game: Game) -> Bool {
        files.isReadableFile(atPath: log(for: game).path)
    }

    func play(_ game: Game) {
        guard process == nil, let runtimeDirectory = runtime.directory else { return }
        guard files.isReadableFile(atPath: game.executablePath),
              game.executablePath.hasPrefix(folderPrefix(game.folder)) else {
            problem = "The game file is unavailable. Add its .exe again from its current location."
            return
        }
        guard let resources = Bundle.main.resourceURL else {
            problem = "The app’s runtime resources are unavailable."
            return
        }

        let storage = storage(for: game)
        do {
            try files.createDirectory(at: storage, withIntermediateDirectories: true)
            let runner = Process()
            runner.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
            runner.arguments = [
                "-k", "-t", "0", storage.appendingPathComponent("play.lock").path,
                "/bin/sh", resources.appendingPathComponent("launch-game.sh").path,
                resources.path, runtimeDirectory.path, storage.path, game.folderPath, game.executablePath,
                game.forceDirect3D11 ? "yes" : "no", LauncherStorage.root.path
            ]
            runner.standardInput = FileHandle.nullDevice
            runner.standardOutput = FileHandle.nullDevice
            runner.standardError = FileHandle.nullDevice
            runner.terminationHandler = { [weak self] finished in
                let code = finished.terminationStatus
                Task { @MainActor in self?.finished(game, code: code) }
            }
            try runner.run()
            process = runner
            runningID = game.id
            status = "Wine is running \(game.name). First launches may take a minute."
        } catch {
            problem = "The launcher couldn’t start. \(error.localizedDescription)"
        }
    }

    private func finished(_ game: Game, code: Int32) {
        process = nil
        runningID = nil
        status = code == 0 ? "\(game.name) closed." : nil
        if code == 75 {
            problem = "\(game.name) is already running in this Wine profile."
        } else if code != 0 {
            problem = "\(game.name) exited with code \(code). Open the launch log for details."
        }
    }

    private func update(_ game: Game, change: (inout Game) -> Void) {
        guard let index = games.firstIndex(where: { $0.id == game.id }) else { return }
        change(&games[index])
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(games) {
            defaults.set(data, forKey: "gameLibrary")
        }
    }

    private func folderPrefix(_ folder: URL) -> String {
        folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
    }

    private func storage(for game: Game) -> URL {
        let key = SHA256.hash(data: Data(game.executablePath.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return LauncherStorage.root.appendingPathComponent("Games", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }

    private func log(for game: Game) -> URL {
        storage(for: game).appendingPathComponent("launcher.log")
    }
}

struct LauncherView: View {
    @ObservedObject var library: Library
    @ObservedObject var runtime: RuntimeSetup

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sidebar
                Divider()
                if let game = library.selected {
                    details(game)
                } else {
                    emptyLibrary
                }
            }
            Divider()
            if runtime.directory == nil {
                setupPanel
            } else {
                footer
            }
        }
        .frame(minWidth: 680, minHeight: 391)
        .onAppear { if case .checking = runtime.state { runtime.start() } }
        .alert("Game launch", isPresented: Binding(
            get: { library.problem != nil },
            set: { if !$0 { library.problem = nil } }
        )) {
            if let game = library.selected, library.hasLog(for: game) {
                Button("Open Log") { library.openLog(for: game) }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.problem ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 43, height: 43)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(appName).font(.title2.weight(.semibold))
                Text("Play Windows games on this Mac").foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: library.addGame) {
                Label("Add Game…", systemImage: "plus")
            }
            .keyboardShortcut("o", modifiers: .command)
        }
        .padding(18)
    }

    private var sidebar: some View {
        List(selection: $library.selectedID) {
            ForEach(library.games) { game in
                Label(game.name, systemImage: "gamecontroller")
                    .lineLimit(1)
                    .padding(.vertical, 4)
                    .tag(game.id)
            }
        }
        .listStyle(.sidebar)
        .frame(width: 210)
        .accessibilityLabel("Games")
    }

    private func details(_ game: Game) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(game.name).font(.title.weight(.semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text("Windows executable").font(.caption.weight(.semibold))
                Text(game.executablePath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .help(game.executablePath)
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Installation folder").font(.caption.weight(.semibold))
                    Text(game.folderPath)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(game.folderPath)
                }
                Spacer()
                Button("Choose…") { library.chooseFolder(for: game) }
                    .disabled(library.runningID != nil)
            }
            Toggle("Force Direct3D 11 for Unity games", isOn: Binding(
                get: { game.forceDirect3D11 },
                set: { library.setDirect3D11($0, for: game) }
            ))
            .disabled(library.runningID != nil)
            .help("Launch a Unity game with Direct3D 11 in a 1280 × 720 window.")
            Spacer(minLength: 0)
            HStack {
                Button {
                    library.play(game)
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
                .disabled(library.runningID != nil || runtime.directory == nil)
                Button("Launch Log") { library.openLog(for: game) }
                    .disabled(!library.hasLog(for: game))
                Spacer()
                Menu {
                    Button("Remove from Library", role: .destructive) { library.remove(game) }
                        .disabled(library.runningID == game.id)
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("Game options")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label("No games added", systemImage: "gamecontroller")
        } description: {
            Text("Add the .exe from an extracted Windows game folder.")
        } actions: {
            Button("Add Game…", action: library.addGame)
        }
    }

    private var setupPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch runtime.state {
            case .checking:
                ProgressView("Checking runtime…")
            case .rosetta:
                Text("Rosetta 2 is required").fontWeight(.semibold)
                Text("Wine runs as an Intel app. Open the Apple installer, click Install in the macOS prompt, then click Retry here.")
                HStack {
                    Button("Open Rosetta Installer", action: runtime.openRosettaInstaller)
                    Button("Retry", action: runtime.start)
                    Link("Apple instructions", destination: URL(string: "https://support.apple.com/102527")!)
                }
            case let .installing(progress):
                HStack {
                    VStack(alignment: .leading) {
                        if let fraction = progress.fraction {
                            ProgressView(value: fraction) {
                                Text(progress.title)
                            } currentValueLabel: {
                                Text(fraction, format: .percent.precision(.fractionLength(0)))
                            }
                        } else {
                            ProgressView(progress.title)
                        }
                    }
                    Spacer()
                    Button("Cancel", action: runtime.cancel)
                }
            case .cancelling:
                ProgressView("Cancelling runtime setup…")
            case let .stopped(reason):
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Runtime setup incomplete").fontWeight(.semibold)
                        Text(reason).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Retry", action: runtime.start)
                }
            case .ready:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if library.runningID != nil {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "info.circle").accessibilityHidden(true)
            }
            Text(library.status ?? "Offline launch · Best for DirectX 10 and 11 games")
                .lineLimit(2)
            Spacer()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }
}

@MainActor
final class LauncherDelegate: NSObject, NSApplicationDelegate {
    let library = Library()

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.isFileURL }),
              let game = library.importGame(url) else { return }
        library.play(game)
    }
}

@main
struct ArcadePassageApp: App {
    @NSApplicationDelegateAdaptor(LauncherDelegate.self) private var delegate

    var body: some Scene {
        Window(appName, id: "launcher") {
            LauncherView(library: delegate.library, runtime: delegate.library.runtime)
        }
        .defaultSize(width: 760, height: 420)
    }
}
