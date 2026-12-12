import SwiftUI
import Foundation

// MARK: - 时间与参数

/// 一次页面转场的时间骨架。
///
/// 三段加起来是 0.3s：下落 0.18s、触底反弹 0.06s、收拢成新页 0.06s。
/// 页面内容不参与逐帧动画，只在最后 0.1s 从 0 渐显到 1。
enum RippleTiming {
    /// 圆点从页面网格出发、落到舞台底边的时间。
    static let fall: TimeInterval = 0.18
    /// 触底后的反弹阶段。反弹系数见 `RippleMetrics.restitution`。
    static let bounce: TimeInterval = 0.06
    /// 圆点收拢到新页面网格点的时间。
    static let gather: TimeInterval = 0.06
    /// 内容渐显时长（总时长的最后 0.1s）。
    static let contentFade: TimeInterval = 0.10
    /// 一次完整转场。
    static let total: TimeInterval = fall + bounce + gather
    /// 内容开始渐显的时刻。
    static let contentFadeStart: TimeInterval = total - contentFade
}

/// 粒子数量与物理参数。数值按 120Hz 下不掉帧来定。
enum RippleMetrics {
    /// 每个圆点负责的面积（pt²）：面积越大圆点越多。
    static let areaPerParticle: CGFloat = 1200
    static let minParticles = 40
    static let maxParticles = 400
    /// 触底反弹的恢复系数：0 完全不弹，1 原速弹回。
    static let restitution: CGFloat = 0.45
    /// 参考屏高 1024pt 下的重力加速度（pt/s²），按屏高等比缩放。
    static let gravity: CGFloat = 2200
    /// 参考屏高。
    static let referenceScreenHeight: CGFloat = 1024
    /// 圆点核半径范围；整体再乘屏高档位缩放。
    static let coreRadius: ClosedRange<CGFloat> = 1.8...3.9
    /// 光晕半径是核半径的倍数。用两层圆叠发光，不跑真 blur。
    static let haloScale: CGFloat = 3.2
}

// MARK: - 粒子

/// 一颗发光圆点。坐标是舞台本地坐标，y 向下。
struct RippleParticle {
    /// 下落起点。
    var start: CGPoint
    /// 初速度。x 带一点随机横向漂移，y 按舞台高度反推。
    var velocity: CGVector
    /// 汇聚目标（新页面的网格点）。
    var target: CGPoint
    /// 出现模式下先冲过目标一点再回落的位置。
    var overshoot: CGPoint
    /// 核半径。
    var radius: CGFloat
    /// 基准亮度 0.55...1，绘制时按档位折算透明度。
    var brightness: CGFloat
    /// 0...1 的随机相位，让圆点不完全同步。
    var wobble: CGFloat
}

/// 转场引擎：纯数据 + 纯函数，不发布状态、不自己驱动重绘。
///
/// `TimelineView(.animation)` 每帧把日期交给 `draw`，位置用闭式解算
/// （自由落体、一次反弹、横向匀速漂移），不做逐帧积分，掉帧不会积累误差。
/// `draw` 每帧只遍历一次粒子数组，不在循环里创建 Path 和 Color。
struct RippleTransitionEngine {
    enum Mode: Equatable {
        /// 旧页碎点 → 下落 → 触底反弹 → 收进新页网格。
        case pageSwitch
        /// 没有旧粒子：从舞台四边外移入页面网格。
        case appear
        /// 只消失：下落反弹后继续往下，收尾由调用方移除。
        case dismiss
    }

    let mode: Mode
    let particles: [RippleParticle]
    let stage: CGSize
    /// 圆点撞击的地面高度（舞台底边）。
    let floorY: CGFloat
    let gravity: CGFloat

    var isEmpty: Bool { particles.isEmpty }

    // MARK: 构造

    static func pageSwitch(stage: CGSize, screen: CGSize, seed: UInt64) -> RippleTransitionEngine {
        make(mode: .pageSwitch, stage: stage, screen: screen, seed: seed)
    }

    static func appearing(stage: CGSize, screen: CGSize, seed: UInt64) -> RippleTransitionEngine {
        make(mode: .appear, stage: stage, screen: screen, seed: seed)
    }

    static func dismissing(stage: CGSize, screen: CGSize, seed: UInt64) -> RippleTransitionEngine {
        make(mode: .dismiss, stage: stage, screen: screen, seed: seed)
    }

    /// 面积越大圆点越多，但硬顶 400：再高 Canvas 在 iPad 上会开始掉帧。
    static func particleCount(for size: CGSize) -> Int {
        let area = max(0, size.width) * max(0, size.height)
        let raw = Int(area / RippleMetrics.areaPerParticle)
        return min(RippleMetrics.maxParticles, max(RippleMetrics.minParticles, raw))
    }

    private static func make(mode: Mode,
                             stage: CGSize,
                             screen: CGSize,
                             seed: UInt64) -> RippleTransitionEngine {
        let width = max(0, stage.width)
        let height = max(0, stage.height)
        let g = gravity(for: screen)
        guard width >= 24, height >= 24 else {
            return RippleTransitionEngine(mode: mode,
                                          particles: [],
                                          stage: stage,
                                          floorY: height,
                                          gravity: g)
        }

        let inset = min(10, min(width, height) * 0.08)
        let pageRect = CGRect(x: inset,
                              y: inset,
                              width: width - inset * 2,
                              height: height - inset * 2)
        let count = particleCount(for: stage)
        let starts = gridPoints(count: count, in: pageRect, seed: seed &+ 0x9E37_79B9_7F4A_7C15)
        let targets = gridPoints(count: count, in: pageRect, seed: seed &+ 0xD1B5_4A32_D192_ED03)
        var rng = RippleRandom(seed: seed &+ 0x94D0_49BB_1331_11EB)

        // 按页面中线到地面的距离反推初速：中线上的圆点正好在 fall 段末尾落地，
        // 上半页的圆点还在下落，下半页的已经弹起来，形成一波而不是整块平移。
        let fall = CGFloat(RippleTiming.fall)
        let launch = max(80, max(1, height - pageRect.midY) / fall - 0.5 * g * fall)
        let margin = max(width, height) * 0.06 + 20
        let radiusScale = min(1.5, max(0.8, height / RippleMetrics.referenceScreenHeight))
        let radiusRange = RippleMetrics.coreRadius

        var particles: [RippleParticle] = []
        particles.reserveCapacity(count)
        for index in 0..<count {
            let radius = (radiusRange.lowerBound
                + (radiusRange.upperBound - radiusRange.lowerBound) * rng.next()) * radiusScale
            let brightness = 0.55 + 0.45 * rng.next()
            let wobble = rng.next()
            switch mode {
            case .appear:
                let target = targets[index]
                let start = edgeOrigin(for: target, in: stage, margin: margin, rng: &rng)
                let overshoot = overshootPoint(from: start, to: target, distance: 6 + 12 * wobble)
                particles.append(RippleParticle(start: start,
                                                velocity: .zero,
                                                target: target,
                                                overshoot: overshoot,
                                                radius: radius,
                                                brightness: brightness,
                                                wobble: wobble))
            case .pageSwitch, .dismiss:
                let start = starts[index]
                let drift = (rng.next() - 0.5) * 120
                let speed = launch * (0.94 + 0.12 * rng.next())
                particles.append(RippleParticle(start: start,
                                                velocity: CGVector(dx: drift, dy: speed),
                                                target: targets[index],
                                                overshoot: start,
                                                radius: radius,
                                                brightness: brightness,
                                                wobble: wobble))
            }
        }

        return RippleTransitionEngine(mode: mode,
                                      particles: particles,
                                      stage: stage,
                                      floorY: height,
                                      gravity: g)
    }

    /// 重力按屏高等比缩放：同一套参数在 13 寸和 mini 上的下坠观感接近。
    private static func gravity(for screen: CGSize) -> CGFloat {
        let scale = min(1.5, max(0.72, screen.height / RippleMetrics.referenceScreenHeight))
        return RippleMetrics.gravity * scale
    }

    /// 网格 + 抖动。列数按舞台长宽比算，保证圆点密度均匀而不是排成一条条街道。
    private static func gridPoints(count: Int, in rect: CGRect, seed: UInt64) -> [CGPoint] {
        guard count > 0, rect.width > 0, rect.height > 0 else { return [] }
        let aspect = rect.width / rect.height
        let columns = max(1, Int((Double(count) * Double(aspect)).squareRoot().rounded(.up)))
        let rows = max(1, Int((Double(count) / Double(columns)).rounded(.up)))
        let cellWidth = rect.width / CGFloat(columns)
        let cellHeight = rect.height / CGFloat(rows)
        var rng = RippleRandom(seed: seed)
        var points: [CGPoint] = []
        points.reserveCapacity(count)
        for row in 0..<rows {
            if points.count >= count { break }
            for column in 0..<columns {
                if points.count >= count { break }
                let jitterX = (rng.next() - 0.5) * cellWidth * 0.6
                let jitterY = (rng.next() - 0.5) * cellHeight * 0.6
                let x = rect.minX + (CGFloat(column) + 0.5) * cellWidth + jitterX
                let y = rect.minY + (CGFloat(row) + 0.5) * cellHeight + jitterY
                points.append(CGPoint(x: min(rect.maxX, max(rect.minX, x)),
                                      y: min(rect.maxY, max(rect.minY, y))))
            }
        }
        return points
    }

    /// 出现模式：把网格点绑到最近的一条舞台外边上，圆点从外面飞进来。
    private static func edgeOrigin(for target: CGPoint,
                                   in stage: CGSize,
                                   margin: CGFloat,
                                   rng: inout RippleRandom) -> CGPoint {
        let distanceX = min(target.x, stage.width - target.x)
        let distanceY = min(target.y, stage.height - target.y)
        let gap = margin + rng.next() * margin
        if distanceX < distanceY {
            return CGPoint(x: target.x < stage.width * 0.5 ? -gap : stage.width + gap,
                           y: target.y)
        }
        return CGPoint(x: target.x,
                       y: target.y < stage.height * 0.5 ? -gap : stage.height + gap)
    }

    /// 沿飞入方向多冲出去一点，再由 gather 段收回来。
    private static func overshootPoint(from start: CGPoint, to target: CGPoint, distance: CGFloat) -> CGPoint {
        let dx = target.x - start.x
        let dy = target.y - start.y
        let length = max(1, CGFloat(Double(dx * dx + dy * dy).squareRoot()))
        return CGPoint(x: target.x + dx / length * distance,
                       y: target.y + dy / length * distance)
    }

    // MARK: 采样

    private struct Sample {
        var point: CGPoint
        var radius: CGFloat
        var brightness: CGFloat
    }

    /// 位置、半径、亮度都是时间 t 的解析函数，不依赖上一帧。
    private func sample(_ particle: RippleParticle, at time: TimeInterval) -> Sample {
        let t = CGFloat(max(0, time))
        switch mode {
        case .pageSwitch:
            let gatherStart = CGFloat(RippleTiming.fall + RippleTiming.bounce)
            if t <= gatherStart {
                return Sample(point: ballistic(particle, at: t),
                              radius: particle.radius,
                              brightness: particle.brightness)
            }
            let from = ballistic(particle, at: gatherStart)
            let progress = min(1, (t - gatherStart) / CGFloat(RippleTiming.gather))
            let eased = easeOut(progress)
            return Sample(point: interpolate(from, particle.target, eased),
                          radius: particle.radius * (0.86 + 0.14 * eased),
                          brightness: particle.brightness * (0.70 + 0.30 * eased))

        case .appear:
            let travelEnd = CGFloat(RippleTiming.total - RippleTiming.gather)
            if t < travelEnd {
                let eased = easeOut(min(1, t / travelEnd))
                let birth = min(1, t / 0.08)
                return Sample(point: interpolate(particle.start, particle.overshoot, eased),
                              radius: particle.radius * (0.72 + 0.28 * eased),
                              brightness: particle.brightness * birth)
            }
            let progress = min(1, (t - travelEnd) / CGFloat(RippleTiming.gather))
            let eased = easeOut(progress)
            return Sample(point: interpolate(particle.overshoot, particle.target, eased),
                          radius: particle.radius,
                          brightness: particle.brightness)

        case .dismiss:
            return Sample(point: ballistic(particle, at: t),
                          radius: particle.radius,
                          brightness: particle.brightness)
        }
    }

    /// 自由落体 + 一次触底反弹。撞地时刻由二次方程解出，反弹后不再二次碰撞。
    private func ballistic(_ particle: RippleParticle, at t: CGFloat) -> CGPoint {
        let y0 = particle.start.y
        let velocityY = particle.velocity.dy
        let drop = floorY - y0
        let impact: CGFloat
        if drop > 0 {
            let discriminant = Double(velocityY * velocityY + 2 * gravity * drop)
            impact = CGFloat((-Double(velocityY) + discriminant.squareRoot()) / Double(gravity))
        } else {
            impact = 0
        }

        let y: CGFloat
        if t < impact {
            y = y0 + velocityY * t + 0.5 * gravity * t * t
        } else {
            let dt = t - impact
            let impactSpeed = velocityY + gravity * impact
            let rebound = -RippleMetrics.restitution * impactSpeed
            y = floorY + rebound * dt + 0.5 * gravity * dt * dt
        }
        let x = particle.start.x + particle.velocity.dx * t
        return CGPoint(x: x, y: y)
    }

    private func easeOut(_ value: CGFloat) -> CGFloat {
        let clamped = min(1, max(0, value))
        let inverse = 1 - clamped
        return 1 - inverse * inverse * inverse
    }

    private func interpolate(_ from: CGPoint, _ to: CGPoint, _ progress: CGFloat) -> CGPoint {
        CGPoint(x: from.x + (to.x - from.x) * progress,
                y: from.y + (to.y - from.y) * progress)
    }

    /// 整层圆点的透明度包络：出现时快速拉亮，结束时让位给内容。
    private func fade(at time: TimeInterval) -> CGFloat {
        let t = CGFloat(max(0, time))
        let total = CGFloat(RippleTiming.total)
        let rise: CGFloat = mode == .appear ? 0.07 : 0.03
        let appearing = min(1, t / rise)
        let leaving = max(0, min(1, (total - t) / 0.045))
        return appearing * leaving
    }

    // MARK: 绘制

    /// 把当前帧画到 Canvas 上。
    ///
    /// 发光用两层圆：大半径低透明度做光晕，小半径高透明度做核。
    /// 按亮度分三档合并 Path，每帧只建 6 条路径、6 次 fill，不逐点建对象。
    func draw(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        guard !particles.isEmpty else { return }
        let envelope = fade(at: time)
        guard envelope > 0.005 else { return }

        var haloDim = Path()
        var haloMid = Path()
        var haloBright = Path()
        var coreDim = Path()
        var coreMid = Path()
        var coreBright = Path()
        var drewAny = false

        for particle in particles {
            let sample = self.sample(particle, at: time)
            let halo = sample.radius * RippleMetrics.haloScale
            guard sample.point.x > -halo,
                  sample.point.x < size.width + halo,
                  sample.point.y > -halo,
                  sample.point.y < size.height + halo else { continue }
            drewAny = true
            let haloRect = CGRect(x: sample.point.x - halo,
                                  y: sample.point.y - halo,
                                  width: halo * 2,
                                  height: halo * 2)
            let coreRect = CGRect(x: sample.point.x - sample.radius,
                                  y: sample.point.y - sample.radius,
                                  width: sample.radius * 2,
                                  height: sample.radius * 2)
            switch brightnessTier(sample.brightness) {
            case 0:
                haloDim.addEllipse(in: haloRect)
                coreDim.addEllipse(in: coreRect)
            case 1:
                haloMid.addEllipse(in: haloRect)
                coreMid.addEllipse(in: coreRect)
            default:
                haloBright.addEllipse(in: haloRect)
                coreBright.addEllipse(in: coreRect)
            }
        }

        guard drewAny else { return }
        let alpha = Double(envelope)
        context.blendMode = .plusLighter
        context.fill(haloDim, with: .color(Theme.accent.opacity(0.07 * alpha)))
        context.fill(haloMid, with: .color(Theme.accent.opacity(0.12 * alpha)))
        context.fill(haloBright, with: .color(Theme.accent.opacity(0.19 * alpha)))
        context.fill(coreDim, with: .color(Theme.textPrimary.opacity(0.42 * alpha)))
        context.fill(coreMid, with: .color(Theme.textPrimary.opacity(0.62 * alpha)))
        context.fill(coreBright, with: .color(Theme.textPrimary.opacity(0.86 * alpha)))
        context.blendMode = .normal
    }

    private func brightnessTier(_ brightness: CGFloat) -> Int {
        if brightness < 0.70 { return 0 }
        if brightness < 0.88 { return 1 }
        return 2
    }
}

/// 固定的 64 位线性同余，保证同一次转场里网格与抖动可复现。
private struct RippleRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x2545_F491_4F6C_DD1D : seed
    }

    mutating func next() -> CGFloat {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let value = (state >> 33) & 0xF_FFFF
        return CGFloat(Double(value)) / CGFloat(Double(0xF_FFFF))
    }
}

// MARK: - 粒子层

/// 唯一包 `TimelineView` 的地方：每帧只重画粒子，页面内容不参与逐帧刷新。
private struct RippleParticleLayer: View {
    var engine: RippleTransitionEngine
    var startedAt: Date
    var stage: CGSize

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let elapsed = timeline.date.timeIntervalSince(startedAt)
                engine.draw(in: &context, size: size, time: elapsed)
            }
        }
        .frame(width: max(1, stage.width), height: max(1, stage.height))
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 只负责把内容的实际尺寸报给修饰器；不参与布局。
private struct RippleStageReader: View {
    var onResize: (CGSize) -> Void

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { onResize(proxy.size) }
                .onChange(of: proxy.size) { size in
                    onResize(size)
                }
        }
    }
}

// MARK: - 单页转场

/// 给一个常驻的页面容器加转场：`active` 变 false 时碎成圆点下落，
/// 变 true 时从四边外飞入。页面本身要一直挂在视图树里，由 `onFinished` 决定何时移除。
struct RippleTransitionModifier: ViewModifier {
    var active: Bool
    /// 可用屏幕尺寸。重力按它的高度缩放，出现/消失的起跑线也按它留。
    var screen: CGSize
    var onFinished: () -> Void

    @State private var engine: RippleTransitionEngine? = nil
    @State private var startedAt: Date? = nil
    @State private var contentVisible = true
    @State private var stage: CGSize = .zero
    @State private var token = 0

    init(active: Bool, screen: CGSize, onFinished: @escaping () -> Void = {}) {
        self.active = active
        self.screen = screen
        self.onFinished = onFinished
        _contentVisible = State(initialValue: active)
    }

    func body(content: Content) -> some View {
        content
            .background(RippleStageReader { size in
                stage = size
            })
            .opacity(contentVisible ? 1 : 0)
            .allowsHitTesting(contentVisible)
            .overlay {
                if let engine = engine, let startedAt = startedAt {
                    RippleParticleLayer(engine: engine,
                                        startedAt: startedAt,
                                        stage: particleStage)
                }
            }
            .onAppear {
                contentVisible = active
            }
            .onChange(of: active) { value in
                if value {
                    startAppear()
                } else {
                    startDismissal()
                }
            }
    }

    /// 量到尺寸之前先用调用方给的屏幕尺寸兜底，避免第一帧画在 0×0 上。
    private var particleStage: CGSize {
        if stage.width > 1, stage.height > 1 { return stage }
        return screen
    }

    private func startAppear() {
        token += 1
        let current = token
        contentVisible = false
        let size = particleStage
        guard size.width > 8, size.height > 8 else {
            contentVisible = true
            onFinished()
            return
        }
        engine = RippleTransitionEngine.appearing(stage: size, screen: screen, seed: UInt64(max(0, current)))
        startedAt = Date()
        scheduleContentReveal(token: current)
        DispatchQueue.main.asyncAfter(deadline: .now() + RippleTiming.total) {
            guard token == current else { return }
            engine = nil
            startedAt = nil
            onFinished()
        }
    }

    private func startDismissal() {
        token += 1
        let current = token
        contentVisible = false
        let size = particleStage
        guard size.width > 8, size.height > 8 else {
            onFinished()
            return
        }
        engine = RippleTransitionEngine.dismissing(stage: size, screen: screen, seed: UInt64(max(0, current)))
        startedAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + RippleTiming.total) {
            guard token == current else { return }
            engine = nil
            startedAt = nil
            onFinished()
        }
    }

    private func scheduleContentReveal(token target: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + RippleTiming.contentFadeStart) {
            guard token == target else { return }
            withAnimation(.easeOut(duration: RippleTiming.contentFade)) {
                contentVisible = true
            }
        }
    }
}

extension View {
    /// `active` 控制这一页的在场状态；页面保持挂载，转场结束后由 `onFinished` 收尾。
    func rippleTransition(active: Bool,
                          screen: CGSize,
                          onFinished: @escaping () -> Void = {}) -> some View {
        modifier(RippleTransitionModifier(active: active, screen: screen, onFinished: onFinished))
    }
}

// MARK: - 页面容器转场

/// 第一次出现要不要播动画。
enum RippleAppearance {
    /// 直接显示，不播（默认，避免和启动动画打架）。
    case none
    /// 从舞台四边外飞入。
    case spawn

    var startsHidden: Bool {
        if case .spawn = self { return true }
        return false
    }
}

/// 页面容器的转场宿主：`pageID` 一变就播一次「旧页碎点下坠 → 新页收拢」。
///
/// 不保留旧页面的活视图：粒子本身就是旧页的替身。这样不会为了 0.3s 的动画
/// 重新实例化一个带网络/任务副作用的页面，也不需要把 ViewBuilder 闭包塞进 State。
/// 舞台就是宿主自己的大小，所以把它包在整页容器外即可；圆点撞的是这层容器的底边。
struct RippleHost<Content: View>: View {
    var pageID: AnyHashable
    var initialAppearance: RippleAppearance
    var onFinished: () -> Void

    private let content: () -> Content

    @State private var engine: RippleTransitionEngine? = nil
    @State private var startedAt: Date? = nil
    @State private var contentVisible = true
    @State private var stablePageID: AnyHashable
    @State private var token = 0
    @State private var appeared = false

    init(pageID: AnyHashable,
         initialAppearance: RippleAppearance = .none,
         onFinished: @escaping () -> Void = {},
         @ViewBuilder content: @escaping () -> Content) {
        self.pageID = pageID
        self.initialAppearance = initialAppearance
        self.onFinished = onFinished
        self.content = content
        _contentVisible = State(initialValue: !initialAppearance.startsHidden)
        _stablePageID = State(initialValue: pageID)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                content()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .opacity(showsContent ? 1 : 0)
                    .allowsHitTesting(showsContent)

                if let engine = engine, let startedAt = startedAt {
                    RippleParticleLayer(engine: engine,
                                        startedAt: startedAt,
                                        stage: geo.size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                guard !appeared else { return }
                appeared = true
                switch initialAppearance {
                case .spawn:
                    startAppearance(stage: geo.size)
                case .none:
                    break
                }
            }
            .onChange(of: pageID) { _ in
                guard appeared else { return }
                startPageSwitch(stage: geo.size)
            }
        }
    }

    /// 新 pageID 还没稳定下来时立刻藏内容，避免 `onChange` 晚一帧导致的闪屏。
    private var showsContent: Bool {
        if engine == nil, pageID != stablePageID {
            return false
        }
        return contentVisible
    }

    private func startAppearance(stage: CGSize) {
        guard stage.width > 8, stage.height > 8 else {
            contentVisible = true
            stablePageID = pageID
            return
        }
        token += 1
        let current = token
        contentVisible = false
        engine = RippleTransitionEngine.appearing(stage: stage, screen: stage, seed: UInt64(max(0, current)))
        startedAt = Date()
        scheduleContentReveal(token: current)
        finish(after: RippleTiming.total, token: current)
    }

    private func startPageSwitch(stage: CGSize) {
        guard stage.width > 8, stage.height > 8 else {
            stablePageID = pageID
            contentVisible = true
            onFinished()
            return
        }
        token += 1
        let current = token
        contentVisible = false
        engine = RippleTransitionEngine.pageSwitch(stage: stage, screen: stage, seed: UInt64(max(0, current)))
        startedAt = Date()
        scheduleContentReveal(token: current)
        finish(after: RippleTiming.total, token: current)
    }

    private func scheduleContentReveal(token target: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + RippleTiming.contentFadeStart) {
            guard token == target else { return }
            withAnimation(.easeOut(duration: RippleTiming.contentFade)) {
                contentVisible = true
            }
        }
    }

    private func finish(after delay: TimeInterval, token target: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard token == target else { return }
            engine = nil
            startedAt = nil
            stablePageID = pageID
            contentVisible = true
            onFinished()
        }
    }
}

extension View {
    /// 一行包住整页容器：`container.rippleHost(pageID: model.currentPage)`。
    func rippleHost(pageID: AnyHashable,
                    initialAppearance: RippleAppearance = .none,
                    onFinished: @escaping () -> Void = {}) -> some View {
        RippleHost(pageID: pageID,
                   initialAppearance: initialAppearance,
                   onFinished: onFinished) {
            self
        }
    }
}
