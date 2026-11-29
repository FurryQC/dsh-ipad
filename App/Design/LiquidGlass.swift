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
/// 背板比卡片四周各大 `bleed` 点，再整块交给 `LiquidGlass.metal` 的 `dshLiquidGlass`：
/// 着色器只用卡片圆角矩形内的像素，边缘那 24 点沿外法线去采样卡片**外面**的画面，
/// 于是玻璃边上真的能看见被弯折进来的壁纸；中间保持清晰。参数顺序和 metal 里的签名
/// 一一对应，不能动。
///
/// 层序固定：content 在最上，背板在 content 的 `.background` 里；背板整体
/// `allowsHitTesting(false)`，外扩的那圈由着色器输出全透明，既不会溢出成黑块，
/// 也不会截走任何点击。
struct LiquidGlassCard<Backdrop: View, Content: View>: View {
    private let radius: CGFloat
    private let tint: Color
    private let tintAmount: Double
    private let refraction: Double
    private let dispersion: Double
    private let noise: Double
    private let strength: Double
    private let canvas: GlassBackdropCanvas
    private let backdrop: Backdrop
    private let content: Content

    /// 背板比卡片外扩的宽度。要够放下最大折射位移（42 点），否则边缘会采到画布外。
    /// 着色器里按「画布比卡片大一圈」反推卡片位置，不单独接收这个值 —— 改这里不用改 metal。
    private static var bleed: CGFloat { 56 }

    init(radius: CGFloat = 26,
         tint: Color = Color.white,
         tintAmount: Double = 0.06,
         refraction: Double = 0.55,
         dispersion: Double = 0.45,
         noise: Double = 0.06,
         strength: Double = 0.85,
         canvas: GlassBackdropCanvas = .screen,
         @ViewBuilder backdrop: () -> Backdrop,
         @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.tint = tint
        self.tintAmount = tintAmount
        self.refraction = refraction
        self.dispersion = dispersion
        self.noise = noise
        self.strength = strength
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

    /// 背板：把画布尺寸的活体视图按全局坐标对到卡片左上角，**四周外扩 `bleed`** 后进着色器。
    /// 外扩是为了让着色器能采样到卡片外面的真实画面（否则边缘没有折射）。
    private func plate(cardSize: CGSize, cardFrame: CGRect) -> some View {
        let bleed = Self.bleed
        let corner = min(radius, min(cardSize.width, cardSize.height) * 0.5)
        // 屏幕左上角在外扩画布坐标里的位置：先把画布钉在卡片背后，再补上外扩量。
        let dx = canvas.origin.x - cardFrame.minX + bleed
        let dy = canvas.origin.y - cardFrame.minY + bleed
        let plateSize = CGSize(width: cardSize.width + bleed * 2, height: cardSize.height + bleed * 2)

        return ZStack(alignment: .topLeading) {
            // 先铺一层不透明底色：卡片贴着屏幕边时，外扩画布有一部分不在壁纸里，
            // 这里的采样必须仍有颜色 —— 采到透明像素就是黑边。着色器还会把采样点
            // 再夹进下面的壁纸矩形，所以这层底色只负责让整块背板不透明。
            Theme.bg
            backdrop
                .frame(width: canvas.size.width, height: canvas.size.height)
                .offset(x: dx, y: dy)
        }
        .frame(width: plateSize.width, height: plateSize.height, alignment: .topLeading)
        .modifier(
            LiquidGlassShader(
                canvasSize: plateSize,
                cardSize: cardSize,
                // 壁纸（屏幕）矩形在背板局部坐标里的位置，着色器用它夹住采样点。
                sourceRect: CGRect(x: dx, y: dy, width: canvas.size.width, height: canvas.size.height),
                radius: corner,
                refraction: refraction,
                dispersion: dispersion,
                noise: noise,
                tint: tint,
                tintAmount: tintAmount,
                strength: strength
            )
        )
        // 着色器把卡片对齐在画布中心；把整块画布推回卡片自己的位置。
        .offset(x: -bleed, y: -bleed)
        .allowsHitTesting(false)
    }
}

/// 把背板交给 Metal 着色器。低版本没有 layerEffect，原样返回。
private struct LiquidGlassShader: ViewModifier {
    let canvasSize: CGSize
    let cardSize: CGSize
    let sourceRect: CGRect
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
            // 位移最大 42 点，留到 96 点足够覆盖外扩画布内的采样。
            base.layerEffect(shader, maxSampleOffset: CGSize(width: 96, height: 96))
        } else {
            base
        }
    }

    @available(iOS 17.0, *)
    private var shader: Shader {
        // 参数顺序必须和 LiquidGlass.metal 里 dshLiquidGlass 的签名一致。
        ShaderLibrary.default.dshLiquidGlass(
            .float2(Float(canvasSize.width), Float(canvasSize.height)),
            .float2(Float(cardSize.width), Float(cardSize.height)),
            .float4(
                Float(sourceRect.minX),
                Float(sourceRect.minY),
                Float(sourceRect.width),
                Float(sourceRect.height)
            ),
            .float(Float(radius)),
            .float2(Float(refraction), Float(dispersion)),
            .float(Float(noise)),
            .color(tint),
            .float(Float(tintAmount)),
            .float(Float(strength))
        )
    }
}
