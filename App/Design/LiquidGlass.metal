// 液态玻璃片元着色器。
//
// 完全自写，没有复制任何第三方仓库的代码（LiquidGlassKit 没有 LICENSE，只当思路参考）。
// 由 SwiftUI 的 layerEffect（iOS 17+）调用，入口是 dshLiquidGlass。
//
// 做的事，从下到上：
// 1. 圆角矩形 mask —— 用 SDF 求到边缘的距离，圆角外直接返回全透明；
// 2. 折射位移 —— 边缘附近朝内采样，位移量随"到边缘的距离"二次衰减；
// 3. 色散 —— RGB 三通道沿法线错开一点点，越靠边越明显；
// 4. 弧形高光 + 边缘亮线 —— 左上主光，法线朝着光就亮；
// 5. 内阴影 —— 背光侧贴边压暗，玻璃才有厚度；
// 6. 噪点 —— 静态哈希颗粒，磨砂感。

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>

using namespace metal;

// 圆角矩形的有符号距离场：负值在内部，0 落在边上，正值在外部。
static float dshLiquidGlassSDF(float2 p, float2 hs, float r) {
    float2 q = abs(p) - (hs - float2(r));
    return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

// 静态噪点：屏幕空间哈希。不跟时间走，才是"玻璃的颗粒"而不是电视雪花。
static float dshLiquidGlassHash(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
}

[[ stitchable ]] half4 dshLiquidGlass(float2 position,
                                      SwiftUI::Layer layer,
                                      float2 size,
                                      float radius,
                                      float refraction,
                                      float dispersion,
                                      float noiseAmount,
                                      half4 tint,
                                      float tintAmount,
                                      float strength) {
    float2 hs = max(size * 0.5, float2(1.0));
    float2 c = position - hs;
    float d = dshLiquidGlassSDF(c, hs, radius);

    // 1px 左右的软边，圆角才不会有锯齿。
    float cover = 1.0 - smoothstep(-1.0, 1.0, d);
    if (cover <= 0.001) {
        return half4(0.0);
    }

    float depth = max(-d, 0.0);                        // 到边缘的内侧距离
    float rim = clamp(min(hs.x, hs.y) * 0.35, 8.0, 56.0);
    rim = min(rim, radius * 1.5 + 14.0);               // 小面板别让折射带吞掉整块
    float t = clamp(depth / rim, 0.0, 1.0);

    // 法线用 SDF 的数值梯度求，圆角处也连续。
    float e = 1.0;
    float2 grad = float2(dshLiquidGlassSDF(c + float2(e, 0.0), hs, radius) - dshLiquidGlassSDF(c - float2(e, 0.0), hs, radius),
                         dshLiquidGlassSDF(c + float2(0.0, e), hs, radius) - dshLiquidGlassSDF(c - float2(0.0, e), hs, radius));
    float2 n = grad / max(length(grad), 1e-4);         // 单位外法线

    // 2. 折射：越靠边，采样点越往卡片里面拉，二次衰减。像厚玻璃的边缘把背景压弯。
    float bend = clamp(refraction, 0.0, 1.0) * rim * 0.55 * pow(1.0 - t, 2.2);
    float2 sp = position - n * bend;
    sp = hs + (sp - hs) * (1.0 - 0.02 * refraction);   // 整体轻微放大，不然像贴纸

    // 3. 色散：三通道沿法线错开，边缘更明显。
    float disp = clamp(dispersion, 0.0, 1.0) * (0.5 + 1.6 * (1.0 - t));
    half4 sr = layer.sample(sp + n * disp);
    half4 sg = layer.sample(sp);
    half4 sb = layer.sample(sp - n * disp);

    // layer.sample 返回预乘色，先还原再混通道，否则边缘会发黑。
    half3 rgbR = sr.rgb / max(sr.a, half(0.001));
    half3 rgbG = sg.rgb / max(sg.a, half(0.001));
    half3 rgbB = sb.rgb / max(sb.a, half(0.001));
    half3 col = half3(rgbR.r, rgbG.g, rgbB.b);          // 三通道拼回去 = 色散
    half alpha = sg.a;

    // 染色先混，高光最后加 —— 亮边得是白的，不能被染色吃成彩色。
    half3 tintRGB = tint.rgb / max(tint.a, half(0.001));
    col = mix(col, tintRGB, half(clamp(tintAmount, 0.0, 1.0)));

    // 4. 光照：左上主光，法线朝向光的方向就亮。
    float3 lightDir = normalize(float3(-0.42, -0.78, 0.46));
    float facing = saturate(dot(float3(n.x, n.y, 0.0), lightDir));

    // 边缘亮线：1px 级，贴着轮廓，左上半圈最亮。
    float rimLine = exp(-pow(depth / 1.3, 2.0));
    float rimLight = rimLine * (0.16 + 0.84 * pow(facing, 1.6));

    // 弧形高光：贴边的一条宽带，只在朝着光的那半圈出现。
    float band = smoothstep(0.0, 0.22, t) * (1.0 - smoothstep(0.22, 0.95, t));
    float arc = band * pow(facing, 2.4);

    // 5. 内阴影：背光侧 + 贴边压暗。
    float shade = (1.0 - pow(facing, 1.2)) * (1.0 - smoothstep(0.0, 0.85, t));
    float innerShadow = shade * 0.34;

    // 厚玻璃的斜面：靠边整体压一点，折射带和面板本体分得开。
    float bevel = smoothstep(0.0, 0.55, 1.0 - t) * 0.14;

    col = col * half(1.0 - clamp(innerShadow + bevel, 0.0, 0.9));

    float gloss = 0.08 + 0.10 * clamp(strength, 0.0, 1.0);
    col += half3(rimLight * gloss + arc * gloss * 0.9);

    // 斜向反光：整块面板左上角那层很淡的光。
    float2 uv = clamp(position / max(size, float2(1.0)), float2(0.0), float2(1.0));
    float sheen = saturate(1.0 - (uv.x * 0.72 + uv.y * 0.46)) * 0.10 * clamp(strength, 0.0, 1.0);
    col += half3(sheen);

    // 6. 噪点：磨砂的颗粒感，静态。
    float grain = (dshLiquidGlassHash(position) - 0.5) * clamp(noiseAmount, 0.0, 1.0) * 0.08;
    col += half3(grain);

    col = clamp(col, half3(0.0), half3(1.0));
    half outAlpha = alpha * half(cover);
    return half4(col * outAlpha, outAlpha);
}
