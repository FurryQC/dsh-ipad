import SwiftUI
import UIKit

/// 玻璃面板的可调参数。改这里会落 UserDefaults，所有 dshGlass 面板立刻跟着变。
struct GlassSettings: Codable, Equatable {
    /// 玻璃风格："legacy" 是最早那版模糊；"liquid" 是新的液态玻璃。
    /// 存字符串，缺字段或非法值都按 legacy 处理，升级后不会突然变成另一种观感。
    var style: String = "legacy"
    /// 折射强度 0...1：边缘把背景往里弯多少。0 就只剩高光。
    var refraction: Double = 0.55
    /// 模糊程度 0...1：0 完全不糊，1 最糊。
    var blurAmount: Double = 0.2

    init() {}

    /// 是否使用新液态玻璃。未知值一律按老的模糊处理。
    var isLiquid: Bool { style == "liquid" }

    private enum CodingKeys: String, CodingKey {
        case style
        case refraction
        case blurAmount
    }

    /// 早期版本没有这块设置。缺的字段补默认值，旧存档里的多余字段直接忽略。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawStyle = try container.decodeIfPresent(String.self, forKey: .style)
        style = rawStyle == "liquid" ? "liquid" : "legacy"
        refraction = try container.decodeIfPresent(Double.self, forKey: .refraction) ?? 0.55
        blurAmount = try container.decodeIfPresent(Double.self, forKey: .blurAmount) ?? 0.2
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

/// 低版本兜底背板：系统不提供 layerEffect 时，液态玻璃退回一层薄材质加细描边。
/// 阴影放在外面的 DshGlass 里：半透明材质自己带阴影会把影子透进面板。
private struct GlassBackdrop: View {
    let radius: CGFloat
    let cardOpacity: Double

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    var body: some View {
        shape
            .fill(.ultraThinMaterial)
            .opacity(min(1, max(0.15, cardOpacity)))
            .overlay(
                shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
    }
}

/// 卡片背板。legacy 分支用「卡片不透明度」压材质；
/// liquid 是实时折射，卡片本身不透明（半透明会和背后的真壁纸叠出黑边）。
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

    /// 设置页同页拖着滑杆时，@AppStorage 在 fullScreenCover 里不保证同一帧把新值送进 body；
    /// 每次重绘直接从 defaults 取一次，拿到的就是刚写进去的值。
    private var cardOpacity: Double {
        let raw = UserDefaults.standard.object(forKey: "dsh.cardOpacity") as? Double
        return min(1, max(0.15, raw ?? storedCardOpacity))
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

    /// 新液态玻璃：真折射走 LiquidGlassCard（Metal 位移），系统不满足时退回材质背板。
    private func liquid(_ content: Content) -> some View {
        liquidSurface(content)
            .shadow(color: Color.black.opacity(0.34), radius: 20, x: 0, y: 9)
    }

    @ViewBuilder
    private func liquidSurface(_ content: Content) -> some View {
        if !LiquidGlassSupport.isAvailable {
            // iOS 17 以下没有 layerEffect，只能退回材质。
            content.background(
                GlassBackdrop(
                    radius: radius,
                    cardOpacity: cardOpacity
                )
            )
        } else {
            // backdrop 是活着的壁纸视图，不是截图：卡片量出自己在窗口里的位置后，
            // LiquidGlassCard 把窗口大小的壁纸按窗口坐标对到卡片背后，再交给 layerEffect 实时位移。
            // 玻璃是不透明透镜，不再按「卡片不透明度」压 alpha —— 否则阴影和背板会透上来发黑。
            LiquidGlassCard(
                radius: radius,
                refraction: settings.refraction,
                blurAmount: settings.blurAmount,
                backdrop: {
                    GlassLiveWallpaper(store: wallpaper)
                },
                content: {
                    content
                }
            )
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

    /// 照片的折射源：壁纸层自己的模糊关掉，模糊改由卡片的「模糊程度」参数统一控制；
    /// 视频不能这么干：它的模糊是盖上去的毛玻璃。
    private var photoBackdropSettings: WallpaperSettings {
        var settings = store.settings
        if !settings.hasVideo {
            settings.blur = 0
        }
        return settings
    }

    /// 照片/视频外扩：和 `WallpaperBackground` 的壁纸分支同一个比例（多放大 4% 再裁）。
    /// 两边不一致时玻璃里的画面会比背后大一圈，看着就是错位。
    /// `SettingsBackdrop`（App/SettingsPage.swift）没有这一层，所以设置页上的卡片
    /// 仍会比真实底图大 4% —— 那是另一处，要改它就得动本文件以外的文件。
    private static let overscan: CGFloat = 1.04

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
            .scaleEffect(Self.overscan)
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
