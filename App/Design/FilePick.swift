import Foundation
import UIKit
import UniformTypeIdentifiers

/// 直接用 UIKit 呈现系统文件选择器。
///
/// SwiftUI 的 `.fileImporter` 挂在自绘全屏弹窗或多层 sheet 上时，面板能弹出来，
/// 选完却不回调（用户看到的就是「点了没反应」）。这里自己找 keyWindow 最顶层的
/// 控制器来 present，并强引用 delegate，保证选中、取消都会回到调用方。
enum FilePick {

    // MARK: - 对外

    /// 选择文件。取消或没能打开选择器时 completion 收到空数组。
    static func files(allowsMultiple: Bool = false, completion: @escaping ([URL]) -> Void) {
        log("打开选择器 type=files multiple=\(allowsMultiple)")
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        present(picker, allowsMultiple: allowsMultiple) { urls in
            log("返回 urls=\(urls.map(\.lastPathComponent))")
            completion(urls)
        }
    }

    /// 选择文件夹。取消或没能打开选择器时 completion 收到 nil。
    static func folder(completion: @escaping (URL?) -> Void) {
        log("打开选择器 type=folder")
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        present(picker, allowsMultiple: false) { urls in
            log("返回 urls=\(urls.map(\.lastPathComponent))")
            completion(urls.first)
        }
    }

    // MARK: - 日志

    /// 追加一行到 Documents/filepick.log；超过 256 KB 就丢掉旧内容重写。
    static func log(_ message: String) {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        let url = documents.appendingPathComponent("filepick.log")
        let line = "[\(logDateFormatter.string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        if size > 256 * 1024 {
            try? data.write(to: url, options: .atomic)
            return
        }

        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static let logDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    // MARK: - 呈现

    /// delegate 是 weak，必须自己强引用到回调结束。
    private static var delegates: [ObjectIdentifier: PickerDelegate] = [:]

    private static func present(
        _ picker: UIDocumentPickerViewController,
        allowsMultiple: Bool,
        completion: @escaping ([URL]) -> Void
    ) {
        let show = {
            picker.allowsMultipleSelection = allowsMultiple
            picker.shouldShowFileExtensions = true
            picker.modalPresentationStyle = .formSheet

            guard let presenter = topViewController() else {
                log("没找到可用的顶层控制器，选择器没打开")
                finish([], completion: completion)
                return
            }

            let pickerID = ObjectIdentifier(picker)
            let delegate = PickerDelegate(pickerID: pickerID, completion: completion)
            delegates[pickerID] = delegate
            picker.delegate = delegate
            presenter.present(picker, animated: true) {
                log("选择器已呈现 presenter=\(type(of: presenter))")
            }
        }

        if Thread.isMainThread {
            show()
        } else {
            DispatchQueue.main.async(execute: show)
        }
    }

    /// 从 keyWindow 的 root 开始，一层层取 presentedViewController 到最顶上。
    /// 场景优先取前台活跃的那个，和 GlassBackdropCanvas.hostingWindow 的口径一致。
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let windows = scene?.windows else { return nil }
        let window = windows.first { $0.isKeyWindow }
            ?? windows.first { !$0.isHidden }
            ?? windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    private static func finish(_ urls: [URL], completion: @escaping ([URL]) -> Void) {
        DispatchQueue.main.async {
            completion(urls)
        }
    }

    private static func release(_ pickerID: ObjectIdentifier) {
        delegates[pickerID] = nil
    }

    // MARK: - delegate

    private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
        private let pickerID: ObjectIdentifier
        private let completion: ([URL]) -> Void

        init(pickerID: ObjectIdentifier, completion: @escaping ([URL]) -> Void) {
            self.pickerID = pickerID
            self.completion = completion
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            FilePick.release(pickerID)
            FilePick.finish(urls, completion: completion)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            FilePick.log("选择器取消")
            FilePick.release(pickerID)
            FilePick.finish([], completion: completion)
        }
    }
}
