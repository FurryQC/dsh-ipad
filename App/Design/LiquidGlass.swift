import SwiftUI
import UIKit

/// 真·液态玻璃卡片：内容 + 一块会折射的背景板。
///
/// 做法：把 App 自己画的壁纸在卡片范围内居中裁一块当"背景"，交给
/// `LiquidGlass.metal` 的 `dshLiquidGlass` 做透镜位移、色散、边缘亮线、内阴影和噪点，
/// 走 SwiftUI 的 layerEffect（iOS 17+），不需要自建 MTKView。
///
/// 背景图拿不到的情况（视频壁纸、HTML 壁纸、或者还没设壁纸）：用系统材质当真背景模糊，
/// 折射归零，但高光、亮边、内阴影、色散、噪点仍然走同一个着色器 —— 不能退回纯毛玻璃。
struct LiquidGlassCard<Content: View>: View {
    private let image: UIImage?
    private let radius: CGFloat
    private let tint: Color
    private let tintAmount: Double
    private let refraction: Double
    private let dispersion: Double
    private let blur: Double
    private let noise: Double
    private let strength: Double
    /// 背板整体不透明度。玻璃本身有厚度，这里只用来微调，别压到透出重影。
    private let opacity: Double
    private let content: Content

    init(image: UIImage?,
         radius: CGFloat = 26,
         tint: Color = Color.white,
         tintAmount: Double = 0.06,
         refraction: Double = 0.55,
         dispersion: Double = 0.45,
         blur: Double = 18,
         noise: Double = 0.22,
         strength: Double = 0.85,
         opacity: Double = 1,
         @ViewBuilder content: () -> Content) {
        self.image = image
        self.radius = radius
        self.tint = tint
        self.tintAmount = tintAmount
        self.refraction = refraction
        self.dispersion = dispersion
        self.blur = blur
        self.noise = noise
        self.strength = strength
        self.opacity = opacity
        self.content = content()
    }

    /// layerEffect 是 iOS 17 才有的。低了就没有折射，调用方要退回材质背板。
    static var isAvailable: Bool {
        if #available(iOS 17.0, *) {
            return true
        }
        return false
    }

    var body: some View {
        content.background(
            GeometryReader { proxy in
                plate(size: proxy.size)
            }
        )
    }

    /// 预模糊半径。厚度调大时背景更糊，但不能糊到看不出位移 —— 9pt 是上限。
    private var frostRadius: CGFloat {
        min(9, max(0, CGFloat(blur) * 0.4))
    }

    @ViewBuilder
    private func plate(size: CGSize) -> some View {
        if let image = image, size.width > 4, size.height > 4 {
            refractingPlate(size: size, refraction: refraction) {
                ZStack {
                    // 壁纸带透明像素时不能漏底，垫一层主题底色。
                    Rectangle()
                        .fill(Theme.surface)

                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .blur(radius: frostRadius)
                        .clipped()
                }
            }
        } else {
            refractingPlate(size: size, refraction: 0) {
                Rectangle()
                    .fill(.ultraThinMaterial)
            }
        }
    }

    private func refractingPlate<Backdrop: View>(size: CGSize,
                                                 refraction: Double,
                                                 @ViewBuilder backdrop: () -> Backdrop) -> some View {
        ZStack {
            backdrop()

            Rectangle()
                .fill(tint)
                .opacity(min(0.3, max(0, tintAmount)))
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .modifier(
            LiquidGlassShader(
                size: size,
                radius: min(radius, min(size.width, size.height) * 0.5),
                refraction: refraction,
                dispersion: dispersion,
                noise: noise,
                tint: tint,
                tintAmount: tintAmount,
                strength: strength
            )
        )
        .opacity(min(1, max(0.5, opacity)))
    }
}

/// 把背景板交给 Metal 着色器。低版本没有 layerEffect，原样返回。
private struct LiquidGlassShader: ViewModifier {
    let size: CGSize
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
            base.layerEffect(shader, maxSampleOffset: CGSize(width: 72, height: 72))
        } else {
            base
        }
    }

    @available(iOS 17.0, *)
    private var shader: Shader {
        // 参数顺序必须和 LiquidGlass.metal 里 dshLiquidGlass 的签名一致。
        ShaderLibrary.default.dshLiquidGlass(
            .float2(Float(size.width), Float(size.height)),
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
