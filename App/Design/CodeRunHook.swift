import SwiftUI

/// 「在代码块里直接跑这段代码」的通道。
///
/// 代码块渲染在 Markdown 里，离根视图很远，不该自己去管浮窗状态；
/// 根视图往环境里塞一个闭包，代码块只负责调用。
private struct DshRunCodeKey: EnvironmentKey {
    static let defaultValue: (String, String) -> Void = { _, _ in }
}

extension EnvironmentValues {
    /// 参数是（代码正文, 语言标记）。默认空实现，预览里点了没反应也不崩。
    var dshRunCode: (String, String) -> Void {
        get { self[DshRunCodeKey.self] }
        set { self[DshRunCodeKey.self] = newValue }
    }
}
