import Foundation
import UniformTypeIdentifiers

/// 导入一个外部文件后的结果。
///
/// 除落盘引用外还带原始字节数和「是否等过 iCloud 下载」，界面能据此提示
/// 「这张图是从云端拉下来的」，也方便排查「为什么这次导入特别慢」。
struct AttachmentImportResult {
    let ref: AttachmentRef
    let bytes: Int
    let wasDownloaded: Bool
}

/// 导入阶段的失败原因。
///
/// 和 `AttachmentError` 分开：那个说落盘/编码哪里错了，这个说「文件根本读不出来」，
/// 文案要能直接贴到界面上。
enum AttachmentIOError: LocalizedError {
    case notReadable(String)
    case tooLarge(String)
    case empty(String)

    var errorDescription: String? {
        switch self {
        case .notReadable(let detail):
            return "读取失败：\(detail)"
        case .tooLarge(let name):
            return "\(name) 超过 200 MB，没有导入。"
        case .empty(let name):
            return "\(name) 是空文件，没有可导入的内容。"
        }
    }
}

// 单文件上限。再大也不该整份读进内存：一条消息带上它会把内存和请求体一起撑爆。
private let attachmentByteLimit = 200 * 1024 * 1024
// 每次读取的块大小，同时也是进度上报粒度：512 KB 一次，主线程不会被频繁跨线程唤醒。
private let attachmentReadChunk = 512 * 1024
// iCloud 下载轮询间隔。200ms 跟得上系统下载进度，又不会让后台线程空转。
private let attachmentDownloadPollNanoseconds: UInt64 = 200_000_000
// 等待云端文件落地的上限。超过就报错让用户重试，不能无限期挂着。
private let attachmentDownloadTimeout: TimeInterval = 30

/// 附件文件的慢速 IO 入口。
///
/// 用户从「文件」App 挑的可能是 iCloud 占位文件或几百 MB 的大文件；在主线程上
/// `Data(contentsOf:)` 要么同步等下载、要么直接把界面卡死。所以这里把读取全部
/// 放到后台任务里，只把进度和最终结果送回主线程。
enum AttachmentIO {
    // MARK: - 导入外部文件

    /// 在后台读完文件再落盘。`progress` 收到的是已读字节比例，固定在主线程回调。
    static func importFile(at url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> AttachmentImportResult {
        let loaded: LoadedFile = try await Task.detached(priority: .userInitiated, operation: {
            try await Self.readFile(at: url, progress: progress)
        }).value

        let name = url.lastPathComponent.isEmpty ? "附件" : url.lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension)
        let isImage = type?.conforms(to: .image) ?? false
        let mimeType = type?.preferredMIMEType ?? "application/octet-stream"

        // 落盘要碰 AttachmentStore（@MainActor），这是整条链路里唯一一次主线程等待；
        // 此时数据已经在内存里，只差一次写盘。
        let data = loaded.data
        let ref: AttachmentRef = try await MainActor.run {
            try AttachmentStore.shared.save(data: data,
                                            fileName: name,
                                            mimeType: mimeType,
                                            kind: isImage ? .image : .file)
        }
        return AttachmentImportResult(ref: ref, bytes: data.count, wasDownloaded: loaded.wasDownloaded)
    }

    // MARK: - 授权外部文件夹

    /// 把系统选择器给的文件夹登记成挂载目录。书签解析和落 UserDefaults 都不在主线程做。
    static func importFolder(at url: URL) async throws -> MountedFolder {
        let name = url.lastPathComponent.isEmpty ? "文件夹" : url.lastPathComponent
        let mount: MountedFolder = try await Task.detached(priority: .userInitiated, operation: {
            do {
                return try MountStore.shared.add(url: url)
            } catch {
                let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                throw AttachmentIOError.notReadable("文件夹「\(name)」没法授权：\(detail)")
            }
        }).value
        return mount
    }

    // MARK: - 挂载工作目录里的文件

    /// 把工作目录里的文件挂成附件，不复制。
    ///
    /// `AttachmentStore.url(for:)` 是 `Documents/attachments` 加上 `storedName`，
    /// 所以这里存一段带 `..` 的相对路径指回工作目录，取附件内容时拼出来正好是原文件。
    static func attachExisting(relativePath: String) async throws -> AttachmentRef {
        let ref: AttachmentRef = try await Task.detached(priority: .userInitiated, operation: {
            let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw AttachmentIOError.notReadable("路径是空的。")
            }

            let url: URL
            do {
                url = try Workspace.resolve(trimmed)
            } catch {
                let detail = (error as? LocalizedError)?.errorDescription ?? "路径不合法。"
                throw AttachmentIOError.notReadable(detail)
            }

            let workspacePath = Workspace.root.standardizedFileURL.path
            let path = url.standardizedFileURL.path
            // 附件引用只能表达 Documents 内的相对路径；挂载目录在沙盒之外，
            // 硬拼相对路径会跑出容器，所以这里只收工作目录里的文件，让用户走「选择文件」。
            guard path.hasPrefix(workspacePath + "/") else {
                throw AttachmentIOError.notReadable("只能挂载工作目录里的文件；外部文件夹里的文件请用「选择文件」。")
            }

            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else {
                throw AttachmentIOError.notReadable("\(url.lastPathComponent) 不是一个普通文件。")
            }
            let size = values?.fileSize ?? 0
            if size <= 0 {
                throw AttachmentIOError.empty(url.lastPathComponent)
            }
            guard size <= attachmentByteLimit else {
                throw AttachmentIOError.tooLarge(url.lastPathComponent)
            }

            let type = UTType(filenameExtension: url.pathExtension)
            let isImage = type?.conforms(to: .image) ?? false
            let relative = String(path.dropFirst(workspacePath.count + 1))
            let storedName = "../" + Workspace.folderName + "/" + relative
            return AttachmentRef(id: UUID(),
                                 kind: isImage ? .image : .file,
                                 fileName: url.lastPathComponent,
                                 mimeType: type?.preferredMIMEType ?? "application/octet-stream",
                                 byteCount: size,
                                 storedName: storedName)
        }).value
        return ref
    }

    // MARK: - 后台读取

    /// 后台读文件时的返回值。`wasDownloaded` 表示这次是否等过 iCloud 下载。
    private struct LoadedFile {
        let data: Data
        let wasDownloaded: Bool
    }

    private static func readFile(at url: URL, progress: (@Sendable (Double) -> Void)?) async throws -> LoadedFile {
        // 选择器给的 URL 在另一个进程里，必须自己开关安全作用域，否则后台读会被系统拒。
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let name = url.lastPathComponent.isEmpty ? "附件" : url.lastPathComponent
        let wasDownloaded = try await ensureLocalCopy(at: url, name: name)

        let total = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard total <= attachmentByteLimit else {
            throw AttachmentIOError.tooLarge(name)
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw AttachmentIOError.notReadable("\(name) 打不开，可能已被移动或删除。")
        }
        defer { try? handle.close() }

        var data = Data()
        if total > 0 {
            data.reserveCapacity(total)
        }
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: attachmentReadChunk) ?? Data()
            } catch {
                throw AttachmentIOError.notReadable("\(name) 读取中断：\(error.localizedDescription)")
            }
            if chunk.isEmpty {
                break
            }
            data.append(chunk)
            // 读的过程中文件可能还在变大，超限立刻停，别把内存吃满。
            guard data.count <= attachmentByteLimit else {
                throw AttachmentIOError.tooLarge(name)
            }
            if let report = progress {
                let ratio = total > 0 ? min(Double(data.count) / Double(total), 1) : 0
                await MainActor.run { report(ratio) }
            }
        }
        guard !data.isEmpty else {
            throw AttachmentIOError.empty(name)
        }
        if let report = progress {
            await MainActor.run { report(1) }
        }
        return LoadedFile(data: data, wasDownloaded: wasDownloaded)
    }

    /// iCloud 里的文件常常只是一张「未下载」的占位图，直接读会失败。
    /// 先让系统下载，再短轮询到本地确实有副本为止。
    private static func ensureLocalCopy(at url: URL, name: String) async throws -> Bool {
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard values?.isUbiquitousItem == true else {
            return false
        }
        if let status = values?.ubiquitousItemDownloadingStatus, status != .notDownloaded {
            return false
        }
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } catch {
            throw AttachmentIOError.notReadable("\(name) 还没从 iCloud 下载到本机，也没法开始下载。")
        }
        let deadline = Date().addingTimeInterval(attachmentDownloadTimeout)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: attachmentDownloadPollNanoseconds)
            let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
            if let status = status, status != .notDownloaded {
                return true
            }
        }
        throw AttachmentIOError.notReadable("\(name) 等 iCloud 下载超过 30 秒还没完成。")
    }
}
