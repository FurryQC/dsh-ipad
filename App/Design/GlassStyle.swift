import SwiftUI
import UIKit

/// 液态玻璃的档位。off 只是不给面板加背景，布局照旧。
enum GlassMode: String, CaseIterable, Codable {
    case off
    case subtle
    case strong
}

/// 玻璃面板的可调参数。强度、染色、模糊分开存：调其中一个不会牵动其它。
struct GlassSettings: Codable, Equatable {
    /// 档位。off 时 dshGlass 只留一个透明背景，什么都不画。
    var mode: GlassMode = .subtle
    /// 材料层的不透明度 0...1。拉满会把壁纸彻底糊死，面板就变成一块灰。
    var strength: Double = 0.85
    /// 染色名："neutral" / "blue" / "warm" / "cool"。存字符串，以后加色不用动存档。
    var tint: String = "neutral"
    /// 染色浓度 0...0.3。玻璃可以有颜色，但不能盖住壁纸。
    var tintAmount: Double = 0.06
    /// 额外毛玻璃强度 0...40。0 只保留 SwiftUI 材料，不再叠 UIKit 模糊层。
    var blur: Double = 18

    init() {}

    /// 染色的实际颜色。未知名字按 neutral 处理，坏存档不至于把面板变透明。
    var tintColor: Color {
        switch tint {
        case "blue":
            return Color(red: 0.36, green: 0.56, blue: 1.0)
        case "warm":
            return Color(red: 1.0, green: 0.72, blue: 0.42)
        case "cool":
            return Color(red: 0.40, green: 0.86, blue: 0.92)
        default:
            return Color(red: 1.0, green: 1.0, blue: 1.0)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case mode
        case strength
        case tint
        case tintAmount
        case blur
    }

    /// 早期版本没有这块设置。缺的字段补默认值，升级后不能因为解码失败退回默认值。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decodeIfPresent(GlassMode.self, forKey: .mode) ?? .subtle
        strength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 0.85
        tint = try container.decodeIfPresent(String.self, forKey: .tint) ?? "neutral"
        tintAmount = try container.decodeIfPresent(Double.self, forKey: .tintAmount) ?? 0.06
        blur = try container.decodeIfPresent(Double.self, forKey: .blur) ?? 18
    }
}

/// 玻璃参数的唯一入口。改一处就落盘：这些值都是滑杆拖出来的，没有"确认"按钮。
@MainActor
final class GlassStore: ObservableObject {
    static let shared = GlassStore()

    private static let settingsKey = "dsh.glass"

    @Published var settings: GlassSettings {
        didSet { persist() }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: GlassStore.settingsKey),
           let stored = try? JSONDecoder().decode(GlassSettings.self, from: data) {
            settings = stored
        } else {
            settings = GlassSettings()
        }
    }

    /// 一次改多个字段时用这个，省得连续写好几遍 settings 触发多次落盘。
    func update(_ mutate: (inout GlassSettings) -> Void) {
        var next = settings
        mutate(&next)
        settings = next
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: GlassStore.settingsKey)
    }
}

/// 面板的底：材料 → 染色 → 可选 UIKit 毛玻璃 → 描边 → 阴影。
/// 单独一层，是为了 strong 档的渐变描边只描面板边缘、不描内容。
private struct GlassPanelBackdrop: View {
    let settings: GlassSettings
    let radius: CGFloat

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    var body: some View {
        ZStack {
            shape
                .fill(.ultraThinMaterial)
                .opacity(min(1, max(0, settings.strength)))

            shape
                .fill(settings.tintColor)
                .opacity(min(0.3, max(0, settings.tintAmount)))

            // SwiftUI 的材料糊不到底下的壁纸时，这层 UIKit 模糊才真的把背景化开。
            if settings.blur > 0.5 {
                GlassBlurBackdrop(style: .systemUltraThinMaterialDark,
                                  intensity: settings.blur / 40)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }

            shape
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)

            // strong 档加一道内侧高光：上亮下暗，边缘才像真玻璃。
            if settings.mode == .strong {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.26), Color.white.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
        }
        .shadow(color: Color.black.opacity(0.35), radius: 20, x: 0, y: 8)
    }
}

/// 一层可以按 alpha 调强度的 UIVisualEffectView。SwiftUI 的 .blur 对底下已经是
/// 独立图层的视图不起作用，只能借 UIKit 的毛玻璃。
private struct GlassBlurBackdrop: UIViewRepresentable {
    let style: UIBlurEffect.Style
    let intensity: Double

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.isUserInteractionEnabled = false
        view.alpha = CGFloat(min(1, max(0, intensity)))
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        view.effect = UIBlurEffect(style: style)
        view.alpha = CGFloat(min(1, max(0, intensity)))
    }
}

/// 液态玻璃。所有参数在 GlassStore 里，运行时改立刻生效。
struct GlassPanelModifier: ViewModifier {
    @ObservedObject private var store: GlassStore
    private let radius: CGFloat

    init(radius: CGFloat = 26, store: GlassStore = GlassStore.shared) {
        _store = ObservedObject(wrappedValue: store)
        self.radius = radius
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if store.settings.mode == .off {
            content.background(Color.clear)
        } else {
            content.background(GlassPanelBackdrop(settings: store.settings, radius: radius))
        }
    }
}

extension View {
    /// 给内容垫一块液态玻璃面板。radius 跟着内容的圆角走，边缘才对得上。
    func dshGlass(radius: CGFloat = 26) -> some View {
        modifier(GlassPanelModifier(radius: radius))
    }
}
