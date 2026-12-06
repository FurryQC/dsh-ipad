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

    /// 冷启动时注册失败的文件名。设置页据此提示「重启后没注册上」，不再静默回退系统字体。
    private(set) static var restoreFailures: [String] = []

    private struct DescriptorInfo {
        let postScriptName: String
        let familyName: String
    }

    private let fileManager = FileManager.default

    private init() {}

    // MARK: - 对外

    /// 把选中的字体文件搬进字体库并注册到当前进程，返回字体信息。
    /// 选出来的 URL 可能来自 iCloud 或第三方文件供应商，所以先确保能读到，再复制。
    func importFont(from url: URL) throws -> ImportedFont {
        try validateFontURL(url)

        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        try ensureReadable(url)

        let directory = try fontsDirectoryURL()
        let destination = directory.appendingPathComponent(uniqueFileName(for: url.lastPathComponent))
        if fileManager.fileExists(atPath: destination.path) {
            try? fileManager.removeItem(at: destination)
        }
        do {
            try fileManager.copyItem(at: url, to: destination)
        } catch {
            throw FontLoaderError.copyFailed(FontLoader.describeFailure(error as NSError))
        }

        return try registerFont(at: destination)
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

        return try registerFont(at: url)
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
            do {
                _ = try registerFont(at: url)
            } catch {
                FontLoader.restoreFailures.append(FontLoader.prettyFileName(url.lastPathComponent))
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

    // MARK: - 内部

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
            try fileManager.createDirectory(at: fonts, withIntermediateDirectories: true)
        }
        return fonts
    }

    private func validateFontURL(_ url: URL) throws {
        let ext = url.pathExtension.lowercased()
        guard FontLoader.supportedExtensions.contains(ext) else {
            throw FontLoaderError.unsupportedFormat(ext)
        }
    }

    /// iCloud 未下载或文件供应商没 materialize 时，原路径上根本没有文件（占位符是隐藏的 .icloud）。
    /// 这里先确认文件在、把下载拉起来等它落盘，别让 copyItem 抛一句「文件不存在」了事。
    private func ensureReadable(_ url: URL) throws {
        guard fileManager.fileExists(atPath: url.path) else {
            throw FontLoaderError.unreadable("读不到这个文件：它可能已经被移动，或者还在 iCloud 里没下载。先在「文件」App 里点开它一次再导入。")
        }
        if FontLoader.fileSize(at: url) == 0 {
            try waitForDownload(url)
        }
    }

    /// 0 字节基本就是还没落盘的占位符（iCloud 或第三方文件供应商）。
    private static func fileSize(at url: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let number = attributes?[.size] as? NSNumber else {
            return -1
        }
        return number.intValue
    }

    private func waitForDownload(_ url: URL) throws {
        try? fileManager.startDownloadingUbiquitousItem(at: url)
        var previousSize = -2
        for _ in 0 ..< 20 {
            Thread.sleep(forTimeInterval: 0.25)
            let size = FontLoader.fileSize(at: url)
            if size > 0 && size == previousSize {
                return
            }
            previousSize = size
        }
        throw FontLoaderError.unreadable("这个字体还在 iCloud 里没下载完。先在「文件」App 里点开它，等下载好再导入。")
    }

    private func uniqueFileName(for original: String) -> String {
        return UUID().uuidString + "-" + original
    }

    private func registerFont(at url: URL) throws -> ImportedFont {
        let info = FontLoader.descriptorInfo(at: url)
        let fileName = FontLoader.prettyFileName(url.lastPathComponent)

        var rawError: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &rawError)

        if registered, let info = info {
            return ImportedFont(
                postScriptName: info.postScriptName,
                familyName: info.familyName,
                fileName: fileName
            )
        }

        // 同一个字体重复注册时系统会报错，但这时 UIFont 已经能拿到它，按成功处理。
        if let info = info, UIFont(name: info.postScriptName, size: 12) != nil {
            return ImportedFont(
                postScriptName: info.postScriptName,
                familyName: info.familyName,
                fileName: fileName
            )
        }

        if !registered {
            throw FontLoaderError.registrationFailed(
                FontLoader.describeRegistrationError(rawError, fileName: fileName)
            )
        }
        throw FontLoaderError.missingName(fileName)
    }

    /// 从字体文件里读出 PostScript 名和家族名。桥接方式比直接拿 CTFont 再转更稳。
    private static func descriptorInfo(at url: URL) -> DescriptorInfo? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first else {
            return nil
        }
        let postScript = (CTFontDescriptorCopyAttribute(descriptor, kCTFontPostScriptNameKey) as? String) ?? ""
        guard !postScript.isEmpty else {
            return nil
        }
        let family = (CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameKey) as? String) ?? ""
        return DescriptorInfo(postScriptName: postScript, familyName: family)
    }

    /// 把注册失败的原因说出来：CFError 里有系统给的具体理由和错误码，别吞掉。
    private static func describeRegistrationError(_ rawError: Unmanaged<CFError>?, fileName: String) -> String {
        guard let cfError = rawError?.takeRetainedValue() else {
            return "系统没给出原因（\(fileName)）"
        }
        let code = CFErrorGetCode(cfError)
        var description = ""
        if let raw = CFErrorCopyDescription(cfError) {
            description = (raw as String).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if description.isEmpty || description == "(null)" {
            return "系统拒绝注册 \(fileName)，错误码 \(code)。常见原因：文件损坏、不是真正的 ttf/otf、或字体已被别的 App 注册。"
        }
        return "\(description)（错误码 \(code)）"
    }

    /// 复制失败时补一句中文原因，别把系统的英文错误直接甩给用户。
    private static func describeFailure(_ error: NSError) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.isEmpty || message == "(null)" {
            return "复制失败（错误码 \(error.code)）"
        }
        return "\(message)（错误码 \(error.code)）"
    }
}
