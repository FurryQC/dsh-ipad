import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CoreText

/// 字体导入/注册可能失败的几种情况。
enum FontLoaderError: LocalizedError {
    case unsupportedFormat(String)
    case unreadable(String)
    case missingName(String)
    case registrationFailed(String)
    case copyFailed(String)
    case damagedFont(String)
    case embeddingRestricted(String)
    case notUsable(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            if ext.isEmpty {
                return "这个文件没有扩展名，不是字体。支持 .ttf、.otf，以及字体集合 .ttc、.otc。"
            }
            return ".\(ext) 不是字体格式。支持 .ttf、.otf，以及字体集合 .ttc、.otc；压缩包请先在「文件」App 里解压。"
        case .unreadable(let reason):
            return reason
        case .missingName(let fileName):
            return "\(fileName) 读不出字体信息，文件可能损坏，或者不是真正的字体文件"
        case .registrationFailed(let reason):
            return "系统拒绝注册这个字体：\(reason)"
        case .copyFailed(let reason):
            return "没法把字体搬进 App：\(reason)"
        case .damagedFont(let reason):
            return reason
        case .embeddingRestricted(let reason):
            return reason
        case .notUsable(let reason):
            return reason
        }
    }
}

/// 消息正文用的字体名（PostScript 名）。空字符串表示系统字体。
private struct DSHMessageFontNameKey: EnvironmentKey {
    static let defaultValue: String = ""
}

extension EnvironmentValues {
    var dshMessageFontName: String {
        get { self[DSHMessageFontNameKey.self] }
        set { self[DSHMessageFontNameKey.self] = newValue }
    }
}

/// 导入成功后拿到的字体信息。postScriptName 才是注册名，displayName 只用来显示。
struct ImportedFont: Equatable {
    let postScriptName: String
    let familyName: String
    let fileName: String

    var displayName: String {
        if !familyName.isEmpty {
            return familyName
        }
        if !postScriptName.isEmpty {
            return postScriptName
        }
        return fileName
    }
}

/// 本机扫描出来的一个字体文件。设置页列出来，点一下就能导入，不依赖系统文件面板。
struct FontCandidate: Identifiable, Equatable {
    let url: URL
    let name: String
    let fileName: String
    let location: String
    let inLibrary: Bool

    var id: String {
        return url.path
    }
}

/// 管理导入的本机字体：复制进 Documents/Fonts、注册到当前进程、把 PostScript 名交给设置。
final class FontLoader {

    static let shared = FontLoader()

    /// 允许导入的扩展名。ttc/otc 是字体集合，中文字体包里很常见，只收 ttf/otf 会把它们挡在外面。
    static let supportedExtensions: [String] = ["ttf", "otf", "ttc", "otc"]

    /// 文件选择器收「任意文件」，扩展名由 importFont 自己校验。
    /// 只写 .ttf/.otf 时，字体集合、以及把 UTI 报成 public.data 的第三方文件供应商里的字体，
    /// 在面板里会变成灰色、根本点不中 —— 这一步的目的就是让选择器一定能选出文件。
    static var supportedTypes: [UTType] {
        return [.item]
    }

    /// 冷启动时注册失败的文件名和原因。设置页据此提示「重启后没注册上」，不再静默回退系统字体。
    static var restoreFailures: [String] = []

    /// 只有明确配置允许时才尝试 `.persistent`。iOS 上持久注册需要额外授权，
    /// 默认关掉，避免第一次失败的具体原因被第二次「未授权」覆盖。
    /// 打开方式：Info.plist 里写 `DSHAllowsPersistentFontRegistration = YES`，
    /// 或者在代码里显式把这里设成 true。
    static var allowsPersistentRegistration: Bool = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "DSHAllowsPersistentFontRegistration") else {
            return false
        }
        if let flag = value as? Bool {
            return flag
        }
        if let text = value as? String {
            return (text as NSString).boolValue
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        return false
    }()

    private struct DescriptorInfo {
        let postScriptName: String
        let familyName: String
    }

    /// 从 sfnt 表目录里读出来的文件事实，失败时用来解释「系统到底看到了什么」。
    private struct FontFileFacts {
        let format: String
        let tableCount: Int
        let headMagic: UInt32
        let fsType: UInt16?

        var summary: String {
            let fsText: String
            if let fsType = fsType {
                fsText = String(format: "0x%04X", fsType)
            } else {
                fsText = "缺失"
            }
            let magicText = String(format: "0x%08X", headMagic)
            return "格式 " + format + "，" + String(tableCount) + " 张表，head magic " + magicText + "，OS/2.fsType " + fsText
        }
    }

    /// 把 CFError 拆成可以直接展示的字段。
    private struct FontManagerFailure {
        let domain: String
        let code: Int
        let description: String
        let symbol: String
    }

    private let fileManager = FileManager.default

    private static let logLock = NSLock()
    private static let logFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private init() {}

    // MARK: - 对外

    /// 把选中的字体文件搬进字体库并注册到当前进程，返回字体信息。
    /// 选出来的 URL 可能来自 iCloud 或第三方文件供应商，所以先确保能读到，再复制、校验、注册。
    func importFont(from url: URL) throws -> ImportedFont {
        try validateFontURL(url)

        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        try ensureReadable(url)

        // 字体库里已经有一份同名（且 PostScript 名一致）的字体时复用旧文件，不再生成第二份 UUID 副本。
        let sourceInfo = FontLoader.descriptorInfo(at: url)
        if let existing = existingFontFile(named: url.lastPathComponent, matching: sourceInfo) {
            if let font = try? registerFont(at: existing, facts: nil) {
                FontLoader.appendLog(fileName: font.fileName, postScriptName: font.postScriptName, result: "复用字体库里已有的同名文件")
                return font
            }
        }

        let directory = try fontsDirectoryURL()
        let destination = try uniqueDestination(in: directory, originalName: url.lastPathComponent)
        do {
            try fileManager.copyItem(at: url, to: destination)
        } catch {
            throw FontLoaderError.copyFailed(FontLoader.describeFailure(error as NSError))
        }

        let copiedFileName = FontLoader.prettyFileName(destination.lastPathComponent)
        do {
            // 校验的是复制后的文件：复制中损坏、扩展名伪装、iCloud 半截文件都会在这里现形。
            let facts = try inspectFontFile(at: destination)
            let font = try registerFont(at: destination, facts: facts)
            FontLoader.appendLog(fileName: font.fileName, postScriptName: font.postScriptName, result: "成功")
            return font
        } catch {
            // 失败时不删文件：复制过去的字体就是排查证据。
            FontLoader.appendLog(fileName: copiedFileName, postScriptName: "", result: "失败：" + FontLoader.errorText(error))
            throw error
        }
    }

    /// 字体库里已经有了的文件，原地重新注册一次（不复制）。
    /// 冷启动那次注册失败时，用它可以救回来，而不用让用户再导入一遍。
    func reRegister(_ url: URL) throws -> ImportedFont {
        try validateFontURL(url)

        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        try ensureReadable(url)

        let fileName = FontLoader.prettyFileName(url.lastPathComponent)
        do {
            let facts = try inspectFontFile(at: url)
            let font = try registerFont(at: url, facts: facts)
            FontLoader.appendLog(fileName: font.fileName, postScriptName: font.postScriptName, result: "重新注册成功")
            return font
        } catch {
            FontLoader.appendLog(fileName: fileName, postScriptName: "", result: "重新注册失败：" + FontLoader.errorText(error))
            throw error
        }
    }

    /// 冷启动时把 Documents/Fonts 里的字体逐个注册回进程。
    func registerSavedFonts() {
        FontLoader.restoreFailures = []
        guard let directory = FontLoader.fontsDirectory,
              let urls = try? fileManager.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else {
            return
        }
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard FontLoader.isSupportedFontFile(url) else { continue }
            let fileName = FontLoader.prettyFileName(url.lastPathComponent)
            do {
                // 启动路径不读整份字体数据，避免几 MB 的 IO 卡住 AppModel.init；格式问题交给注册错误暴露。
                _ = try registerFont(at: url, facts: nil)
            } catch {
                let reason = FontLoader.errorText(error).replacingOccurrences(of: "\n", with: " ")
                FontLoader.restoreFailures.append(fileName + "（" + reason + "）")
            }
        }
    }

    /// 设置页用它把 PostScript 名显示成人能读的字体名。
    static func displayName(for postScriptName: String) -> String {
        guard !postScriptName.isEmpty else { return "系统字体" }
        guard let font = UIFont(name: postScriptName, size: 12) else {
            return postScriptName
        }
        return font.familyName.isEmpty ? postScriptName : font.familyName
    }

    /// 名字在进程里能不能真的拿到字体。Theme.messageFont 的回退就是按这个判断的。
    static func isRegistered(_ postScriptName: String) -> Bool {
        guard !postScriptName.isEmpty else { return false }
        return UIFont(name: postScriptName, size: 12) != nil
    }

    /// 扫「App 文件夹」「工作目录」和已导入字体库，列出可以点的字体文件。
    /// 系统文件面板在个别签名或文件供应商下会受限，这个列表是它的兜底入口。
    static func scanCandidates(limit: Int = 200) -> [FontCandidate] {
        let manager = FileManager.default
        var candidates: [FontCandidate] = []
        var seen = Set<String>()

        func append(_ url: URL, location: String, inLibrary: Bool) {
            guard candidates.count < limit else { return }
            guard isSupportedFontFile(url) else { return }
            guard seen.insert(url.path).inserted else { return }
            let fileName = prettyFileName(url.lastPathComponent)
            var name = fileName
            if let family = descriptorInfo(at: url)?.familyName, !family.isEmpty {
                name = family
            }
            candidates.append(
                FontCandidate(
                    url: url,
                    name: name,
                    fileName: fileName,
                    location: location,
                    inLibrary: inLibrary
                )
            )
        }

        // 用户往 App 文件夹里丢的字体（「文件」App → 我的 iPad → DSH）。
        if let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first,
           let topLevel = try? manager.contentsOfDirectory(
               at: documents,
               includingPropertiesForKeys: nil,
               options: [.skipsHiddenFiles]
           ) {
            for url in topLevel.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                append(url, location: "App 文件夹", inLibrary: false)
            }
        }

        // 工作目录（含子目录）：文件 App 里往里放字体最自然的位置。
        if let enumerator = manager.enumerator(
            at: Workspace.root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let url as URL in enumerator {
                if candidates.count >= limit {
                    break
                }
                append(url, location: "工作目录", inLibrary: false)
            }
        }

        // 已经导入过的字体：冷启动没注册上时，点一下可以重新注册。
        if let directory = fontsDirectory,
           let urls = try? manager.contentsOfDirectory(
               at: directory,
               includingPropertiesForKeys: nil,
               options: [.skipsHiddenFiles]
           ) {
            for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                append(url, location: "字体库", inLibrary: true)
            }
        }

        return candidates
    }

    // MARK: - 内部：路径与文件

    /// 导入时用 "<UUID>-原名" 存盘，展示时去掉 36 位 UUID 前缀。
    static func prettyFileName(_ fileName: String) -> String {
        guard fileName.count > 37 else { return fileName }
        let hyphen = fileName.index(fileName.startIndex, offsetBy: 36)
        guard fileName[hyphen] == "-" else { return fileName }
        return String(fileName[fileName.index(after: hyphen)...])
    }

    private static var fontsDirectory: URL? {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return documents.appendingPathComponent("Fonts", isDirectory: true)
    }

    private static func isSupportedFontFile(_ url: URL) -> Bool {
        return supportedExtensions.contains(url.pathExtension.lowercased())
    }

    private func fontsDirectoryURL() throws -> URL {
        guard let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw FontLoaderError.copyFailed("找不到 App 的文档目录")
        }
        let fonts = documents.appendingPathComponent("Fonts", isDirectory: true)
        if !fileManager.fileExists(atPath: fonts.path) {
            do {
                try fileManager.createDirectory(at: fonts, withIntermediateDirectories: true)
            } catch {
                throw FontLoaderError.copyFailed("建不了 Documents/Fonts 目录：" + FontLoader.describeFailure(error as NSError))
            }
        }
        return fonts
    }

    private func validateFontURL(_ url: URL) throws {
        let ext = url.pathExtension.lowercased()
        guard FontLoader.supportedExtensions.contains(ext) else {
            throw FontLoaderError.unsupportedFormat(ext)
        }
    }

    /// iCloud 未下载或文件供应商没 materialize 时，原路径上可能没有文件，或者只有 0 字节占位符。
    /// 这里先把下载拉起来等它落盘，别让 copyItem 抛一句「文件不存在」了事。
    private func ensureReadable(_ url: URL) throws {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        let values = try? url.resourceValues(forKeys: keys)
        let isUbiquitous = values?.isUbiquitousItem ?? false
        let downloadStatus = values?.ubiquitousItemDownloadingStatus
        let exists = fileManager.fileExists(atPath: url.path)
        let size = exists ? FontLoader.fileSize(at: url) : 0

        if exists && size > 0 {
            if isUbiquitous, downloadStatus != URLUbiquitousItemDownloadingStatus.current {
                try waitForDownload(url, timeout: 30)
            }
            return
        }

        if isUbiquitous {
            try waitForDownload(url, timeout: 30)
            return
        }

        // 第三方文件供应商有时把内容做成 0 字节占位符，给它几秒钟落盘。
        try waitForDownload(url, timeout: 3)
    }

    /// 轮询到文件大小连续两次相同且大于 0，认为内容已经落盘。
    private func waitForDownload(_ url: URL, timeout: TimeInterval) throws {
        try? fileManager.startDownloadingUbiquitousItem(at: url)
        let deadline = Date().addingTimeInterval(timeout)
        var previousSize = -1
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
            guard fileManager.fileExists(atPath: url.path) else {
                continue
            }
            let size = FontLoader.fileSize(at: url)
            if size > 0 && size == previousSize {
                return
            }
            previousSize = size
        }
        let fileName = FontLoader.prettyFileName(url.lastPathComponent)
        throw FontLoaderError.unreadable(fileName + " 读不到完整字节：文件可能还在 iCloud 里没下载完，或者文件供应商没有把内容交出来。先在「文件」App 里点开它一次，等下载完成再导入。")
    }

    private static func fileSize(at url: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let number = attributes?[.size] as? NSNumber else {
            return -1
        }
        return number.intValue
    }

    private func uniqueDestination(in directory: URL, originalName: String) throws -> URL {
        for _ in 0 ..< 8 {
            let candidate = directory.appendingPathComponent(UUID().uuidString + "-" + originalName)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        throw FontLoaderError.copyFailed("字体库里的文件名一直冲突，没法保存这个字体")
    }

    /// 找字体库里同名的旧文件；源文件的 PostScript 名读得出来时还要求名字一致，避免复用了同名的另一个字体。
    private func existingFontFile(named name: String, matching info: DescriptorInfo?) -> URL? {
        guard let directory = FontLoader.fontsDirectory,
              let urls = try? fileManager.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else {
            return nil
        }
        let wanted = name.lowercased()
        for url in urls {
            guard FontLoader.isSupportedFontFile(url) else { continue }
            guard FontLoader.prettyFileName(url.lastPathComponent).lowercased() == wanted else { continue }
            if let info = info,
               let existing = FontLoader.descriptorInfo(at: url),
               existing.postScriptName != info.postScriptName {
                continue
            }
            return url
        }
        return nil
    }

    // MARK: - 内部：sfnt 校验

    /// 用 CGDataProvider 读字节，检查 sfnt 标记、head 表 magic、OS/2.fsType，最后才交给 CoreText 注册。
    private func inspectFontFile(at url: URL) throws -> FontFileFacts {
        let fileName = FontLoader.prettyFileName(url.lastPathComponent)
        guard let provider = CGDataProvider(url: url as CFURL),
              let rawData = CGDataProviderCopyData(provider) else {
            throw FontLoaderError.unreadable(fileName + " 读不出字节：文件可能还在 iCloud 里没下载完，或者已经被移动。")
        }
        let data = rawData as Data
        guard data.count >= 12 else {
            throw FontLoaderError.damagedFont(fileName + " 只有 " + String(data.count) + " 字节，连字体文件头都不完整，文件损坏或没下载完。")
        }
        guard let firstTag = FontLoader.uint32(data, at: 0) else {
            throw FontLoaderError.damagedFont(fileName + " 读不出开头的 sfnt 标记。")
        }

        let headerOffset: Int
        let format: String
        if firstTag == 0x74746366 {
            guard let fontCount = FontLoader.uint32(data, at: 8), fontCount > 0 else {
                throw FontLoaderError.damagedFont(fileName + " 是字体集合（ttcf），但里面一个字体都没有。")
            }
            guard let offset = FontLoader.uint32(data, at: 12) else {
                throw FontLoaderError.damagedFont(fileName + " 的字体集合表不完整。")
            }
            headerOffset = Int(offset)
            format = "字体集合（" + String(fontCount) + " 个字体）"
            guard headerOffset >= 0, headerOffset + 12 <= data.count else {
                throw FontLoaderError.damagedFont(fileName + " 的字体集合偏移越界，文件被截断或损坏。")
            }
            guard let innerTag = FontLoader.uint32(data, at: headerOffset),
                  FontLoader.isSFNTVersion(innerTag) else {
                throw FontLoaderError.damagedFont(fileName + " 的字体集合里第一个字体的 sfnt 标记不对，文件损坏。")
            }
        } else if FontLoader.isSFNTVersion(firstTag) {
            headerOffset = 0
            format = FontLoader.formatName(for: firstTag)
        } else {
            throw FontLoaderError.damagedFont(fileName + " 不是 ttf/otf 字体：开头的 sfnt 标记是 " + FontLoader.hex32(firstTag) + "。支持的字体应该是 0x00010000、OTTO、true、typ1 或 ttcf。这个文件可能只是改了扩展名，或者已经损坏。")
        }

        guard let tableCountValue = FontLoader.uint16(data, at: headerOffset + 4) else {
            throw FontLoaderError.damagedFont(fileName + " 的表数量读不出来，文件头不完整。")
        }
        let tableCount = Int(tableCountValue)
        guard tableCount > 0 else {
            throw FontLoaderError.damagedFont(fileName + " 里一张表都没有，不是有效字体。")
        }
        let directoryStart = headerOffset + 12
        guard directoryStart + tableCount * 16 <= data.count else {
            throw FontLoaderError.damagedFont(fileName + " 的表目录越过文件末尾，文件被截断或损坏。")
        }

        var headOffset: UInt32?
        var headLength: UInt32?
        var os2Offset: UInt32?
        var os2Length: UInt32?

        for index in 0 ..< tableCount {
            let recordOffset = directoryStart + index * 16
            guard let tag = FontLoader.uint32(data, at: recordOffset),
                  let offset = FontLoader.uint32(data, at: recordOffset + 8),
                  let length = FontLoader.uint32(data, at: recordOffset + 12) else {
                throw FontLoaderError.damagedFont(fileName + " 的表目录记录不完整。")
            }
            if tag == 0x68656164 {
                headOffset = offset
                headLength = length
            } else if tag == 0x4F532F32 {
                os2Offset = offset
                os2Length = length
            }
        }

        guard let head = headOffset, let headSize = headLength else {
            throw FontLoaderError.damagedFont(fileName + " 里没有 head 表。真正的 ttf/otf/ttc 都必须有 head 表，这个文件可能只是改了扩展名，或者已经损坏。")
        }
        guard headSize >= 16, Int(head) + 16 <= data.count else {
            throw FontLoaderError.damagedFont(fileName + " 的 head 表长度不对（" + String(headSize) + " 字节），文件损坏。")
        }
        guard let magic = FontLoader.uint32(data, at: Int(head) + 12) else {
            throw FontLoaderError.damagedFont(fileName + " 读不出 head 表的 magic。")
        }
        guard magic == 0x5F0F3CF5 else {
            throw FontLoaderError.damagedFont(fileName + " 的 head 表 magic 是 " + FontLoader.hex32(magic) + "，应该是 0x5F0F3CF5。这说明文件损坏、被改过，或者根本不是真正的字体。")
        }

        var fsType: UInt16?
        if let os2 = os2Offset, let os2Size = os2Length, os2Size >= 10, Int(os2) + 10 <= data.count {
            fsType = FontLoader.uint16(data, at: Int(os2) + 8)
        }

        // fsType 低 4 位非 0 表示字体带嵌入限制。这里按「不允许 App 嵌入使用」处理，直接给出原因。
        if let fsType = fsType, (fsType & 0x000F) != 0 {
            throw FontLoaderError.embeddingRestricted(FontLoader.embeddingMessage(fileName: fileName, fsType: fsType))
        }

        return FontFileFacts(
            format: format,
            tableCount: tableCount,
            headMagic: magic,
            fsType: fsType
        )
    }

    private static func isSFNTVersion(_ value: UInt32) -> Bool {
        return value == 0x00010000 || value == 0x4F54544F || value == 0x74727565 || value == 0x74797031
    }

    private static func formatName(for version: UInt32) -> String {
        switch version {
        case 0x00010000:
            return "TrueType（0x00010000）"
        case 0x4F54544F:
            return "OpenType CFF（OTTO）"
        case 0x74727565:
            return "Apple TrueType（true）"
        case 0x74797031:
            return "PostScript Type 1（typ1）"
        default:
            return "sfnt " + hex32(version)
        }
    }

    private static func uint16(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else {
            return nil
        }
        let first = data[data.startIndex + offset]
        let second = data[data.startIndex + offset + 1]
        return (UInt16(first) << 8) | UInt16(second)
    }

    private static func uint32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else {
            return nil
        }
        let base = data.startIndex + offset
        let first = UInt32(data[base])
        let second = UInt32(data[base + 1])
        let third = UInt32(data[base + 2])
        let fourth = UInt32(data[base + 3])
        return (first << 24) | (second << 16) | (third << 8) | fourth
    }

    private static func hex32(_ value: UInt32) -> String {
        return String(format: "0x%08X", value)
    }

    private static func embeddingMessage(fileName: String, fsType: UInt16) -> String {
        let detail: String
        switch fsType & 0x000F {
        case 0x0002:
            detail = "Restricted License Embedding：字体厂商明确禁止嵌入。"
        case 0x0004:
            detail = "Preview & Print：只允许预览和打印，不允许 App 注册使用。"
        case 0x0008:
            detail = "Editable：只允许可编辑文档嵌入，不允许 App 注册使用。"
        default:
            detail = "低位带有额外的嵌入限制。"
        }
        let fsText = String(format: "0x%04X", fsType)
        return fileName + "：这个字体本身禁止嵌入，换一个版本。\n检查结果：OS/2.fsType = " + fsText + "（" + detail + "）\n文件已保留在 Documents/Fonts/，可以拿去核对来源。"
    }

    // MARK: - 内部：注册

    private func registerFont(at url: URL, facts: FontFileFacts?) throws -> ImportedFont {
        let fileName = FontLoader.prettyFileName(url.lastPathComponent)

        var rawError: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &rawError)

        // 判定标准是「当前进程里真的能拿到字体」，不是接口返回的 Bool：
        // 同一个字体重复注册会返回 false + alreadyRegistered，但这时 UIFont 已经能用了。
        if let info = FontLoader.usableFontInfo(at: url) {
            return ImportedFont(
                postScriptName: info.postScriptName,
                familyName: info.familyName,
                fileName: fileName
            )
        }

        var failure = FontLoader.fontManagerFailure(from: rawError)
        var triedPersistent = false

        // .process 失败，且错误指向「没权限 / 注册范围不支持」时，只有 cfg 显式允许才补一次 .persistent。
        if !registered,
           FontLoader.shouldRetryWithPersistentScope(failure),
           FontLoader.allowsPersistentRegistration {
            triedPersistent = true
            var persistentError: Unmanaged<CFError>?
            _ = CTFontManagerRegisterFontsForURL(url as CFURL, .persistent, &persistentError)
            if let info = FontLoader.usableFontInfo(at: url) {
                return ImportedFont(
                    postScriptName: info.postScriptName,
                    familyName: info.familyName,
                    fileName: fileName
                )
            }
            if let second = FontLoader.fontManagerFailure(from: persistentError) {
                failure = FontLoader.mergedFailure(first: failure, second: second)
            }
        }

        let detail = FontLoader.registrationFailureText(
            fileName: fileName,
            failure: failure,
            facts: facts,
            triedPersistent: triedPersistent
        )
        if registered && failure == nil {
            throw FontLoaderError.notUsable(detail)
        }
        throw FontLoaderError.registrationFailed(detail)
    }

    /// 从字体文件里读出 PostScript 名和家族名，先不要求已注册。
    private static func descriptorInfo(at url: URL) -> DescriptorInfo? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else {
            return nil
        }
        for descriptor in descriptors {
            let postScript = (CTFontDescriptorCopyAttribute(descriptor, kCTFontPostScriptNameKey) as? String) ?? ""
            guard !postScript.isEmpty else { continue }
            let family = (CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameKey) as? String) ?? ""
            return DescriptorInfo(postScriptName: postScript, familyName: family)
        }
        return nil
    }

    /// 从字体文件里找第一个「PostScript 名存在，并且 UIFont 真的能拿到」的字体。
    /// 字体集合里可能有好几个字体，不能只看第一个。
    private static func usableFontInfo(at url: URL) -> DescriptorInfo? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else {
            return nil
        }
        for descriptor in descriptors {
            let postScript = (CTFontDescriptorCopyAttribute(descriptor, kCTFontPostScriptNameKey) as? String) ?? ""
            guard !postScript.isEmpty else { continue }
            guard UIFont(name: postScript, size: 12) != nil else { continue }
            let family = (CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameKey) as? String) ?? ""
            return DescriptorInfo(postScriptName: postScript, familyName: family)
        }
        return nil
    }

    /// 把 Unmanaged<CFError> 里的 domain / code / localizedDescription 都取出来，别吞成一句「注册失败」。
    private static func fontManagerFailure(from rawError: Unmanaged<CFError>?) -> FontManagerFailure? {
        guard let cfError = rawError?.takeRetainedValue() else {
            return nil
        }
        let domain = CFErrorGetDomain(cfError) as String
        let code = Int(CFErrorGetCode(cfError))
        var description = ""
        if let rawDescription = CFErrorCopyDescription(cfError) {
            description = (rawDescription as String).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if description.isEmpty || description == "(null)" {
            if let rawReason = CFErrorCopyFailureReason(cfError) {
                description = (rawReason as String).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return FontManagerFailure(
            domain: domain,
            code: code,
            description: description,
            symbol: FontLoader.symbolName(for: code)
        )
    }

    /// CoreText 的错误码对照，方便用户把「错误码 105」直接搜成具体含义。
    private static func symbolName(for code: Int) -> String {
        switch code {
        case 101:
            return "文件不存在"
        case 102:
            return "权限不足"
        case 103:
            return "无法识别的字体格式"
        case 104:
            return "字体数据无效"
        case 105:
            return "已经注册过"
        case 106:
            return "超出系统字体资源上限"
        case 107:
            return "字体资源不存在"
        case 201:
            return "字体没有注册"
        case 202:
            return "字体正在使用"
        case 203:
            return "系统必需字体，不能修改"
        case 301:
            return "字体管理器注册失败"
        case 302:
            return "缺少授权（entitlement）"
        case 303:
            return "字体信息不足"
        case 304:
            return "用户取消"
        case 305:
            return "字体名重复"
        case 306:
            return "文件路径无效"
        case 307:
            return "不支持这个注册范围"
        default:
            return "未知错误"
        }
    }

    private static func shouldRetryWithPersistentScope(_ failure: FontManagerFailure?) -> Bool {
        guard let failure = failure else {
            return false
        }
        guard failure.domain == "com.apple.CoreText.CTFontManagerErrorDomain" else {
            return false
        }
        // 102 权限不足、302 缺少授权、307 不支持该注册范围。
        return failure.code == 102 || failure.code == 302 || failure.code == 307
    }

    private static func mergedFailure(first: FontManagerFailure?, second: FontManagerFailure) -> FontManagerFailure {
        guard let first = first else {
            return second
        }
        let domain: String
        if first.domain == second.domain {
            domain = first.domain
        } else {
            domain = first.domain + " / " + second.domain
        }
        let description = "第一次 .process：" + first.description + "；第二次 .persistent：" + second.description
        let symbol = first.symbol + "；persistent: " + second.symbol
        return FontManagerFailure(
            domain: domain,
            code: second.code,
            description: description,
            symbol: symbol
        )
    }

    /// 失败说明：文件信息、错误域、错误码、系统原文、sfnt 检查结果，一个都不省。
    private static func registrationFailureText(
        fileName: String,
        failure: FontManagerFailure?,
        facts: FontFileFacts?,
        triedPersistent: Bool
    ) -> String {
        var lines: [String] = []
        if let failure = failure {
            lines.append("文件：" + fileName)
            lines.append("错误域：" + failure.domain)
            lines.append("错误码：" + String(failure.code) + "（" + failure.symbol + "）")
            let description = failure.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if description.isEmpty || description == "(null)" {
                lines.append("系统说明：系统没有给出文字说明。")
            } else {
                lines.append("系统说明：" + description)
            }
            if triedPersistent {
                lines.append("注册范围：.process 失败后又试了 .persistent")
            } else {
                lines.append("注册范围：.process")
            }
            if let hint = hintText(for: failure) {
                lines.append("判断：" + hint)
            }
        } else {
            lines.append("注册接口返回成功，但在当前进程里查不到这个字体的 PostScript 名，UIFont 也拿不到它。")
            lines.append("这通常说明 name 表不完整，或者系统只注册了字体集合里的其它字体。")
        }
        if let facts = facts {
            lines.append("文件检查：" + facts.summary)
        } else {
            lines.append("文件检查：启动恢复路径没有读整份字体数据，格式细节以系统错误为准。")
        }
        lines.append("字体文件已保留在 Documents/Fonts/，没有删除。")
        return lines.joined(separator: "\n")
    }

    private static func hintText(for failure: FontManagerFailure) -> String? {
        switch failure.code {
        case 101:
            return "复制过去之后文件又不见了，检查磁盘空间和 Documents/Fonts 的权限。"
        case 102:
            return "当前进程没有注册字体的权限。如果 Info.plist 明确允许，可以再试 .persistent。"
        case 103:
            return "系统认不出这个字体格式，多半是文件本身不标准，比如字体集合被改过。"
        case 104:
            return "字体数据无效：文件损坏、被截断，或者不是真正的 sfnt 字体。"
        case 105:
            return "系统说这个字体已经注册过；如果 UIFont 还是查不到，可能是同名字体冲突，重启 App 再试。"
        case 106:
            return "系统字体资源到上限了，删掉一些不用的字体再试。"
        case 107:
            return "系统找不到字体资源，检查文件还在不在。"
        case 301:
            return "字体管理器注册失败，通常是文件不完整或权限问题。"
        case 302:
            return "当前 App 缺少持久注册字体需要的授权。"
        case 303:
            return "字体信息不足，name/head 表可能不完整。"
        case 305:
            return "有同名字体已经注册，先删掉旧的再导入。"
        case 307:
            return "系统不支持这个注册范围，例如没有授权时 .persistent 不可用。"
        default:
            return nil
        }
    }

    // MARK: - 内部：错误文本与日志

    private static func describeFailure(_ error: NSError) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.isEmpty || message == "(null)" {
            return "复制失败（错误域 " + error.domain + "，错误码 " + String(error.code) + "）"
        }
        return message + "（错误域 " + error.domain + "，错误码 " + String(error.code) + "）"
    }

    private static func errorText(_ error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        let nsError = error as NSError
        if nsError.localizedDescription.isEmpty {
            return "未知错误（" + nsError.domain + " " + String(nsError.code) + "）"
        }
        return nsError.localizedDescription
    }

    /// 成功/失败都写一行到 Documents/fonts.log，失败时这就是「到底发生了什么」的现场记录。
    private static func appendLog(fileName: String, postScriptName: String, result: String) {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        let logURL = documents.appendingPathComponent("fonts.log", isDirectory: false)
        var cleaned = result.replacingOccurrences(of: "\n", with: " ")
        cleaned = cleaned.replacingOccurrences(of: "\r", with: " ")
        cleaned = cleaned.replacingOccurrences(of: "\t", with: " ")
        let postScript = postScriptName.isEmpty ? "-" : postScriptName
        let line = logFormatter.string(from: Date()) + "\t" + fileName + "\t" + postScript + "\t" + cleaned + "\n"

        logLock.lock()
        defer {
            logLock.unlock()
        }
        let manager = FileManager.default
        if !manager.fileExists(atPath: logURL.path) {
            if let data = line.data(using: .utf8) {
                try? data.write(to: logURL, options: .atomic)
            }
            return
        }
        guard let handle = FileHandle(forWritingAtPath: logURL.path) else {
            return
        }
        _ = handle.seekToEndOfFile()
        if let data = line.data(using: .utf8) {
            handle.write(data)
        }
        handle.closeFile()
    }
}
