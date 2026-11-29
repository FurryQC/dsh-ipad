import SwiftUI
import UIKit

/// 背板画布：卡片背后那块“屏幕”在全局坐标里的原点与尺寸。
///
/// 卡片只知道自己被放在屏幕的哪一块。把整块画布尺寸的活体壁纸视图按这个原点平移，
/// 卡片背景就正好对上屏幕里真实壁纸的同一块区域 —— 壁纸在动，卡片里的折射也跟着动。
struct GlassBackdropCanvas {
    var origin: CGPoint
    var size: CGSize

    /// 整屏。壁纸层铺满窗口，卡片背景按窗口尺寸对齐。
    static var screen: GlassBackdropCanvas {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let scene = scenes.first {
            let size = scene.coordinateSpace.bounds.size
            if size.width > 1, size.height > 1 {
                return GlassBackdropCanvas(origin: .zero, size: size)
            }
        }
        // 正常上屏时一定有场景；这里只是让离屏渲染不至于拿不到尺寸。
        return GlassBackdropCanvas(origin: .zero, size: CGSize(width: 1024, height: 768))
    }
}

/// layerEffect 是 iOS 17 才有的。独立成非泛型入口，调用方不用写泛型参数。
enum LiquidGlassSupport {
    static var isAvailable: Bool {
        if #available(iOS 17.0, *) {
            return true
        }
        return false
    }
}

/// 真·液态玻璃卡片：内容 + 一块实时折射的玻璃背板。
///
/// 折射源不是预渲染图片，而是调用方传进来的**活体视图**（通常是当前壁纸的完整视图）。
/// 做法：卡片量出自己的全局位置，把整块画布尺寸的活体视图平移到卡片背后，
/// 交给 `LiquidGlass.metal` 的 `dshLiquidGlass` 实时做透镜位移、色散、边缘亮线、
/// 内阴影和噪点。参数顺序和 metal 里的签名一一对应，不能动。
///
/// 层序固定：content 在最上，背板在 content 的 `.background` 里；背板整体
/// `allowsHitTesting(false)`，全屏画布先裁到卡片矩形再进 layerEffect，
/// 不会溢出卡片，也不会截走任何点击。
struct LiquidGlassCard<Backdrop: View, Content: View>: View {
    private let radius: CGFloat
    private let tint: Color
    private let tintAmount: Double
    private let refraction: Double
    private let dispersion: Double
    /// 实时背景在进着色器前额外加的一层 SwiftUI 模糊（点是实时视图，不是预烘焙图片）。
    /// 视频 / 网页层由 WallpaperSurface / HTMLWallpaperLayer 自己处理模糊，这里传 0。
    private let frostRadius: CGFloat
    private let noise: Double
    private let strength: Double
    /// 背板整体不透明度。玻璃本身有厚度，这里只用来微调，别压到透出重影。
    private let opacity: Double
    private let canvas: GlassBackdropCanvas
    private let backdrop: Backdrop
    private let content: Content

    init(radius: CGFloat = 26,
         tint: Color = Color.white,
         tintAmount: Double = 0.06,
         refraction: Double = 0.55,
         dispersion: Double = 0.45,
         frostRadius: CGFloat = 0,
         noise: Double = 0.22,
         strength: Double = 0.85,
         opacity: Double = 1,
         canvas: GlassBackdropCanvas = .screen,
         @ViewBuilder backdrop: () -> Backdrop,
         @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.tint = tint
        self.tintAmount = tintAmount
        self.refraction = refraction
        self.dispersion = dispersion
        self.frostRadius = frostRadius
        self.noise = noise
        self.strength = strength
        self.opacity = opacity
        self.canvas = canvas
        self.backdrop = backdrop()
        self.content = content()
    }

    var body: some View {
        content.background(
            GeometryReader { proxy in
                plate(cardSize: proxy.size, cardFrame: proxy.frame(in: .global))
            }
            .allowsHitTesting(false)
        )
    }

    /// 背板：把画布尺寸的活体视图按全局坐标对到卡片左上角，**外扩一圈**后进着色器。
    /// 外扩是为了让着色器能采样到卡片外面的真实画面（否则边缘没有折射）。
    private let bleed: CGFloat = 48

    private func plate(cardSize: CGSize, cardFrame: CGRect) -> some View {
        let corner = min(radius, min(cardSize.width, cardSize.height) * 0.5)
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        // 卡片左上角在画布坐标里的位置：负偏移就是“把屏幕钉在卡片背后”。
        let dx = canvas.origin.x - cardFrame.minX
        let dy = canvas.origin.y - cardFrame.minY
        let expanded = CGSize(width: cardSize.width + bleed * 2, height: cardSize.height + bleed * 2)

        return ZStack(alignment: .topLeading) {
            backdrop
                .frame(width: canvas.size.width, height: canvas.size.height)
                .offset(x: dx + bleed, y: dy + bleed)
        }
        .frame(width: expanded.width, height: expanded.height, alignment: .topLeading)
        // 把外扩画布往左上推回卡片位置：卡片本体仍然正好压在 content 背后。
        .offset(x: -bleed, y: -bleed)
        .blur(radius: max(0, frostRadius))
        .modifier(
            LiquidGlassShader(
                size: cardSize,
                bleed: bleed,
                radius: corner,
                refraction: refraction,
                dispersion: dispersion,
                noise: noise,
                tint: tint,
                tintAmount: tintAmount,
                strength: strength
            )
        )
        .clipShape(shape)
        .opacity(min(1, max(0.5, opacity)))
        .allowsHitTesting(false)
    }
}

/// 把背板交给 Metal 着色器。低版本没有 layerEffect，原样返回。
private struct LiquidGlassShader: ViewModifier {
    let size: CGSize
    let bleed: CGFloat
    let radius: CGFloat
    let refraction: Double
    let dispersion: Double
    let noise: Double
    let tint: Color
    let tintAmount: Double
    let strength: Double

    func body(content: Content) -> some View {
        shaderEffect(content)
    }

    @ViewBuilder
    private func shaderEffect<Base: View>(_ base: Base) -> some View {
        if #available(iOS 17.0, *) {
            base.layerEffect(shader, maxSampleOffset: CGSize(width: 120, height: 120))
        } else {
            base
        }
    }

    @available(iOS 17.0, *)
    private var shader: Shader {
        // 参数顺序必须和 LiquidGlass.metal 里 dshLiquidGlass 的签名一致。
        ShaderLibrary.default.dshLiquidGlass(
            .float2(Float(size.width), Float(size.height)),
            .float(Float(bleed)),
            .float(Float(radius)),
            .float(Float(refraction)),
            .float(Float(dispersion)),
            .float(Float(noise)),
            .color(tint),
            .float(Float(tintAmount)),
            .float(Float(strength))
        )
    }
}
