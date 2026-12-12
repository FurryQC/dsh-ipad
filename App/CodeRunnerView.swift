import Foundation
import SwiftUI
import JavaScriptCore

// MARK: - JS 执行

/// 页面里直接跑 JS。Tools.swift 里 run_js 那套是 private，这里复制同一份
/// （JSContext + prelude + console 捕获），不改工具体系的现有行为。
enum JSRunner {
    static func run(_ code: String) -> String {
        guard let context = JSContext() else {
            return "JavaScript 抛出异常：创建 JavaScript 上下文失败"
        }

        final class Output {
            var lines: [String] = []
        }
        let output = Output()

        let log: @convention(block) (Any?) -> Void = { value in
            if let jsValue = value as? JSValue {
                output.lines.append(jsValue.toString() ?? "undefined")
            } else if let value = value {
                output.lines.append("\(value)")
            } else {
                output.lines.append("undefined")
            }
        }
        context.setObject(log, forKeyedSubscript: "consoleLog" as NSString)

        let prelude = """
        var __join = function (args) {
          var parts = [];
          for (var i = 0; i < args.length; i++) {
            var a = args[i];
            if (typeof a === 'object' && a !== null) {
              try { parts.push(JSON.stringify(a)); } catch (e) { parts.push(String(a)); }
            } else {
              parts.push(String(a));
            }
          }
          return parts.join(' ');
        };
        var console = {
          log: function () { consoleLog(__join(arguments)); },
          info: function () { consoleLog(__join(arguments)); },
          warn: function () { consoleLog('WARN: ' + __join(arguments)); },
          error: function () { consoleLog('ERROR: ' + __join(arguments)); }
        };
        """
        context.evaluateScript(prelude)

        let result = context.evaluateScript(code)

        if let exception = context.exception, let message = exception.toString() {
            return "JavaScript 抛出异常：" + message
        }

        let text = output.lines.joined(separator: "\n")
        if !text.isEmpty {
            return Tools.clip(text)
        }

        // 没有 console 输出时把最后表达式的值给出来，否则跑完看起来像什么都没发生。
        if let value = result, !value.isUndefined, !value.isNull, let string = value.toString(), !string.isEmpty {
            return Tools.clip(string)
        }
        return "（执行完成，没有任何输出）"
    }
}

// MARK: - 运行代码

private let codeRunnerExample = """
// 示例：算个和再打印出来
const values = [1, 2, 3, 4];
const sum = values.reduce((a, b) => a + b, 0);
console.log("sum =", sum);
sum * 2;
"""

/// 设置页「扩展与数据」里的入口：写一段 JS 直接跑，或从工作目录挑 .js / .html。
struct CodeRunnerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dshDismiss) private var dismiss

    /// 从聊天里的代码块点「运行」进来时带过来的代码；为 nil 就用示例。
    var initialCode: String? = nil

    @State private var code = codeRunnerExample
    @State private var output = ""
    @State private var files: [URL] = []
    @State private var previewPath = ""
    @State private var showHTMLPreview = false

    var body: some View {
        NavigationView {
            AppBackdrop {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        toolbarRow
                        editorCard
                        outputCard
                        fileCard
                    }
                    .padding(16)
                    .padding(.bottom, 40)
                }
            }
            .navigationTitle("运行代码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .onAppear {
            if let initialCode, !initialCode.isEmpty, code == codeRunnerExample {
                code = initialCode
            }
            reloadFiles()
        }
        .overlay {
            if showHTMLPreview {
                DshPopup(title: "", presentation: .fullScreen, onClose: { showHTMLPreview = false }) {
                    HTMLPreviewSheet(path: previewPath)
                        .preferredColorScheme(.dark)
                }
                .zIndex(1000)
            }
        }
    }

    // MARK: 工具条

    private var toolbarRow: some View {
        HStack(spacing: 8) {
            Button {
                output = JSRunner.run(code)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("运行")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(Theme.bg)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Theme.accent))
            }
            .buttonStyle(.plain)

            Button {
                output = ""
            } label: {
                Text("清空")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.textPrimary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 6)

            Text("JavaScript")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Theme.accent)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Capsule().fill(Theme.accentSoft))

            Button {
                output = "Python 不在本机运行：iOS 不允许启动进程，也没有解释器。可以用 run_js 跑 JS，或让模型把结果写成 html 预览。"
            } label: {
                Text("Python")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Theme.textTertiary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.05)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: 编辑

    private var editorCard: some View {
        SettingsCard(title: "代码", icon: "chevron.left.forwardslash.chevron.right") {
            TextEditor(text: $code)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(Theme.textPrimary)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(minHeight: 180, maxHeight: 320)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                        .fill(Color.black.opacity(0.30))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
                .disableAutocorrection(true)
                .autocapitalization(.none)
        }
    }

    // MARK: 输出

    private var outputCard: some View {
        SettingsCard(title: "输出", icon: "terminal") {
            ScrollView {
                Text(output.isEmpty ? "还没有输出" : output)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(output.isEmpty ? Theme.textTertiary : Theme.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(minHeight: 120, maxHeight: 240)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                    .fill(Color.black.opacity(0.30))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
        }
    }

    // MARK: 文件

    private var fileCard: some View {
        SettingsCard(title: "从工作目录选文件运行", icon: "folder") {
            VStack(alignment: .leading, spacing: 0) {
                if files.isEmpty {
                    Text("工作目录里还没有 .js 或 .html 文件。")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textTertiary)
                        .padding(.vertical, 10)
                } else {
                    Text("点 .js 载入编辑框，点 .html 直接在预览里打开。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                        .padding(.bottom, 6)

                    ForEach(files.indices, id: \.self) { index in
                        if index > 0 {
                            SettingsDivider()
                        }
                        fileRow(files[index])
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fileRow(_ url: URL) -> some View {
        Button {
            openFile(url)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: url.pathExtension.lowercased() == "html" ? "safari" : "doc.plaintext")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.accent)
                    .frame(width: 20)
                Text(url.lastPathComponent)
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(url.pathExtension.uppercased())
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Theme.textTertiary)
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openFile(_ url: URL) {
        if url.pathExtension.lowercased() == "html" {
            previewPath = Workspace.relativePath(of: url)
            showHTMLPreview = true
            return
        }
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            code = text
        } else {
            output = "读不出这个文件：\(url.lastPathComponent)"
        }
    }

    private func reloadFiles() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: Workspace.root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        files = urls
            .filter { ["js", "html"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
