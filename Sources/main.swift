import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Dock アイコンへのドロップ / Finder の「このアプリケーションで開く」用リレー

@MainActor
final class OpenFilesRelay: ObservableObject {
    static let shared = OpenFilesRelay()
    @Published var urls: [URL] = []

    func deliver(_ newURLs: [URL]) {
        urls.append(contentsOf: newURLs)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            OpenFilesRelay.shared.deliver(urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

// MARK: - 隔離属性（com.apple.quarantine）の操作

enum QuarantineService {
    enum InspectResult: Equatable {
        case none
        case quarantined
    }

    enum DirectResult {
        case removed
        case needsAdmin
        case failed(String)
    }

    private struct RunResult {
        let status: Int32
        let output: String
    }

    private static let xattrPath = "/usr/bin/xattr"
    private static let osascriptPath = "/usr/bin/osascript"

    private static func run(_ executable: String, _ arguments: [String]) -> RunResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return RunResult(status: -1, output: error.localizedDescription)
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        return RunResult(status: process.terminationStatus, output: output)
    }

    private static func lastLine(of text: String) -> String {
        text.split(whereSeparator: \.isNewline).map(String.init).last ?? text
    }

    /// アプリ（とその中のファイル）に隔離属性が付いているか調べる
    static func inspect(path: String) -> InspectResult {
        let result = run(xattrPath, ["-lr", path])
        return result.output.contains("com.apple.quarantine") ? .quarantined : .none
    }

    /// 管理者権限なしで隔離属性を削除する。権限不足なら .needsAdmin を返す
    static func removeDirect(path: String) -> DirectResult {
        let result = run(xattrPath, ["-d", "-r", "com.apple.quarantine", path])

        if inspect(path: path) == .none {
            return .removed
        }

        let output = result.output
        let lower = output.lowercased()

        if lower.contains("read-only file system") {
            return .failed("読み取り専用の場所にあります。アプリを /Applications などにコピーしてから実行してください")
        }

        if lower.contains("operation not permitted") || lower.contains("permission denied") || lower.isEmpty {
            return .needsAdmin
        }

        return .failed(lastLine(of: output))
    }

    /// 管理者権限が必要なアプリを、パスワード入力 1 回でまとめて処理する
    /// - Returns: 成功なら nil、失敗ならエラーメッセージ
    static func removeWithAdmin(paths: [String]) -> String? {
        let script = """
        on run argv
            set cmd to ""
            repeat with p in argv
                set cmd to cmd & "/usr/bin/xattr -d -r com.apple.quarantine " & quoted form of p & "; "
            end repeat
            do shell script cmd with administrator privileges
        end run
        """

        let result = run(osascriptPath, ["-e", script] + paths)
        if result.status == 0 {
            return nil
        }

        let lower = result.output.lowercased()
        if lower.contains("-128") || lower.contains("cancel") || lower.contains("キャンセル") {
            return "管理者認証がキャンセルされました"
        }

        let message = lastLine(of: result.output).trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "管理者権限での解除に失敗しました" : message
    }
}

// MARK: - アプリの状態管理

enum ItemStatus: Equatable {
    case waiting
    case working
    case cleaned
    case alreadyClean
    case needsAdmin
    case failed(String)
}

@MainActor
final class AppModel: ObservableObject {
    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        var status: ItemStatus = .waiting
    }

    @Published var items: [Item] = []
    @Published var isProcessing = false
    @Published var isAuthenticating = false

    private var workerTask: Task<Void, Never>?

    var cleanedCount: Int {
        items.filter { $0.status == .cleaned }.count
    }

    var alreadyCleanCount: Int {
        items.filter { $0.status == .alreadyClean }.count
    }

    var failedCount: Int {
        items.filter { if case .failed = $0.status { return true } else { return false } }.count
    }

    var isBusy: Bool {
        isProcessing || isAuthenticating
    }

    func enqueue(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            let standardized = url.standardizedFileURL
            if let index = items.firstIndex(where: { $0.url == standardized }) {
                switch items[index].status {
                case .cleaned, .alreadyClean, .failed:
                    items[index].status = .waiting
                default:
                    break
                }
            } else {
                items.append(Item(url: standardized))
            }
        }
        startWorkerIfNeeded()
    }

    func remove(_ item: Item) {
        guard item.status != .working && item.status != .needsAdmin else { return }
        items.removeAll { $0.id == item.id }
    }

    func clearFinished() {
        guard !isBusy else { return }
        items.removeAll()
    }

    private func setStatus(_ id: UUID, _ status: ItemStatus) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = status
    }

    private func startWorkerIfNeeded() {
        guard workerTask == nil else { return }
        guard items.contains(where: { $0.status == .waiting }) else { return }

        workerTask = Task { [weak self] in
            guard let self else { return }
            await self.runWorker()
            self.workerTask = nil
            if self.items.contains(where: { $0.status == .waiting }) {
                self.startWorkerIfNeeded()
            }
        }
    }

    private func runWorker() async {
        isProcessing = true
        defer { isProcessing = false }

        var adminIDs: [UUID] = []
        var adminPaths: [String] = []

        while let item = items.first(where: { $0.status == .waiting }) {
            let id = item.id
            let path = item.url.path
            setStatus(id, .working)

            let inspection = await Task.detached(priority: .userInitiated) {
                QuarantineService.inspect(path: path)
            }.value

            if inspection == .none {
                setStatus(id, .alreadyClean)
                continue
            }

            let result = await Task.detached(priority: .userInitiated) {
                QuarantineService.removeDirect(path: path)
            }.value

            switch result {
            case .removed:
                setStatus(id, .cleaned)
            case .failed(let message):
                setStatus(id, .failed(message))
            case .needsAdmin:
                setStatus(id, .needsAdmin)
                adminIDs.append(id)
                adminPaths.append(path)
            }
        }

        guard !adminIDs.isEmpty else { return }

        isAuthenticating = true
        let error = await Task.detached(priority: .userInitiated) {
            QuarantineService.removeWithAdmin(paths: adminPaths)
        }.value

        for (index, id) in adminIDs.enumerated() {
            let path = adminPaths[index]
            let stillQuarantined = await Task.detached(priority: .userInitiated) {
                QuarantineService.inspect(path: path) == .quarantined
            }.value

            if stillQuarantined {
                setStatus(id, .failed(error ?? "解除できませんでした"))
            } else {
                setStatus(id, .cleaned)
            }
        }
        isAuthenticating = false
    }
}

// MARK: - ビュー

@MainActor
struct ContentView: View {
    @StateObject private var model = AppModel()
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 14) {
            header
            dropZone

            if model.isAuthenticating {
                adminBanner
            }

            if model.items.isEmpty {
                emptyHint
            } else {
                itemList
                listFooter
            }

            footnote
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 600)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(OpenFilesRelay.shared.$urls) { incoming in
            guard !incoming.isEmpty else { return }
            model.enqueue(incoming)
            OpenFilesRelay.shared.urls = []
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Dock アイコンへドロップして起動された場合、URL が届く前にウィンドウが作られることがあるため再確認
            let pending = OpenFilesRelay.shared.urls
            if !pending.isEmpty {
                model.enqueue(pending)
                OpenFilesRelay.shared.urls = []
            }
        }
    }

    // MARK: ヘッダー

    private var header: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.30, green: 0.66, blue: 1.00),
                                Color(red: 0.07, green: 0.36, blue: 0.92),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 52, height: 52)
                    .shadow(color: Color.blue.opacity(0.30), radius: 7, x: 0, y: 4)

                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("認証スキップ")
                    .font(.system(size: 22, weight: .bold))
                Text("未公証アプリの「開かない」認証をまとめて解除")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
    }

    // MARK: ドロップゾーン

    private var dropZone: some View {
        Button(action: chooseApps) {
            VStack(spacing: 9) {
                Image(systemName: isTargeted ? "arrow.down.circle.fill" : "arrow.down.app.fill")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .scaleEffect(isTargeted ? 1.12 : 1.0)
                    .animation(.spring(response: 0.25, dampingFraction: 0.6), value: isTargeted)

                Text("アプリをここにドロップ")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)

                Text("またはクリックして選択（複数可）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isTargeted ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isTargeted ? Color.accentColor : Color.primary.opacity(0.18),
                        style: StrokeStyle(lineWidth: isTargeted ? 2.5 : 1.5, dash: [7, 5])
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .animation(.easeOut(duration: 0.15), value: isTargeted)
        }
        .buttonStyle(.plain)
        .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers)
        }
    }

    private var adminBanner: some View {
        HStack(spacing: 9) {
            ProgressView()
                .controlSize(.small)
            Text("管理者パスワードの入力を待っています…（1 回でまとめて処理します）")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.orange)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }

    private var emptyHint: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 4)
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text("選んだアプリの隔離属性だけを削除します")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text("アプリ本体や Gatekeeper の設定は変更しません。\n信頼できる配布元のアプリだけを追加してください。")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: リスト

    private var itemList: some View {
        ScrollView {
            LazyVStack(spacing: 7) {
                ForEach(model.items) { item in
                    ItemRow(item: item) {
                        model.remove(item)
                    }
                }
            }
            .padding(.vertical, 1)
        }
        .frame(maxHeight: .infinity)
    }

    private var listFooter: some View {
        HStack(spacing: 10) {
            if model.isProcessing {
                ProgressView()
                    .controlSize(.small)
                Text("処理中…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                Text(summaryText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("リストを消す") {
                model.clearFinished()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5))
            .disabled(model.isBusy || model.items.isEmpty)
        }
    }

    private var summaryText: String {
        var parts: [String] = []
        if model.cleanedCount > 0 { parts.append("解除 \(model.cleanedCount) 件") }
        if model.alreadyCleanCount > 0 { parts.append("対象なし \(model.alreadyCleanCount) 件") }
        if model.failedCount > 0 { parts.append("失敗 \(model.failedCount) 件") }
        return parts.isEmpty ? "完了" : parts.joined(separator: " ／ ")
    }

    private var footnote: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            Text("Gatekeeper 自体は無効化しません。追加したアプリの隔離属性（com.apple.quarantine）を削除するだけです。")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    // MARK: アクション

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.title = "アプリを選択"
        panel.message = "認証をスキップしたいアプリ（.app）を選んでください"
        panel.prompt = "選択"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType.applicationBundle]

        if panel.runModal() == .OK {
            model.enqueue(panel.urls)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let collector = URLCollector()
        let group = DispatchGroup()
        var accepted = false

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    collector.append(url)
                } else if let url = item as? URL {
                    collector.append(url)
                } else if let string = item as? String, let url = URL(string: string) {
                    collector.append(url)
                }
            }
        }

        guard accepted else { return false }

        group.notify(queue: .main) {
            let urls = collector.snapshot().sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            Task { @MainActor in
                model.enqueue(urls)
            }
        }
        return true
    }
}

final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    func snapshot() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}

struct ItemRow: View {
    let item: AppModel.Item
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 11) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable()
                .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(item.url.deletingLastPathComponent().path)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if case .failed(let message) = item.status {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 1)
                }
            }

            Spacer(minLength: 8)

            statusBadge

            if item.status != .working && item.status != .needsAdmin {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.primary.opacity(0.25))
                }
                .buttonStyle(.plain)
                .help("リストから削除")
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private var displayName: String {
        let name = item.url.lastPathComponent
        return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch item.status {
        case .waiting:
            badge("待機中", icon: "clock", color: .secondary)
        case .working:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("確認中…")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 96, alignment: .trailing)
        case .cleaned:
            badge("解除しました", icon: "checkmark.circle.fill", color: .green)
        case .alreadyClean:
            badge("対象なし", icon: "checkmark.circle", color: .secondary)
        case .needsAdmin:
            badge("管理者認証待ち", icon: "lock.fill", color: .orange)
        case .failed:
            badge("失敗", icon: "exclamationmark.triangle.fill", color: .red)
        }
    }

    private func badge(_ title: String, icon: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(color)
        .fixedSize()
    }
}

// MARK: - コマンドライン実行（--cli）

enum CommandLineTool {
    static func run(_ paths: [String]) -> Int32 {
        var exitCode: Int32 = 0
        let fm = FileManager.default

        for rawPath in paths {
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            guard fm.fileExists(atPath: url.path) else {
                print("✗ \(url.lastPathComponent): 見つかりません")
                exitCode = 1
                continue
            }

            switch QuarantineService.inspect(path: url.path) {
            case .none:
                print("– \(url.lastPathComponent): 対象なし（隔離属性なし）")
            case .quarantined:
                switch QuarantineService.removeDirect(path: url.path) {
                case .removed:
                    print("✓ \(url.lastPathComponent): 解除しました")
                case .needsAdmin:
                    print("! \(url.lastPathComponent): 管理者権限が必要です（アプリ版では自動で認証画面が出ます）")
                    exitCode = 2
                case .failed(let message):
                    print("✗ \(url.lastPathComponent): \(message)")
                    exitCode = 1
                }
            }
        }
        return exitCode
    }
}

// MARK: - アプリ本体

@main
struct QuarantineCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        let args = CommandLine.arguments
        if args.count >= 3, args[1] == "--cli" {
            exit(CommandLineTool.run(Array(args[2...])))
        }
    }

    var body: some Scene {
        WindowGroup("認証スキップ") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 540, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}
