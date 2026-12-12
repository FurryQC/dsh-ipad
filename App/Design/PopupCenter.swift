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
    case codeRunner(String)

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
        case .codeRunner(let code):
            DshPopup(title: "运行代码", presentation: .window, onClose: { center.current = nil }) {
                CodeRunnerView(initialCode: code)
                    .environmentObject(model)
            }
        }
    }
}
