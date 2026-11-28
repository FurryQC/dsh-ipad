# 第三方代码说明

## 结论：`App/Design/LiquidGlass.swift` 与 `App/Design/LiquidGlass.metal` 没有引入任何第三方代码

液态玻璃（`LiquidGlassCard` + `dshLiquidGlass` 着色器）是为本工程手写的，
没有复制、改写或粘贴任何外部实现的源码，因此没有需要随包分发的第三方许可证文本。

## 逐一考察过的候选实现

| 实现 | 许可证 | 是否采用 | 原因 |
| --- | --- | --- | --- |
| [DnV1eX/LiquidGlassKit](https://github.com/DnV1eX/LiquidGlassKit) | 无（仓库根目录无 LICENSE，API license 字段为空） | 否 | 无许可证即默认版权保留（all rights reserved），不能整段复制进本仓库；仅作为思路参考（边缘法线位移 + 色散 + 高光），代码完全自写 |
| [rryam/LiquidGlasKit](https://github.com/rryam/LiquidGlasKit) | MIT | 否 | 采用后仍需把整套渲染管线搬进来；本工程的背景是自绘壁纸而非系统壁纸，自写的 `layerEffect` 方案代码量更小、可控性更好，故未引入 |
| [JulianWindeck/liquid-glass](https://github.com/JulianWindeck/liquid-glass) | 未核实 | 否 | 未核实到明确的可再分发许可证，不采用 |

`Vendor/LiquidGlassKit/` 目录是上游仓库的本地副本，用于比对参数与效果；
它不在 `project.yml` 的 `sources` 里，**不参与编译、不进入产物**。
若要长期保留并分发该目录，需先取得上游明确的再分发许可（或删除）。

## 参考过的公开文档（非代码）

- Apple Developer Documentation：`View.layerEffect(_:maxSampleOffset:isEnabled:)`、
  `ShaderLibrary`、`ShaderFunction`、`Shader.Argument`、`SwiftUI::Layer`。
  这些是公开 API 文档，只用来确认调用约定（预乘颜色、`[[ stitchable ]]` 签名、`maxSampleOffset` 语义），
  没有复制示例代码。
