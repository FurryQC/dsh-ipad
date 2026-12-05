import SwiftUI
import UIKit

/// App 的视觉底层：近黑底、比底色亮一档的面、1px 低对比描边、一个可切换的低饱和强调色。
/// 全用手写色值不用系统语义色：深色下要压住系统蓝的饱和度，也让壁纸和内容共用同一套层次。
enum Theme {

    // MARK: - 颜色

    /// 页面底。不用纯黑：纯黑在 OLED 上边缘发飘，和卡片之间也拉不出第一层。
    static let bg = Color(red: 11.0 / 255.0, green: 12.0 / 255.0, blue: 16.0 / 255.0)

    /// 卡片面。比底色亮一档，刚好浮起来，又没到"另一个颜色"的程度。
    static let surface = Color(red: 20.0 / 255.0, green: 22.0 / 255.0, blue: 28.0 / 255.0)

    /// 更高的面：输入框、悬浮层、选中行。第二档亮，和 surface 拉开但别跳。
    static let surfaceStrong = Color(red: 27.0 / 255.0, green: 30.0 / 255.0, blue: 38.0 / 255.0)

    /// 描边。白 8% 只勾轮廓，不能抢内容；深色界面的边界靠它，不靠阴影。
    static let stroke = Color.white.opacity(0.08)

    /// 正文色。纯白在深底上发刺，压到 #F2F3F5，长时间读眼睛更省力。
    static let textPrimary = Color(red: 242.0 / 255.0, green: 243.0 / 255.0, blue: 245.0 / 255.0)

    /// 次要文字：时间戳、说明、状态。靠透明度降级，不换色相，免得整屏色彩失衡。
    static let textSecondary = Color.white.opacity(0.55)

    /// 三级文字：占位符、禁用态、辅助说明。
    static let textTertiary = Color.white.opacity(0.35)

    /// 可选的主题色。id 存 UserDefaults，颜色本身只在这里定义。
    struct AccentOption: Identifiable {
        let id: String
        let name: String
        let color: Color
    }

    static let defaultAccentID = "blue"

    static let accentOptions: [AccentOption] = [
        AccentOption(id: "blue", name: "蓝", color: Color(red: 108.0 / 255.0, green: 140.0 / 255.0, blue: 255.0 / 255.0)),
        AccentOption(id: "indigo", name: "靛", color: Color(red: 122.0 / 255.0, green: 124.0 / 255.0, blue: 240.0 / 255.0)),
        AccentOption(id: "purple", name: "紫", color: Color(red: 177.0 / 255.0, green: 140.0 / 255.0, blue: 255.0 / 255.0)),
        AccentOption(id: "pink", name: "粉", color: Color(red: 255.0 / 255.0, green: 127.0 / 255.0, blue: 176.0 / 255.0)),
        AccentOption(id: "red", name: "红", color: Color(red: 255.0 / 255.0, green: 107.0 / 255.0, blue: 107.0 / 255.0)),
        AccentOption(id: "orange", name: "橙", color: Color(red: 255.0 / 255.0, green: 160.0 / 255.0, blue: 77.0 / 255.0)),
        AccentOption(id: "yellow", name: "黄", color: Color(red: 242.0 / 255.0, green: 201.0 / 255.0, blue: 76.0 / 255.0)),
        AccentOption(id: "green", name: "绿", color: Color(red: 91.0 / 255.0, green: 214.0 / 255.0, blue: 138.0 / 255.0)),
        AccentOption(id: "teal", name: "青", color: Color(red: 69.0 / 255.0, green: 201.0 / 255.0, blue: 193.0 / 255.0)),
        AccentOption(id: "gray", name: "灰", color: Color(red: 166.0 / 255.0, green: 174.0 / 255.0, blue: 191.0 / 255.0))
    ]

    /// 当前强调色。启动时和用户在设置里改色时由 applyAccent 写入。
    private static var activeAccent = Color(red: 108.0 / 255.0, green: 140.0 / 255.0, blue: 255.0 / 255.0)

    /// 唯一的强调色，低饱和。全 App 只有它和三个语义色允许带彩度。
    static var accent: Color { activeAccent }

    /// 强调色的淡底：选中行、标签、轻提示。铺面不压字，所以透明度一定要低。
    static var accentSoft: Color { activeAccent.opacity(0.18) }

    /// 按设置里存的 id 切强调色；未知 id 回退默认蓝。
    static func applyAccent(id: String) {
        activeAccent = accentOptions.first(where: { $0.id == id })?.color ?? accentOptions[0].color
    }

    /// 把存下来的 id 收进合法集合，避免旧版本或手改配置留下空色。
    static func normalizedAccentID(_ id: String) -> String {
        return accentOptions.contains(where: { $0.id == id }) ? id : defaultAccentID
    }

    /// 错误。深底上要够亮才读得出是"坏了"，但又不能亮成霓虹。
    static let danger = Color(red: 1.0, green: 107.0 / 255.0, blue: 107.0 / 255.0)

    /// 警告：运行中提示、可恢复的失败。
    static let warning = Color(red: 1.0, green: 180.0 / 255.0, blue: 84.0 / 255.0)

    /// 成功：工具跑完、写入完成这类短状态。
    static let success = Color(red: 74.0 / 255.0, green: 222.0 / 255.0, blue: 128.0 / 255.0)

    // MARK: - 字体

    /// 等宽小字：路径、代码、工具输出。机器文本用等宽才对得齐。
    static let monoSmall = Font.system(size: 12, design: .monospaced)

    /// 标题：圆体比默认字体暖一点，和硬朗的深色底形成对比。
    static func title(_ size: CGFloat) -> Font {
        return .system(size: size, weight: .semibold, design: .rounded)
    }

    /// 正文。字号交给调用点，这里只锁字重和字形。
    static func body(_ size: CGFloat) -> Font {
        return .system(size: size, weight: .regular)
    }

    /// 消息正文/输入框用的字体。空名或还没注册成功时回退系统字体，不让整页等一个字体。
    static func messageFont(_ name: String, size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if !name.isEmpty, UIFont(name: name, size: size) != nil {
            return .custom(name, size: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }

    // MARK: - 圆角与间距

    /// 卡片圆角。14 在 iPad 上既不显得软，也不至于读成方块。
    static let radius: CGFloat = 14

    /// 小的面：输入框、标签、按钮。
    static let radiusSmall: CGFloat = 10

    /// 页面统一边距。宁可少一个能调的参数，也别让每页各缩各的。
    static let pad: CGFloat = 16

    // MARK: - 底色渐变

    /// 没有壁纸时的底色：两个相邻色相从偏蓝黑过渡到更深的黑，只在近黑里动，不会显脏。
    static let bgGradient = LinearGradient(
        colors: [
            Color(red: 15.0 / 255.0, green: 17.0 / 255.0, blue: 25.0 / 255.0),
            Color(red: 8.0 / 255.0, green: 9.0 / 255.0, blue: 13.0 / 255.0)
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

extension View {

    /// 卡片：surface 底 + 1px 描边 + 统一圆角。全 App 只保留这一种"卡片"。
    func dshCard(padding: CGFloat = 14) -> some View {
        self
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .fill(Theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .stroke(Theme.stroke, lineWidth: 1)
            )
    }

    /// 输入类控件的面：比卡片更凹一档，免得输入框被读成一块普通卡片。
    func dshFieldChrome() -> some View {
        self
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                    .fill(Theme.surfaceStrong)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                    .stroke(Theme.stroke, lineWidth: 1)
            )
    }
}
