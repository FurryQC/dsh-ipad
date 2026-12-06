import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// 生成模板。
enum ProjectTemplate: String, CaseIterable, Identifiable {
    case fabricMod
    case android
    case blank

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fabricMod:
            return "Minecraft Fabric mod"
        case .android:
            return "Android 工程"
        case .blank:
            return "空白工程"
        }
    }

    var subtitle: String {
        switch self {
        case .fabricMod:
            return "1.20.1 / Java 17，Fabric Loader + Fabric API"
        case .android:
            return "Gradle + Kotlin，能出 apk 的工程壳"
        case .blank:
            return "不预设，按需求从零生成"
        }
    }

    var icon: String {
        switch self {
        case .fabricMod:
            return "cube"
        case .android:
            return "square.stack.3d.up"
        case .blank:
            return "shippingbox"
        }
    }

    var slugPrefix: String {
        switch self {
        case .fabricMod:
            return "fabricmod"
        case .android:
            return "androidapp"
        case .blank:
            return "project"
        }
    }

    var prompt: String {
        switch self {
        case .fabricMod:
            return """
            目标：Minecraft 1.20.1 的 Fabric mod，Java 17，Fabric Loader 0.15.11，依赖 Fabric API。
            至少给出这些文件：
            build.gradle（fabric-loom 插件、Java 17 toolchain、必要的 maven 仓库）
            settings.gradle（pluginManagement 指向 maven.fabricmc.net）
            gradle.properties（minecraft_version=1.20.1、loader_version、fabric_version 等）
            src/main/resources/fabric.mod.json
            src/main/resources/assets/<modid>/lang/en_us.json
            src/main/java/<包路径>/<主类>.java
            注册物品、方块、命令的代码写在主类里，不要引用不存在的类或方法。
            """
        case .android:
            return """
            目标：Android Gradle + Kotlin 工程，compileSdk 34、minSdk 24、AGP 8.5、Kotlin 1.9.24，能出 apk。
            至少给出这些文件：
            settings.gradle.kts、根 build.gradle.kts、gradle.properties
            app/build.gradle.kts（applicationId、compileSdk、依赖）
            app/src/main/AndroidManifest.xml
            app/src/main/java/<包路径>/MainActivity.kt
            app/src/main/res/layout/activity_main.xml
            app/src/main/res/values/strings.xml、themes.xml
            app/proguard-rules.pro
            """
        case .blank:
            return """
            按需求从零生成一个最小可编译工程。构建脚本、依赖声明、入口文件按目标语言或平台的通用约定命名，
            必需的构建文件和源码一个都不能少。
            """
        }
    }
}

/// 一个已经写到磁盘上的工程文件。
struct ProjectFile: Identifiable {
    let path: String
    let url: URL

    var id: String { path }

    var name: String { url.lastPathComponent }

    /// 相对工程根目录的层级深度，用来做缩进。
    var depth: Int {
        max(0, path.split(separator: "/").count - 1)
    }

    var icon: String {
        if name.hasSuffix(".java") || name.hasSuffix(".kt") {
            return "chevron.left.forwardslash.chevron.right"
        }
        if name.hasSuffix(".gradle") || name.hasSuffix(".kts") || name.hasSuffix(".properties") {
            return "gearshape"
        }
        if name.hasSuffix(".json") || name.hasSuffix(".xml") || name.hasSuffix(".yml") {
            return "curlybraces"
        }
        return "doc.text"
    }
}

/// 写程序 / 工程包：选模板、提需求、拿一组文件、打包导出。
struct ProjectMakerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dshDismiss) private var dismiss

    @State private var template: ProjectTemplate = .fabricMod
    @State private var requirement = ""
    @State private var isRunning = false
    @State private var status = ""
    @State private var errorText: String?
    @State private var rawText: String?
    @State private var slug = ""
    @State private var files: [ProjectFile] = []
    @State private var peeking: ProjectFile?
    @State private var zipError: String?
    @State private var exportDocument: ZipDocument?
    @State private var showExporter = false
    @State private var task: Task<Void, Never>?

    private var trimmed: String {
        requirement.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canGenerate: Bool {
        !isRunning && !trimmed.isEmpty
    }

    var body: some View {
        NavigationView {
            AppBackdrop {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        templateCard
                        requirementCard
                        actionCard
                        if let message = errorText {
                            noticeCard(message)
                        }
                        if let raw = rawText {
                            rawCard(raw)
                        }
                        if !files.isEmpty {
                            filesCard
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("写程序 / 工程包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Text("关闭")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .overlay {
            if let file = peeking {
                DshPopup(title: "", presentation: .fullScreen, onClose: { peeking = nil }) {
                    FilePeekSheet(file: file)
                }
                .zIndex(1000)
            }
        }
        .fileExporter(isPresented: $showExporter,
                      document: exportDocument,
                      contentType: ZipDocument.zipType,
                      defaultFilename: slug.isEmpty ? "project" : slug) { result in
            handleExport(result)
        }
        .onDisappear {
            task?.cancel()
        }
    }

    // MARK: - 模板

    private var templateCard: some View {
        SettingsCard(title: "模板", icon: "square.grid.2x2") {
            VStack(spacing: 8) {
                ForEach(ProjectTemplate.allCases) { item in
                    templateRow(item)
                }
            }
        }
    }

    private func templateRow(_ item: ProjectTemplate) -> some View {
        let selected = template == item
        return Button {
            template = item
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(selected ? Theme.accent : Theme.textSecondary)
                    .frame(width: 34, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? Theme.accentSoft : Color.white.opacity(0.06))
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                    Text(item.subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(selected ? Theme.accent : Theme.textTertiary)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Theme.accentSoft.opacity(0.5) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Theme.accent.opacity(0.5) : Color.white.opacity(0.05), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isRunning)
    }

    // MARK: - 需求

    private var requirementCard: some View {
        SettingsCard(title: "需求", icon: "text.cursor") {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    if requirement.isEmpty {
                        Text("例如：一个右键把方块变成钻石的 mod")
                            .font(.system(size: 14))
                            .foregroundColor(Theme.textTertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $requirement)
                        .font(.system(size: 14))
                        .foregroundColor(Theme.textPrimary)
                        .scrollContentBackground(.hidden)
                        .background(Color.clear)
                        .frame(minHeight: 96)
                }
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
                Text("描述越具体越好：要什么功能、要哪些文件、包名和 modid 想叫什么。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 生成

    private var actionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                generate()
            } label: {
                HStack(spacing: 6) {
                    if isRunning {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: Theme.bg))
                    }
                    Text(isRunning ? "生成中…" : "生成")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundColor(Theme.bg)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(canGenerate ? Theme.accent : Theme.accent.opacity(0.4))
                )
            }
            .buttonStyle(.plain)
            .disabled(!canGenerate)

            HStack(spacing: 8) {
                if !status.isEmpty {
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if isRunning {
                    Button {
                        cancel()
                    } label: {
                        Text("取消")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Theme.danger)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("iPad 上不能编译，产物是源码工程包，拿到电脑上构建。")
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func noticeCard(_ message: String) -> some View {
        SettingsCard(title: "出错了", icon: "exclamationmark.triangle") {
            Text(message)
                .font(.system(size: 13))
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func rawCard(_ raw: String) -> some View {
        SettingsCard(title: "模型原始返回", icon: "text.alignleft") {
            Text(String(raw.prefix(6000)))
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 文件列表

    private var filesCard: some View {
        SettingsCard(title: "已生成文件", icon: "folder") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(slug)
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button {
                        makeZip()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 11, weight: .semibold))
                            Text("打包成 zip")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundColor(Theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Theme.accentSoft))
                    }
                    .buttonStyle(.plain)
                }

                if let zipError = zipError {
                    Text(zipError)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }

                SettingsDivider()

                VStack(alignment: .leading, spacing: 1) {
                    ForEach(files) { file in
                        Button {
                            peeking = file
                        } label: {
                            fileRow(file)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func fileRow(_ file: ProjectFile) -> some View {
        HStack(spacing: 7) {
            Image(systemName: file.icon)
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
                .frame(width: 14)
            Text(file.name)
                .font(.system(size: 12))
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Theme.textTertiary)
        }
        .padding(.leading, CGFloat(file.depth) * 14)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }

    // MARK: - 动作

    private func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    private func generate() {
        let request = trimmed
        guard !request.isEmpty, !isRunning else { return }
        task?.cancel()
        isRunning = true
        status = "正在生成 \(template.title)…"
        errorText = nil
        rawText = nil
        zipError = nil
        files = []
        slug = ""

        let model = self.model
        let currentTemplate = template
        let user = "模板：\(currentTemplate.title)\n需求：\(request)\n按 ===FILE: 相对路径=== 的格式输出这个工程需要的全部文件。"

        task = Task { @MainActor in
            do {
                let reply = try await SkillNet.send(
                    base: model.baseURL,
                    apiKey: model.apiKey,
                    model: model.model,
                    system: Self.systemPrompt + "\n\n" + currentTemplate.prompt,
                    user: user,
                    maxTokens: 8000
                )
                if Task.isCancelled {
                    return
                }

                let parsed = Self.parseFiles(reply.text)
                if parsed.isEmpty {
                    isRunning = false
                    status = ""
                    errorText = "返回里没有 ===FILE: … === 块，可能是模型没按格式输出。原始内容在下面。"
                    rawText = reply.text
                    return
                }

                let newSlug = currentTemplate.slugPrefix + "-" + Self.stamp()
                Workspace.prepare()
                var written = 0
                var failures: [String] = []
                for item in parsed {
                    do {
                        let url = try Workspace.resolve(newSlug + "/" + item.path)
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                                withIntermediateDirectories: true,
                                                                attributes: nil)
                        var body = item.body
                        if !body.hasSuffix("\n") {
                            body += "\n"
                        }
                        try body.write(to: url, atomically: true, encoding: .utf8)
                        written += 1
                    } catch {
                        failures.append(item.path + "：" + SkillNet.describe(error))
                    }
                }

                isRunning = false
                if written == 0 {
                    errorText = "一个文件都没写成：" + failures.joined(separator: "；")
                    return
                }

                slug = newSlug
                status = "写了 \(written) 个文件" + (failures.isEmpty ? "" : "，\(failures.count) 个失败")
                refreshFiles()
                if !failures.isEmpty {
                    errorText = failures.joined(separator: "\n")
                }
                if reply.stopReason == "max_tokens" {
                    let prefix = errorText.map { $0 + "\n" } ?? ""
                    errorText = prefix + "输出被 max_tokens 截断，工程可能不完整。可以重试一次或把需求拆小。"
                }
            } catch {
                if Task.isCancelled {
                    return
                }
                isRunning = false
                status = ""
                errorText = SkillNet.describe(error)
            }
        }
    }

    private func makeZip() {
        guard !slug.isEmpty else { return }
        do {
            let root = try Workspace.resolve(slug)
            let zipURL = try SkillZip.zip(directory: root)
            let data = try Data(contentsOf: zipURL)
            try? FileManager.default.removeItem(at: zipURL)
            exportDocument = ZipDocument(data: data)
            zipError = nil
            showExporter = true
        } catch {
            zipError = SkillNet.describe(error)
        }
    }

    private func handleExport(_ result: Result<URL, Error>) {
        exportDocument = nil
        switch result {
        case .success:
            zipError = nil
            status = "zip 已导出：" + (slug.isEmpty ? "" : slug + ".zip")
        case .failure(let error):
            zipError = "导出中断：" + error.localizedDescription
        }
    }

    private func refreshFiles() {
        guard !slug.isEmpty else {
            files = []
            return
        }
        files = Self.listFiles(slug: slug)
    }

    // MARK: - 磁盘

    private static func listFiles(slug: String) -> [ProjectFile] {
        guard let root = try? Workspace.resolve(slug) else {
            return []
        }
        let manager = FileManager.default
        guard let walker = manager.enumerator(at: root,
                                              includingPropertiesForKeys: [.isDirectoryKey],
                                              options: [.skipsHiddenFiles],
                                              errorHandler: { _, _ in true }) else {
            return []
        }
        let prefix = root.standardizedFileURL.path + "/"
        var result: [ProjectFile] = []
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true {
                continue
            }
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(prefix) else {
                continue
            }
            let relative = String(full.dropFirst(prefix.count)).replacingOccurrences(of: "\\", with: "/")
            result.append(ProjectFile(path: relative, url: url))
        }
        result.sort { $0.path < $1.path }
        return result
    }

    // MARK: - 解析

    /// 把模型返回按 `===FILE: 相对路径===` … `===END===` 切成一堆文件。
    private static func parseFiles(_ raw: String) -> [(path: String, body: String)] {
        var result: [(path: String, body: String)] = []
        var current: String?
        var buffer: [String] = []

        for line in raw.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("===FILE:") {
                if let path = current {
                    result.append((path, join(buffer)))
                }
                var name = String(trimmed.dropFirst("===FILE:".count))
                if name.hasSuffix("===") {
                    name = String(name.dropLast(3))
                }
                name = name.trimmingCharacters(in: .whitespaces)
                while name.hasPrefix("/") {
                    name.removeFirst()
                }
                if name.contains("..") || name.hasPrefix("mount:") {
                    name = ""
                }
                current = name.isEmpty ? nil : name
                buffer = []
            } else if trimmed == "===END===" {
                if let path = current {
                    result.append((path, join(buffer)))
                }
                current = nil
                buffer = []
            } else if current != nil {
                buffer.append(line)
            }
        }

        if let path = current {
            result.append((path, join(buffer)))
        }
        return result
    }

    private static func join(_ lines: [String]) -> String {
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMdd-HHmm"
        return formatter.string(from: Date())
    }

    private static let systemPrompt = """
    你是工程生成器，只输出文件，不解释。一个文件写一段，严格按这个格式：
    ===FILE: 相对路径===
    文件内容
    ===END===
    要求：只写文件块，不写任何说明文字；构建脚本、依赖声明、清单、入口类等必需文件一个都不能少；不要省略号，不要 TODO 占位，不要"其余同上"。相对路径用 / 分隔，不要以 / 开头，不能包含 ...
    """
}

// MARK: - 单文件预览

/// 文件预览：文本用等宽字体看，html 还能切到网页预览。
struct FilePeekSheet: View {
    let file: ProjectFile

    @Environment(\.dshDismiss) private var dismiss

    @State private var content = ""
    @State private var failure: String?
    @State private var showWeb = false

    private let limit = 200_000

    private var isHTML: Bool {
        let ext = file.name.split(separator: ".").last?.lowercased() ?? ""
        return ext == "html" || ext == "htm"
    }

    var body: some View {
        NavigationView {
            AppBackdrop {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        if let failure = failure {
                            Text(failure)
                                .font(.system(size: 13))
                                .foregroundColor(Theme.warning)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(14)
                        } else {
                            Text(content.isEmpty ? "（空文件）" : content)
                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                .foregroundColor(Theme.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                        }
                    }
                }
            }
            .navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Text("关闭")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showWeb = true
                    } label: {
                        Image(systemName: "safari")
                    }
                    .disabled(!isHTML)
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .onAppear {
            load()
        }
        .overlay {
            if showWeb {
                DshPopup(title: "", presentation: .fullScreen, onClose: { showWeb = false }) {
                    HTMLPreviewSheet(path: Workspace.relativePath(of: file.url))
                }
                .zIndex(1000)
            }
        }
    }

    private func load() {
        do {
            let values = try file.url.resourceValues(forKeys: [.fileSizeKey])
            if let size = values.fileSize, size > limit {
                failure = "文件太大（\(size / 1024) KB），这里只预览 200 KB 以内的文本。"
                return
            }
            content = try String(contentsOf: file.url, encoding: .utf8)
        } catch {
            failure = "读不出来：" + error.localizedDescription
        }
    }
}

// MARK: - 打包与导出

/// zip 文档，给 fileExporter 用。
struct ZipDocument: FileDocument {
    static var readableContentTypes: [UTType] { [zipType] }

    /// 用扩展名拿 UTType，拿不到就退回 .data。
    static let zipType: UTType = UTType(filenameExtension: "zip") ?? .data

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        if let contents = configuration.file.regularFileContents {
            data = contents
        } else {
            data = Data()
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        return FileWrapper(regularFileWithContents: data)
    }
}

/// 把工作目录里的一个子目录压成 zip。
enum SkillZip {
    static func zip(directory: URL) throws -> URL {
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var produced: URL?
        var copyError: Error?

        coordinator.coordinate(readingItemAt: directory, options: [.forUploading], error: &coordinationError) { tempURL in
            let name = directory.lastPathComponent + "-" + String(UUID().uuidString.prefix(6))
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".zip")
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: tempURL, to: destination)
                produced = destination
            } catch {
                copyError = error
            }
        }

        if let error = coordinationError {
            throw SkillError(message: "打包失败：" + error.localizedDescription)
        }
        if let error = copyError {
            throw SkillError(message: "打包失败：" + error.localizedDescription)
        }
        guard let url = produced else {
            throw SkillError(message: "打包失败：没有产出 zip 文件")
        }
        return url
    }
}
