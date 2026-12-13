import SwiftUI
import UIKit

/// 自绘弹窗的两种形态：居中的玻璃小窗，或者盖满全屏的页面。
enum DshPresentation {
    case window
    case fullScreen
}

/// 自绘弹窗的关闭动作。
///
/// 被包进来的页面以前用 `@Environment(\.dismiss)` 关闭自己，但在自绘层里
/// 系统的 dismiss 找不到要关的东西。改成读这个 key，DshPopup 会把它设成
/// 自己的关闭动作，嵌套弹窗再各自覆盖一层。
private struct DshDismissKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var dshDismiss: () -> Void {
        get { self[DshDismissKey.self] }
        set { self[DshDismissKey.self] = newValue }
    }
}

/// `UIVisualEffectView` 的 SwiftUI 包装。
///
/// 模糊半径没有公开的数值接口，强度靠外层叠的透明度近似调节；这里只负责
/// 把材质层铺出来，别在这层做动画。
struct VisualEffectBlur: UIViewRepresentable {
    var style: UIBlurEffect.Style = .systemUltraThinMaterialDark

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        view.effect = UIBlurEffect(style: style)
    }
}

/// 自绘弹窗容器。
///
/// - `.window`：居中玻璃小窗，后面压一层可调模糊 + 压暗，点窗外或右上角 × 关闭。
/// - `.fullScreen`：从底部滑入，盖满可用区域；标题非空时带一条自绘顶栏。
///
/// 背景只作用在这一层，宿主页面本身不加模糊，关掉弹窗后不会残留。
struct DshPopup<Content: View>: View {
    var title: String
    var presentation: DshPresentation
    var onClose: () -> Void

    @EnvironmentObject private var model: AppModel
    @State private var appeared = false
    @State private var closing = false

    private let content: () -> Content

    init(title: String,
         presentation: DshPresentation = .window,
         onClose: @escaping () -> Void,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.presentation = presentation
        self.onClose = onClose
        self.content = content
    }

    /// 0...40 的滑杆值。0 只压暗不模糊，40 时材质层完全不透明。
    private var blur: Double {
        min(max(model.sheetBlur, 0), 40)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if case .window = presentation {
                    windowBackdrop
                        .ignoresSafeArea()
                        .onTapGesture { close() }
                }

                switch presentation {
                case .window:
                    windowCard(in: geo)
                case .fullScreen:
                    fullScreenCard(in: geo)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .environment(\.dshDismiss, close)
        .onAppear {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                appeared = true
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - 窗口形态

    /// 背景只做模糊，不叠黑色压暗；滑杆控制模糊层的厚度（材质越厚越糊）。
    private var windowBackdrop: some View {
        VisualEffectBlur(style: blurStyle)
            .contentShape(Rectangle())
    }

    private var blurStyle: UIBlurEffect.Style {
        switch blur {
        case ..<8: return .systemUltraThinMaterial
        case ..<18: return .systemThinMaterial
        case ..<30: return .systemMaterial
        default: return .systemThickMaterial
        }
    }

    /// 窗口宽度：沿用 `WindowSizePolicy` 的屏宽占比，再夹回原来的 280–620，
    /// 避免这次接入让现有卡片宽度突变。
    private func windowWidth(in geo: GeometryProxy) -> CGFloat {
        let policyWidth = WindowSizePolicy.full.size(in: geo.size).width
        return min(620, max(280, policyWidth))
    }

    private func windowCard(in geo: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            if !title.isEmpty {
                HStack(spacing: 12) {
                    Text(title)
                        .font(Theme.title(20))
                        .foregroundColor(Theme.textPrimary)
                    Spacer(minLength: 8)
                    closeButton
                }
                .padding(.bottom, 14)
            } else {
                HStack {
                    Spacer()
                    closeButton
                }
                .padding(.bottom, 6)
            }

            content()
                .environment(\.dshDismiss, close)
                .frame(maxWidth: .infinity)
        }
        .padding(20)
        .frame(width: windowWidth(in: geo))
        .frame(maxHeight: geo.size.height * 0.8)
        .background(Color.clear)
        .dshGlass(radius: 24)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: Color.black.opacity(0.45), radius: 42, x: 0, y: 18)
        .scaleEffect(appeared ? 1 : 0.94)
        .opacity(appeared ? 1 : 0)
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Theme.textSecondary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭")
    }

    // MARK: - 全屏形态

    private func fullScreenCard(in geo: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            if !title.isEmpty {
                HStack(spacing: 12) {
                    Button(action: close) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Theme.textPrimary)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")

                    Text(title)
                        .font(Theme.title(22))
                        .foregroundColor(Theme.textPrimary)

                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.surface)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Theme.stroke)
                        .frame(height: 1)
                }
            }

            content()
                .environment(\.dshDismiss, close)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: geo.size.width, height: geo.size.height)
        // 全屏层也铺全局底板：里面的半透明 sheet（如 FilePeekSheet）压在自己的材质上，
        // 纯 Theme.bg 会让它变成一块断层。
        .background(AppBackdrop { EmptyView() })
        .offset(y: appeared ? 0 : geo.size.height)
    }

    // MARK: - 关闭

    private func close() {
        guard !closing else { return }
        closing = true
        withAnimation(.easeOut(duration: 0.18)) {
            appeared = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            onClose()
        }
    }
}
