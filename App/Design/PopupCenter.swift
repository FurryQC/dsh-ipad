import Foundation
import SwiftUI

/// 全屏居中的浮窗内容类型。
///
/// 这些窗只挂在根视图的 `PopupHost` 上，不再挂在 `ChatCard` 的 overlay 里 ——
/// 卡片只占屏幕一部分，挂在卡片上的窗会居中到卡片正中，而不是整屏正中。
enum PopupKind: Identifiable {
    case attach
    case textSelection(String)
    case askUser(PendingQuestion)
    case skills
    case codeRunner(code: String, language: String)

    var id: String {
        switch self {
        case .attach:
            return "attach"
        case .textSelection:
            return "textSelection"
        case .askUser(let question):
            return "askUser-\(question.id.uuidString)"
        case .skills:
            return "skills"
        case .codeRunner:
            return "codeRunner"
        }
    }

    /// 提供给 `ChatCard` 判断当前窗是不是「模型反问」。
    var isAskUser: Bool {
        if case .askUser = self { return true }
        return false
    }
}

/// 浮窗状态中心。根视图持有唯一一份，`ChatCard` 只往里写。
final class PopupCenter: ObservableObject {
    @Published var current: PopupKind?
    /// 技能面板选中后要打开的整页（AI 查重 / 写程序），由 `ChatCard` 的 fullScreenCover 接住。
    @Published var skillChoice: SkillChoice?
}

/// 挂在根视图最上层的浮窗宿主：只有它拥有整屏尺寸，小窗才会出现在屏幕正中。
struct PopupHost: View {
    @EnvironmentObject private var center: PopupCenter
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if let kind = center.current {
                popup(kind)
                    .environment(\.dshDismiss, { center.current = nil })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func popup(_ kind: PopupKind) -> some View {
        switch kind {
        case .attach:
            DshPopup(title: "附件", presentation: .window, onClose: { center.current = nil }) {
                AttachmentPanel()
                    .environmentObject(model)
            }
        case .textSelection(let text):
            DshPopup(title: "选择文本", presentation: .window, onClose: { center.current = nil }) {
                ScrollView {
                    Text(text)
                        .textSelection(.enabled)
                        .padding()
                }
                .frame(maxHeight: 420)
            }
        case .askUser(let question):
            DshPopup(
                title: "回答一下",
                presentation: .window,
                onClose: {
                    center.current = nil
                    if model.pendingQuestion != nil {
                        model.answerQuestion("（用户关掉了问题）")
                    }
                }
            ) {
                AskUserSheet(question: question) { text in
                    center.current = nil
                    model.answerQuestion(text)
                }
            }
        case .skills:
            DshPopup(title: "", presentation: .window, onClose: { center.current = nil }) {
                SkillsPanel { choice in
                    center.current = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                        center.skillChoice = choice
                    }
                }
            }
        case .codeRunner(let code, let language):
            // html 走网页预览，js 才进代码运行器；不再把两种语言都塞进 JS 编辑器。
            if language.lowercased() == "html" || language.lowercased() == "htm" {
                DshPopup(title: "", presentation: .fullScreen, onClose: { center.current = nil }) {
                    HTMLCodePreview(code: code)
                }
            } else {
                DshPopup(title: "运行代码", presentation: .window, onClose: { center.current = nil }) {
                    CodeRunnerView(initialCode: code)
                        .environmentObject(model)
                }
            }
        }
    }
}

/// HTML 代码块的内存预览：先写到临时文件，再复用 `HTMLPreviewView` 的 WebView，
/// 不另造一套预览实现。临时文件在视图消失时删掉。
private struct HTMLCodePreview: View {
    let code: String

    @State private var fileURL: URL?
    @State private var failure: String?

    var body: some View {
        Group {
            if let fileURL = fileURL {
                HTMLPreviewView(fileURL: fileURL)
            } else if let failure = failure {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 26))
                        .foregroundColor(Theme.warning)
                    Text("预览文件写入失败")
                        .font(.system(size: 15))
                        .foregroundColor(Theme.textPrimary)
                    Text(failure)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .tint(Theme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear(perform: write)
        .onDisappear {
            if let fileURL = fileURL {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    /// 代码块没有文件路径，写一份临时 html 交给现成的文件预览。
    private func write() {
        guard fileURL == nil, failure == nil else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dsh-html-\(UUID().uuidString).html")
        do {
            try code.write(to: url, atomically: true, encoding: .utf8)
            fileURL = url
        } catch {
            failure = error.localizedDescription
        }
    }
}
