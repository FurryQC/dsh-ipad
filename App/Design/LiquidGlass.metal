// 液态玻璃片元着色器。
//
// 自写实现，只参考公开的「玻璃折射」思路，没有复制任何第三方仓库的代码。
// 入口由 SwiftUI 的 layerEffect（iOS 17+）调用：dshLiquidGlass。
//
// 坐标系：position 相对于**外扩后的背板画布**（卡片尺寸 + 2*bleed，bleed 由 Swift 侧固定为 56）。
// 卡片在画布中居中，所以卡片中心就是画布中心。画布外扩的那圈只给边缘折射提供采样源，
// 着色器在卡片矩形之外返回全透明。
//
// 从下到上：
// 1. 圆角矩形 SDF —— 只有卡片内输出像素，边界 1 点软过渡抗锯齿；
// 2. 边缘折射 —— 沿外法线采样，越贴边位移越大，把玻璃外侧的壁纸弯进边缘；
// 3. 提亮 —— 最外 1 点白线 + 左上弧形高光，全部是加法，不压暗。
//
// 模糊不在这里做：Swift 侧给背板视图加 .blur，着色器只负责位移。
// 中间区域保持背板原样。

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>

using namespace metal;

// 圆角矩形有符号距离：内部为负，外部为正。
static float dshLiquidGlassSDF(float2 p, float2 hs, float r) {
    float2 q = abs(p) - (hs - float2(r));
    return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

// 参数顺序和 Swift 侧 ShaderLibrary.default.dshLiquidGlass 的调用一一对应：
// canvasSize, cardSize, sourceRect, radius, refraction。
[[ stitchable ]] half4 dshLiquidGlass(float2 position,
                                      SwiftUI::Layer layer,
                                      float2 canvasSize,
                                      float2 cardSize,
                                      float4 sourceRect,
                                      float radius,
                                      float refractionAmount) {
    float2 canvas = max(canvasSize, float2(1.0));
    float2 halfCard = max(cardSize * 0.5, float2(1.0));
    // 卡片在外扩画布里居中（左右上下各多 bleed）。
    float2 cardCenter = canvas * 0.5;
    float2 p = position - cardCenter;
    float corner = clamp(radius, 0.0, min(halfCard.x, halfCard.y));
    float d = dshLiquidGlassSDF(p, halfCard, corner);

    // 卡片外一像素以上完全透明：外扩画布不输出任何多余像素。
    float cover = 1.0 - smoothstep(-1.0, 0.0, d);
    if (cover <= 0.001) {
        return half4(0.0);
    }

    // 外法线：SDF 数值梯度，直边和圆角都连续。
    float e = 1.0;
    float2 grad = float2(
        dshLiquidGlassSDF(p + float2(e, 0.0), halfCard, corner) - dshLiquidGlassSDF(p - float2(e, 0.0), halfCard, corner),
        dshLiquidGlassSDF(p + float2(0.0, e), halfCard, corner) - dshLiquidGlassSDF(p - float2(0.0, e), halfCard, corner)
    );
    float2 n = grad / max(length(grad), 1e-4);

    // inward：0 在最外缘，1 在折射带内缘（24 点）。
    // 折射只发生在这条窄带里，t = 1 时位移最大：采样点落在卡片外面。
    float inward = clamp(-d / 24.0, 0.0, 1.0);
    float t = 1.0 - inward;

    // 沿外法线采样：边缘看到的是紧贴玻璃外侧的壁纸，被压缩进这条 24 点宽的带里。
    // 采样坐标严格 clamp 在画布内，越界取到空像素就是黑边的来源。
    float2 lo = float2(1.0);
    float2 hi = max(canvas - float2(1.0), lo);

    // 但背板比屏幕大一圈，贴屏边那部分背板只有 Theme.bg 底色。采样点再夹进
    // 壁纸画布（sourceRect，背板局部坐标）：屏幕边上的折射变成屏幕边缘颜色的拉伸，
    // 不会把一圈近黑底色吸进玻璃边缘。
    float2 sourceLo = clamp(sourceRect.xy + float2(1.0), lo, hi);
    float2 sourceHi = clamp(sourceRect.xy + max(sourceRect.zw, float2(0.0)) - float2(1.0), lo, hi);
    float2 clampLo = min(sourceLo, sourceHi);
    float2 clampHi = max(sourceLo, sourceHi);

    float refraction = clamp(refractionAmount, 0.0, 1.0);
    float2 samplePos = position + n * (refraction * 42.0 * pow(t, 1.6));
    samplePos = clamp(samplePos, clampLo, clampHi);

    // 背板本身不透明，先还原成直通色再参与提亮。
    half4 sampleColor = layer.sample(samplePos);
    half3 col = sampleColor.rgb / max(sampleColor.a, half(0.001));

    // 极轻的整体提亮，避免中间像蒙了一层灰。
    col *= half(1.025);

    // 光照：左上主光。只参与高光，不参与任何压暗。
    float3 lightDir = normalize(float3(-0.42, -0.78, 0.46));
    float facing = saturate(dot(float3(n.x, n.y, 0.0), lightDir));

    // 最外 1 点白线，峰值 0.35。
    float rimLine = exp(-pow(max(-d, 0.0) / 1.1, 2.0));
    float rim = rimLine * (0.10 + 0.25 * pow(facing, 1.5));

    // 左上弧形高光：折射带内 0.38 处，高斯衰减，峰值 0.18。
    float arcBand = exp(-pow((inward - 0.38) / 0.20, 2.0));
    float arc = arcBand * pow(facing, 2.5) * 0.18;

    col += half3(rim + arc);

    col = clamp(col, half3(0.0), half3(1.0));
    // 预乘输出：卡内 alpha 恒为 1，只有边界那 1 点抗锯齿会略小于 1。
    return half4(col * half(cover), half(cover));
}
