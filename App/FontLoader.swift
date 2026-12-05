import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CoreText

/// 字体导入/注册可能失败的几种情况。
enum FontLoaderError: LocalizedError {
    case unsupportedFormat
    case missingName
    case registrationFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return "只支持 .ttf 或 .otf 字体文件"
        case .missingName:
            return "读不出这个字体的 PostScript 名"
        case .registrationFailed(let reason):
            return "系统无法注册这个字体：\(reason)"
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

/// 管理导入的本机字体：复制进 Documents/Fonts、注册到当前进程、把 PostScript 名交给设置。
final class FontLoader {

    static let shared = FontLoader()

    /// fileImporter 的可选类型。优先按扩展名收窄，拿不到就退回通用字体类型。
    static var supportedTypes: [UTType] {
        var types: [UTType] = []
        if let ttf = UTType(filenameExtension: "ttf") {
            types.append(ttf)
        }
        if let otf = UTType(filenameExtension: "otf") {
            types.append(otf)
        }
        return types.isEmpty ? [.font] : types
    }

    private let fileManager = FileManager.default

    private init() {}

    /// 把用户选中的字体文件搬进沙盒并注册，返回 PostScript 名。
    func importFont(from url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        guard ext == "ttf" || ext == "otf" else {
            throw FontLoaderError.unsupportedFormat
        }

        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let directory = try fontsDirectoryURL()
        let destination = directory.appendingPathComponent(uniqueFileName(for: url.lastPathComponent))

        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: url, to: destination)

        return try registerFont(at: destination)
    }

    /// 冷启动时把 Documents/Fonts 里的字体逐个注册回进程。
    func registerSavedFonts() {
        guard let directory = try? fontsDirectoryURL() else { return }
        let urls = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        for url in urls where isFontFile(url) {
            do {
                _ = try registerFont(at: url)
            } catch {
                // 单个字体损坏不该拦住 App 启动；设置页只显示当前选中字体是否还可读。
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

    // MARK: - 内部

    private func fontsDirectoryURL() throws -> URL {
        let documents = try fileManager.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let fonts = documents.appendingPathComponent("Fonts", isDirectory: true)
        if !fileManager.fileExists(atPath: fonts.path) {
            try fileManager.createDirectory(at: fonts, withIntermediateDirectories: true)
        }
        return fonts
    }

    private func uniqueFileName(for original: String) -> String {
        return UUID().uuidString + "-" + original
    }

    private func isFontFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "ttf" || ext == "otf"
    }

    private func registerFont(at url: URL) throws -> String {
        var registrationError: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &registrationError)

        guard let name = postScriptName(for: url) else {
            throw FontLoaderError.missingName
        }

        if registered {
            return name
        }

        // 同一字体重复注册时系统会报错，但这时 UIFont 已经能拿到它，按成功处理。
        if UIFont(name: name, size: 12) != nil {
            return name
        }

        throw FontLoaderError.registrationFailed("系统拒绝注册这个字体文件，换一个 .ttf 或 .otf 试试")
    }

    private func postScriptName(for url: URL) -> String? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first else {
            return nil
        }
        let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
        let name = CTFontCopyPostScriptName(font) as String
        return name.isEmpty ? nil : name
    }
}
