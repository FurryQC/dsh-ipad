import SwiftUI
import UIKit

/// 液态玻璃的档位。off 退回不透明深色卡片，still 保留卡片轮廓和阴影。
enum GlassMode: String, CaseIterable, Codable {
    case off
    case subtle
    case strong

    /// 设置页里直接显示的短名。
    var title: String {
        switch self {
        case .off: return "关"
        case .subtle: return "轻"
        case .strong: return "强"
        }
    }

    /// 档位说明，放在实时预览下面。说清楚它到底改了什么。
    var summary: String {
        switch self {
        case .off:
            return "不透明深色卡片，不画材质。壁纸完全挡在面板后面。"
        case .subtle:
            return "薄玻璃：边缘只有很轻的折射，靠高光和亮边把轮廓提起来，壁纸透上来但内容照样读得清。"
        case .strong:
            return "厚玻璃：折射和色散更重，亮边和外发光更明显，像一块压在壁纸上的厚玻璃。"
        }
    }
}

/// 玻璃面板的可调参数。改这里会落 UserDefaults，所有 dshGlass 面板立刻跟着变。
struct GlassSettings: Codable, Equatable {
    /// 玻璃风格："legacy" 是最早那版模糊；"liquid" 是新的液态玻璃。
    /// 存字符串，缺字段或非法值都按 legacy 处理，升级后不会突然变成另一种观感。
    var style: String = "legacy"
    /// 档位。只对 liquid 生效。
    var mode: GlassMode = .subtle
    /// 精细强度 0...1：同时压材质浓度和高光浓度。
    /// 注意：这是模拟值，不是 UIBlurEffect 的真实半径 —— SwiftUI 不开放那个参数。
    var strength: Double = 0.85
    /// 染色名："neutral" / "blue" / "warm" / "cool"。存字符串，以后加色不用动存档。
    var tint: String = "neutral"
    /// 染色浓度 0...0.3。玻璃可以有颜色，但不能盖住壁纸。
    var tintAmount: Double = 0.06
    /// 材质厚度档位 0...40（6 薄 / 18 中 / 32 厚）。legacy 风格用它挑 Material 档位；
    /// 液态玻璃用它决定预模糊半径和折射带的厚度。不是系统模糊的精确半径 —— SwiftUI 不开放那个参数。
    var blur: Double = 18
    /// 折射强度 0...1：边缘把背景往里弯多少。真液态玻璃的核心参数，0 就只剩高光。
    var refraction: Double = 0.55
    /// 色散 0...1：RGB 三通道错开多少，边缘会有一圈很淡的彩虹边。
    var dispersion: Double = 0.45
    /// 噪点 0...1：磨砂颗粒。0 是抛光玻璃，1 是明显的砂面。
    var noise: Double = 0.22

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

    /// 设置页用：把当前 blur 映射成「薄 / 中 / 厚」。
    var thicknessTitle: String {
        if blur < 10 { return "薄" }
        if blur < 22 { return "中" }
        return "厚"
    }

    /// 是否使用新液态玻璃。未知值一律按老的模糊处理。
    var isLiquid: Bool { style == "liquid" }

    /// 风格说明，放在二选一下面。
    var styleSummary: String {
        if isLiquid {
            return "液态玻璃：Metal 对着壁纸做边缘折射和色散，再叠高光、亮边、内阴影和噪点，下面这些参数都能调。"
        }
        return "模糊：一块薄材质加一道白边，就是最早的观感。只有「卡片不透明度」影响它，没有其它参数。"
    }

    private enum CodingKeys: String, CodingKey {
        case style
        case mode
        case strength
        case tint
        case tintAmount
        case blur
        case refraction
        case dispersion
        case noise
    }

    /// 早期版本没有这块设置。缺的字段补默认值，升级后不能因为解码失败退回默认值。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawStyle = try container.decodeIfPresent(String.self, forKey: .style)
        style = rawStyle == "liquid" ? "liquid" : "legacy"
        mode = try container.decodeIfPresent(GlassMode.self, forKey: .mode) ?? .subtle
        strength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 0.85
        tint = try container.decodeIfPresent(String.self, forKey: .tint) ?? "neutral"
        tintAmount = try container.decodeIfPresent(Double.self, forKey: .tintAmount) ?? 0.06
        blur = try container.decodeIfPresent(Double.self, forKey: .blur) ?? 18
        // b39 才有的三个参数。旧存档没有它们，补默认值就行。
        refraction = try container.decodeIfPresent(Double.self, forKey: .refraction) ?? 0.55
        dispersion = try container.decodeIfPresent(Double.self, forKey: .dispersion) ?? 0.45
        noise = try container.decodeIfPresent(Double.self, forKey: .noise) ?? 0.22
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

    /// 参数没变、但面板要重画时用（例如「卡片不透明度」改了，它不在 GlassSettings 里）。
    /// @Published 每次赋值都会发 objectWillChange，这里借它把观察者叫醒。
    func refresh() {
        settings = settings
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: GlassStore.settingsKey)
    }
}

/// 液态玻璃背板，从下到上四层（legacy 风格不走这里）：
/// 1. Material —— 系统提供的真实背景模糊，厚度按 settings.blur 挑档；
/// 2. 染色 —— tintColor 的极淡一层，给面板冷暖；
/// 3. 斜向高光 —— 左上亮、右下几乎没有，是"玻璃"读起来的关键；
/// 4. 描边 —— 1px 渐变亮边，strong 档再压一层色边。
/// 阴影放在外面的 DshGlass 里：半透明材质自己带阴影会把影子透进面板。
private struct GlassBackdrop: View {
    let settings: GlassSettings
    let radius: CGFloat
    let cardOpacity: Double

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    private var strength: Double {
        min(1, max(0, settings.strength))
    }

    /// 系统只给四档 Material。用厚度值挑档，等于用"材质的深浅"模拟模糊程度。
    private var material: Material {
        switch settings.blur {
        case ..<10: return .ultraThinMaterial
        case ..<22: return .thinMaterial
        case ..<32: return .regularMaterial
        default: return .thickMaterial
        }
    }

    /// 材质浓度。cardOpacity 是外观里的总不透明度，strength 是在这个总闸下面再细调。
    private var materialOpacity: Double {
        let base = 0.45 + 0.55 * strength
        let card = min(1, max(0.15, cardOpacity))
        switch settings.mode {
        case .off:
            return 1
        case .subtle:
            return card * base
        case .strong:
            return card * (0.62 + 0.38 * base)
        }
    }

    /// 高光起点。strong 比 subtle 亮一档，和档位说明对得上。
    private var sheenTop: Double {
        switch settings.mode {
        case .off: return 0
        case .subtle: return 0.05 + 0.09 * strength
        case .strong: return 0.10 + 0.12 * strength
        }
    }

    /// 高光终点压到近乎没有，亮部才会只贴着左上角。
    private var sheenEnd: Double {
        settings.mode == .strong ? 0.035 : 0.02
    }

    private var rimTop: Double {
        switch settings.mode {
        case .off: return 0.08
        case .subtle: return 0.16
        case .strong: return 0.34
        }
    }

    var body: some View {
        if settings.mode == .off {
            shape
                .fill(Theme.surface.opacity(0.92))
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        } else {
            ZStack {
                shape
                    .fill(material)
                    .opacity(materialOpacity)

                shape
                    .fill(settings.tintColor)
                    .opacity(min(0.3, max(0, settings.tintAmount)))

                shape
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: Color.white.opacity(sheenTop), location: 0),
                                .init(color: Color.white.opacity(sheenTop * 0.32), location: 0.46),
                                .init(color: Color.white.opacity(sheenEnd), location: 1)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(rimTop), location: 0),
                            .init(color: Color.white.opacity(0.12), location: 0.55),
                            .init(color: Color.white.opacity(0.04), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )

                // strong 档：贴着色相再收一圈边，玻璃的厚度感就出来了。
                if settings.mode == .strong {
                    shape.strokeBorder(settings.tintColor.opacity(0.16 * strength), lineWidth: 1.5)
                }
            }
        }
    }
}

/// 卡片背板。两条分支共用同一个「卡片不透明度」：
/// legacy 是薄材质整块压 opacity，liquid 是活体壁纸实时折射再按卡片值收浓。
struct DshGlass: ViewModifier {
    @ObservedObject private var store: GlassStore
    /// 液态玻璃的折射源。壁纸换了、视频动了，面板里的折射跟着动。
    @ObservedObject private var wallpaper: WallpaperStore
    /// 只用来在 UserDefaults 里的值变化时叫醒重绘，实际取值见 cardOpacity。
    @AppStorage("dsh.cardOpacity") private var storedCardOpacity: Double = 0.72
    private let radius: CGFloat

    /// image 是旧接口，只为设置页预览那个调用点还能编译。
    /// 折射源已经换成实时壁纸视图，预渲染图片不再进 layerEffect。
    init(radius: CGFloat = 26,
         image: UIImage? = nil,
         store: GlassStore = GlassStore.shared,
         wallpaper: WallpaperStore = WallpaperStore.shared) {
        _store = ObservedObject(wrappedValue: store)
        _wallpaper = ObservedObject(wrappedValue: wallpaper)
        self.radius = radius
        _ = image
    }

    private var settings: GlassSettings { store.settings }

    private var strength: Double {
        min(1, max(0, settings.strength))
    }

    /// 设置页同页拖着滑杆时，@AppStorage 在 fullScreenCover 里不保证同一帧把新值送进 body；
    /// 每次重绘直接从 defaults 取一次，拿到的就是刚写进去的值。
    private var cardOpacity: Double {
        let raw = UserDefaults.standard.object(forKey: "dsh.cardOpacity") as? Double
        return min(1, max(0.15, raw ?? storedCardOpacity))
    }

    /// 液态玻璃内部必须清晰（模糊是"磨砂"，不是玻璃）；这里最多留 0.8pt 的极轻微柔化，
    /// 真正让边缘变形的是着色器里的位移，不是模糊。视频 / 网页层自己有模糊处理，返回 0。
    private var frostRadius: CGFloat {
        let wallpaperSettings = wallpaper.settings
        if wallpaperSettings.hasVideo || wallpaperSettings.hasHTML {
            return 0
        }
        return min(0.8, max(0, CGFloat(settings.blur) * 0.04))
    }

    func body(content: Content) -> some View {
        Group {
            if settings.isLiquid {
                liquid(content)
            } else {
                legacy(content)
            }
        }
    }

    /// 最早的模糊卡片：整块 ultraThinMaterial 压卡片不透明度，白描边和阴影固定，不做高光。
    private func legacy(_ content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .opacity(cardOpacity)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.38), radius: 22, x: 0, y: 10)
    }

    /// 新液态玻璃：真折射走 LiquidGlassCard（Metal 位移 + 色散），关档或系统不满足时退回材质背板。
    private func liquid(_ content: Content) -> some View {
        liquidSurface(content)
            .shadow(
                color: Color.black.opacity(settings.mode == .off ? 0.30 : 0.34),
                radius: settings.mode == .off ? 14 : 20,
                x: 0,
                y: settings.mode == .off ? 6 : 9
            )
            .shadow(
                color: settings.mode == .strong
                    ? settings.tintColor.opacity(0.20 * strength)
                    : Color.clear,
                radius: settings.mode == .strong ? 24 : 0,
                x: 0,
                y: 0
            )
    }

    @ViewBuilder
    private func liquidSurface(_ content: Content) -> some View {
        if settings.mode == .off || !LiquidGlassSupport.isAvailable {
            // 关档就是一块不透明面板；iOS 17 以下没有 layerEffect，也只能退回材质。
            content.background(
                GlassBackdrop(
                    settings: settings,
                    radius: radius,
                    cardOpacity: cardOpacity
                )
            )
        } else {
            // backdrop 是活着的壁纸视图，不是截图：卡片量出自己在全屏里的位置后，
            // LiquidGlassCard 把整块屏幕大小的壁纸平移对齐到卡片左上角，再交给 layerEffect 实时位移。
            LiquidGlassCard(
                radius: radius,
                tint: settings.tintColor,
                tintAmount: settings.tintAmount,
                refraction: settings.refraction,
                dispersion: settings.dispersion,
                frostRadius: frostRadius,
                noise: settings.noise,
                strength: glassStrength,
                // 卡片不透明度从「整块材质压暗」改成「背板透一点」：玻璃太透会和背后的
                // 真壁纸叠出重影，所以最低只压到 0.55。
                opacity: 0.55 + 0.45 * cardOpacity,
                backdrop: {
                    GlassLiveWallpaper(store: wallpaper)
                },
                content: {
                    content
                }
            )
        }
    }

    /// 档位影响的不只是材质浓度：强档的高光更亮、折射带也更实。
    private var glassStrength: Double {
        switch settings.mode {
        case .off:
            return 0
        case .subtle:
            return 0.55 + 0.35 * strength
        case .strong:
            return 0.85 + 0.15 * strength
        }
    }
}

/// 卡片背后的活体壁纸。跟 WallpaperBackground 用同一套渲染分支，
/// 但不带内容、不吃点击：它只负责给 layerEffect 提供实时像素。
private struct GlassLiveWallpaper: View {
    @ObservedObject var store: WallpaperStore

    var body: some View {
        ZStack {
            Theme.bg
            wallpaper
        }
        .clipped()
        .allowsHitTesting(false)
    }

    /// 照片的折射源：壁纸层自己的模糊关掉，让 LiquidGlassCard 的 frostRadius 成为唯一一层模糊。
    /// 否则卡片里的折射源会比屏幕上的壁纸糊一倍。视频不能这么干：它的模糊是盖上去的毛玻璃。
    private var photoBackdropSettings: WallpaperSettings {
        var settings = store.settings
        if !settings.hasVideo {
            settings.blur = 0
        }
        return settings
    }

    @ViewBuilder
    private var wallpaper: some View {
        if store.settings.hasHTML {
            HTMLWallpaperLayer(
                url: store.htmlURLForDisplay,
                reloadToken: store.htmlReloadToken,
                blur: store.settings.blur,
                dim: store.settings.dim,
                paused: !store.isActive || store.settings.lowPower
            )
        } else if store.settings.hasImage {
            WallpaperSurface(
                image: store.image,
                videoURL: store.videoURLForPlayback,
                settings: photoBackdropSettings,
                autoPlay: store.isActive && !store.settings.lowPower,
                onVideoPlay: nil
            )
            .scaleEffect(1.04)
        } else {
            ZStack {
                Theme.bgGradient
                RadialGradient(
                    colors: [Theme.accent.opacity(0.10), Theme.accent.opacity(0.0)],
                    center: .top,
                    startRadius: 0,
                    endRadius: 620
                )
            }
        }
    }
}

extension View {
    /// 给内容垫一块卡片背板，按玻璃设置里的风格走模糊或液态玻璃。
    /// radius 跟着内容的圆角走，边缘才对得上。
    /// image 只为兼容旧的调用处保留；液态玻璃的折射源现在是实时壁纸视图。
    func dshGlass(radius: CGFloat = 26, image: UIImage? = nil) -> some View {
        modifier(DshGlass(radius: radius, image: image))
    }
}
