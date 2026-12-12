import SwiftUI

// MARK: - 尺寸策略

/// 自绘窗口的四档尺寸策略。
///
/// 宽高取屏幕的同一比例，再夹在「最小尺寸」与「屏幕 - 40」之间：
/// 1200×800 的容器里四档依次是 360×260、540×360、720×480、960×640
/// （compact 的高度先撞到 260 的下限）。屏幕不够 800 高时统一按屏幕减 40 封顶，不会顶出屏幕。
enum WindowSizePolicy {
    case compact
    case medium
    case large
    case full

    /// 屏幕占比：30% / 45% / 60% / 80%。
    var screenRatio: CGFloat {
        switch self {
        case .compact: return 0.30
        case .medium: return 0.45
        case .large: return 0.60
        case .full: return 0.80
        }
    }

    /// 窗口最小宽度。
    static let minWidth: CGFloat = 320
    /// 窗口最小高度。
    static let minHeight: CGFloat = 260
    /// 窗口离屏幕边缘的留距，也是最大尺寸的上限。
    static let screenMargin: CGFloat = 40
    /// 一屏按 16 行内容估算，行高随屏幕高度伸缩。
    static let rowsPerScreen: CGFloat = 16

    /// 按内容条目数分档：5 行以内小窗，8 行以内中窗，12 行以内大窗，再多接近全屏。
    /// 阈值与屏幕比例是配好的：每档算出的高度折算回行数仍落在同一档，不会来回跳。
    static func policy(forContentCount contentCount: Int) -> WindowSizePolicy {
        switch contentCount {
        case ...5: return .compact
        case ...8: return .medium
        case ...12: return .large
        default: return .full
        }
    }

    /// 按估算行数分档。
    static func policy(forEstimatedRows rows: Int) -> WindowSizePolicy {
        policy(forContentCount: max(1, rows))
    }

    /// 按内容高度折算估算行数。先取整，高度在档位边界附近抖动时仍然稳定。
    static func estimatedRows(forHeight height: CGFloat, in geo: CGSize) -> Int {
        max(1, Int((height / rowHeight(in: geo)).rounded()))
    }

    /// 按内容多少选窗口尺寸。这是 `.dshWindowSize` 的实际计算入口。
    static func size(for contentCount: Int, in geo: CGSize) -> CGSize {
        policy(forContentCount: contentCount).size(in: geo)
    }

    /// 按内容高度选窗口尺寸。
    static func size(forContentHeight height: CGFloat, in geo: CGSize) -> CGSize {
        let rows = estimatedRows(forHeight: height, in: geo)
        return policy(forEstimatedRows: rows).size(in: geo)
    }

    /// 这一档在给定屏幕里的实际尺寸，宽高都夹在 [最小尺寸, 屏幕 - 40] 内。
    func size(in geo: CGSize) -> CGSize {
        CGSize(width: Self.clamp(geo.width * screenRatio, minimum: Self.minWidth, available: geo.width),
               height: Self.clamp(geo.height * screenRatio, minimum: Self.minHeight, available: geo.height))
    }

    /// 窗口里一行内容的大致高度。
    static func rowHeight(in geo: CGSize) -> CGFloat {
        max(44, geo.height / rowsPerScreen)
    }

    private static func clamp(_ proposed: CGFloat, minimum: CGFloat, available: CGFloat) -> CGFloat {
        let upper = max(120, available - screenMargin)
        let lower = min(minimum, upper)
        return min(max(proposed, lower), upper)
    }
}

// MARK: - 按内容高度自动分档

/// 按内容高度估算档位，给内容套上对应尺寸。
///
/// 量的是内容在当前窗口里报出的高度。行数和窗口尺寸会收敛到同一个固定点：
/// 内容高度 r% 屏高时折算出的行数正好落在 r 对应的档里，所以不会来回跳。
/// 滚动视图这类没有固有高度的内容会量到当前帧高、自己维持住初始档位，
/// 这时用 `rows` 直接指定估算行数最稳。
struct DshWindowSizer: ViewModifier {
    /// 可用屏幕尺寸（通常传 `geo.size`）。
    var geo: CGSize
    /// 可选的估算行数。传了就优先用它，不再按实时量到的高度折算。
    var rows: Int?

    @State private var contentHeight: CGFloat

    init(geo: CGSize, rows: Int? = nil) {
        self.geo = geo
        self.rows = rows
        let initialRows = rows.map { max(1, $0) }
            ?? max(1, Int((geo.height * WindowSizePolicy.medium.screenRatio / WindowSizePolicy.rowHeight(in: geo)).rounded()))
        _contentHeight = State(initialValue: CGFloat(initialRows) * WindowSizePolicy.rowHeight(in: geo))
    }

    func body(content: Content) -> some View {
        let policy = WindowSizePolicy.policy(forEstimatedRows: estimatedRows)
        let target = policy.size(in: geo)
        return content
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { measure(proxy.size.height) }
                        .onChange(of: proxy.size.height) { height in
                            measure(height)
                        }
                }
            )
            .frame(width: target.width, height: target.height)
    }

    private var estimatedRows: Int {
        let resolved = rows.map { max(1, $0) }
        if let resolved = resolved { return resolved }
        return WindowSizePolicy.estimatedRows(forHeight: contentHeight, in: geo)
    }

    /// 变化小于 4pt 不更新：避免内容高度在档位边界附近反复触发重排。
    private func measure(_ height: CGFloat) {
        guard abs(height - contentHeight) >= 4 else { return }
        contentHeight = height
    }
}

// MARK: - 入口

extension View {
    /// 按内容高度自动选窗口档位。`geo` 是弹窗宿主给的可用屏幕尺寸。
    ///
    /// ```swift
    /// DshPopup(title: "设置") { SettingsPage() }
    ///     .dshWindowSize(geo: geo.size)
    /// ```
    func dshWindowSize(geo: CGSize, rows: Int? = nil) -> some View {
        modifier(DshWindowSizer(geo: geo, rows: rows))
    }

    /// 直接接 `GeometryProxy` 的写法，内部只取它的 `size`。
    func dshWindowSize(geo: GeometryProxy, rows: Int? = nil) -> some View {
        dshWindowSize(geo: geo.size, rows: rows)
    }
}
