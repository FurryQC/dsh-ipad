import SwiftUI
import UIKit

/// 背板画布：真实壁纸在**窗口**里占的那块矩形。
///
/// 坐标系约定（动这里之前先读完，玻璃错位基本都是这条被破坏）：
/// - 单位一律是**点**。`layerEffect` 的 `position`、`maxSampleOffset`、`GeometryProxy.frame(in: .global)`、
///   `UIWindow.bounds` 全是点；任何一处乘 `displayScale` 都会在 2x 屏上错开一半或一倍。
/// - 只有一套坐标：**窗口点坐标**。原点在窗口左上角（含状态栏/安全区），`.global` 与 `UIWindow.bounds`
///   都在这套坐标里。
/// - 画布左上角在窗口里 = 卡片原点 - `bleed`，画布尺寸 = 窗口尺寸。画布内点 p 的窗口位置是
///   `p + cardOrigin - bleed`。
/// - 背板里的壁纸按「壁纸左上角 = 画布原点」摆，所以它在画布局部的偏移是
///   `canvasOrigin - (cardOrigin - bleed)`；板内采样点 s 的窗口坐标就是 `s + cardOrigin - bleed`，
///   正好是玻璃背后同一个窗口点。`refraction = 0` 时逐点相等，这是自检标准。
struct GlassBackdropCanvas {
    var origin: CGPoint
    var size: CGSize

    /// 承载当前界面的窗口。只认 `UIWindow`：`.global` 就是窗口坐标，而
    /// `UIWindowScene.coordinateSpace` 在分屏 / Stage Manager / 旋转之后可能和窗口对不上。
    static func current() -> GlassBackdropCanvas {
        if let bounds = hostingWindow()?.bounds, bounds.width > 1, bounds.height > 1 {
            return GlassBackdropCanvas(origin: .zero, size: bounds.size)
        }
        // 视图还没挂到窗口上（首帧）时才走这里：先信场景，再退固定尺寸，
        // 至少让离屏渲染也拿得到一块尺寸。
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let size = scene?.coordinateSpace.bounds.size, size.width > 1, size.height > 1 {
            return GlassBackdropCanvas(origin: .zero, size: size)
        }
        return GlassBackdropCanvas(origin: .zero, size: CGSize(width: 1024, height: 768))
    }

    private static func hostingWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let windows = scene?.windows else { return nil }
        return windows.first { $0.isKeyWindow } ?? windows.first { !$0.isHidden } ?? windows.first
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
/// 着色器只输出卡片圆角矩形内的像素，边缘那 24 点沿外法线去采样卡片**外面**的画面，
/// 于是玻璃边上真的能看见被弯折进来的壁纸；中间保持清晰。
///
/// 画布尺寸每次布局都从窗口现取（不在 init 里存）：旋转、分屏、Stage Manager 改窗口大小
/// 之后，卡片的 frame 会跟着重算，画布要是留着旧尺寸，背板里的壁纸就会整体缩放/错开。
///
/// 层序固定：content 在最上，背板在 content 的 `.background` 里；背板整体
/// `allowsHitTesting(false)`，外扩的那圈由着色器输出全透明，既不会溢出成黑块，
/// 也不会截走任何点击。
struct LiquidGlassCard<Backdrop: View, Content: View>: View {
    private let radius: CGFloat
    private let refraction: Double
    private let blurAmount: Double
    private let canvas: GlassBackdropCanvas?
    private let backdrop: Backdrop
    private let content: Content

    /// 背板比卡片外扩的宽度。要够放下最大折射位移（42 点），否则边缘会采到画布外。
    private static var bleed: CGFloat { 56 }

    init(radius: CGFloat = 26,
         refraction: Double = 0.55,
         blurAmount: Double = 0.2,
         canvas: GlassBackdropCanvas? = nil,
         @ViewBuilder backdrop: () -> Backdrop,
         @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.refraction = refraction
        self.blurAmount = blurAmount
        self.canvas = canvas
        self.backdrop = backdrop()
        self.content = content()
    }

    /// 模糊半径。0 完全清晰，1 对应 16 点，和设置页的百分比一一对应。
    private var blurRadius: CGFloat {
        CGFloat(min(1, max(0, blurAmount))) * 16
    }

    var body: some View {
        content.background(
            GeometryReader { proxy in
                plate(cardSize: proxy.size, cardFrame: proxy.frame(in: .global))
            }
            .allowsHitTesting(false)
        )
    }

    /// 背板：把窗口尺寸的活体壁纸按窗口坐标对到卡片左上角，**四周外扩 `bleed`** 后进着色器。
    /// 外扩是为了让着色器能采样到卡片外面的真实画面（否则边缘没有折射）。
    private func plate(cardSize: CGSize, cardFrame: CGRect) -> some View {
        let bleed = Self.bleed
        // 每次布局重取，窗口尺寸变了这里立刻跟上。
        let canvas = self.canvas ?? GlassBackdropCanvas.current()
        let corner = min(radius, min(cardSize.width, cardSize.height) * 0.5)
        let plateSize = CGSize(width: cardSize.width + bleed * 2, height: cardSize.height + bleed * 2)
        // 画布左上角在窗口里的位置：卡片原点往外让一个 bleed。
        let plateOrigin = CGPoint(x: cardFrame.minX - bleed, y: cardFrame.minY - bleed)
        // 壁纸左上角在画布局部坐标里的位置 = 画布原点 - 画布自己的窗口原点。
        let dx = canvas.origin.x - plateOrigin.x
        let dy = canvas.origin.y - plateOrigin.y
        // 卡片在画布局部的位置。着色器按它放圆角矩形，不再假设卡片/画布居中。
        let cardOriginInCanvas = CGPoint(x: cardFrame.minX - plateOrigin.x, y: cardFrame.minY - plateOrigin.y)

        return ZStack(alignment: .topLeading) {
            // 先铺一层不透明底色：卡片贴着屏幕边时，外扩画布有一部分不在壁纸里，
            // 这里的采样必须仍有颜色 —— 采到透明像素就是黑边。着色器还会把采样点
            // 再夹进下面的壁纸矩形，所以这层底色只负责让整块背板不透明。
            Theme.bg
            backdrop
                .frame(width: canvas.size.width, height: canvas.size.height)
                .offset(x: dx, y: dy)
                // 模糊在进着色器之前做：折射采样的是已经糊过的壁纸。
                // opaque 让边缘颜色外延，外扩那一圈不会吸进透明像素。
                .blur(radius: blurRadius, opaque: true)
        }
        .frame(width: plateSize.width, height: plateSize.height, alignment: .topLeading)
        .modifier(
            LiquidGlassShader(
                canvasSize: plateSize,
                cardSize: cardSize,
                cardOriginInCanvas: cardOriginInCanvas,
                // 壁纸矩形在背板局部坐标里的位置，着色器用它夹住采样点。
                sourceRect: CGRect(x: dx, y: dy, width: canvas.size.width, height: canvas.size.height),
                radius: corner,
                refraction: refraction
            )
        )
        // 画布的布局原点是卡片的左上角，画到窗口里要整体让回外扩量。
        .offset(x: -bleed, y: -bleed)
        .allowsHitTesting(false)
    }
}

/// 把背板交给 Metal 着色器。低版本没有 layerEffect，原样返回。
private struct LiquidGlassShader: ViewModifier {
    let canvasSize: CGSize
    let cardSize: CGSize
    let cardOriginInCanvas: CGPoint
    let sourceRect: CGRect
    let radius: CGFloat
    let refraction: Double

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
        // 参数顺序必须和 LiquidGlass.metal 里 dshLiquidGlass 的签名一致（position / layer 由 SwiftUI 注入）。
        ShaderLibrary.default.dshLiquidGlass(
            .float2(Float(canvasSize.width), Float(canvasSize.height)),
            .float2(Float(cardSize.width), Float(cardSize.height)),
            .float2(Float(cardOriginInCanvas.x), Float(cardOriginInCanvas.y)),
            .float4(
                Float(sourceRect.minX),
                Float(sourceRect.minY),
                Float(sourceRect.width),
                Float(sourceRect.height)
            ),
            .float(Float(radius)),
            .float(Float(refraction))
        )
    }
}
