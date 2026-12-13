import SwiftUI
import CompanionKit

/// 室内 2D 平面图（M12c）。上游：IndoorFloorplanCanvas.kt:240-780。
///
/// 档位 B：渲染逻辑按上游复刻。真实室内布局由 App 层从 PC 插件 `/map/api/bootstrap` + `/map/api/state`
/// 的 `indoor_spaces` 解析后注入 `spaces`（M12c 真实数据源已接）；空数组一律中文空态，
/// 本视图不持有脱敏 fixture，也不得回落 fixture 伪造房间（fixture 只在 Kit 单测/调试里用）。
struct IndoorFloorplanView: View {
    /// 真实室内空间（M12c）：App 层从 bootstrap/state 的 indoor_spaces 解析后注入。
    /// 空数组 = 拿不到数据，显示空态；不得回落到 fixture 伪造房间。
    let spaces: [IndoorSpace]
    /// 数据仍在请求时为 true：空数组且加载中显示加载态（不改「无数据 = 空态」语义）。
    var isLoading: Bool = false

    var body: some View {
        if let space = IndoorFloorplanGeometry.resolveActiveSpace(
            spaces, activeSpaceId: "", currentRoomId: "", currentRoomName: ""
        ) {
            IndoorFloorplanCanvasView(space: space)
        } else if isLoading {
            loadingState
        } else {
            emptyState
        }
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("正在读取室内平面图…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 中文空态（文案逐字来自 CompanionKit/IndoorFloorplanData.emptyStateText）。
    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 34))
                .foregroundStyle(.tertiary)
            Text(IndoorFloorplanData.emptyStateText)
                .font(.headline)
            Text("网关的 /map/api/bootstrap 与 /map/api/state 尚未返回 indoor_spaces；拿到数据后会自动显示真实房间。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 真实空间画布（M12c：几何/渲染按 Android IndoorFloorplanCanvas.kt:240-780 复刻）。
private struct IndoorFloorplanCanvasView: View {
    let space: IndoorSpace
    @State private var inspectedRoomId: String?
    @State private var canvasSize: CGSize = .zero
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    private var floor: IndoorFloor { space.effectiveFloors.first ?? IndoorFloor(rooms: []) }
    private var rooms: [IndoorRoom] { floor.rooms }
    private var inspectedRoom: IndoorRoom? { rooms.first { $0.id == inspectedRoomId } }
    private var displayRoom: IndoorRoom? { inspectedRoom ?? rooms.first }

    // 上游配色（IndoorFloorplanCanvas.kt:431-437 / 782-802）。
    private var canvasOuterBg: Color { isDark ? Color(hex: 0x151F1B) : Color(hex: 0xDADCD5) }
    private var wallColor: Color { isDark ? Color(hex: 0x567367) : Color(hex: 0x4A4239) }
    private var furnWood: Color { isDark ? Color(hex: 0x6B533C) : Color(hex: 0xA9825A) }
    private var furnFabric: Color { isDark ? Color(hex: 0x3E524A) : Color(hex: 0xE3DACB) }
    private var furnStroke: Color { isDark ? Color(hex: 0x8AA196) : Color(hex: 0x6D5E4E) }
    private var plantColor: Color { isDark ? Color(hex: 0x5EA67F) : Color(hex: 0x588A66) }
    private var sunlightColor: Color { isDark ? Color(hex: 0xE5BD79).opacity(0.16) : Color(hex: 0xF4D49C).opacity(0.22) }
    private var accent: Color { Color.accentColor }
    private var warmLamp: Color { isDark ? Color(hex: 0xE0B267) : Color(hex: 0xC98B3F) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                header
                dataSourceBanner
                floorStrip
                floorplanCanvas
                roomFooter
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(Color(uiColor: .systemBackground))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.grid.2x2")
                .foregroundStyle(.secondary)
            Text(space.name).font(.headline)
            if space.isMobileBase && !space.mobileBaseLabel.isEmpty {
                Text(space.mobileBaseLabel).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    /// 数据来源如实标注：真实房间来自网关 indoor_spaces，客户端不伪造。
    private var dataSourceBanner: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("真实室内数据", systemImage: "checkmark.seal")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
            Text("房间坐标来自网关 /map/api/bootstrap 与 /map/api/state 的 indoor_spaces；viewbox 非 640x440 时按房间 x/y/w/h 换算，不直接使用按 640x440 归一化的 anchor。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }

    private var floorStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.3.layers.3d").font(.caption2).foregroundStyle(.tertiary)
            Text(floor.label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(warmLamp.opacity(0.18), in: Capsule())
            if !space.exteriorLabel.isEmpty {
                Text(space.exteriorLabel).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    /// 上游 Canvas（IndoorFloorplanCanvas.kt:440-672）：地板/纹理/窗/家具/门洞/墙线 + 房间标签。
    private var floorplanCanvas: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                Canvas { context, canvasSize in
                    let w = canvasSize.width
                    let h = canvasSize.height
                    guard w > 0, h > 0 else { return }
                    for room in rooms {
                        let rect = IndoorFloorplanGeometry.roomRect(room, canvasWidth: Double(w), canvasHeight: Double(h))
                        let isHere = room.id == displayRoom?.id
                        let fill = Color(hex: IndoorFloorplanGeometry.flooringColorRGB(
                            flooring: room.flooring, kind: room.kind, isDark: isDark))
                        let roomPath = Path(roundedRect: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height), cornerRadius: 3)
                        context.fill(roomPath, with: .color(fill))
                        drawFlooringPattern(context: &context, room: room, rect: rect)
                        if room.windows.isEmpty && room.kind.lowercased() == "living" {
                            drawDefaultSunlight(context: &context, rect: rect)
                        }
                        if room.furnitureItems.isEmpty {
                            drawFallbackFurniture(context: &context, kind: room.kind, rect: rect)
                        }
                        let strokeColor = isHere ? warmLamp : wallColor.opacity(0.85)
                        context.stroke(roomPath, with: .color(strokeColor), lineWidth: isHere ? 2.4 : 1.8)
                    }
                }
                ForEach(rooms) { room in
                    roomLabel(room: room, canvasSize: size)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(CGFloat(IndoorFloorplanGeometry.aspectRatio(for: space)), contentMode: .fit)
        .background(canvasOuterBg, in: RoundedRectangle(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18).stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
        .onGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
        .contentShape(Rectangle())
        .onTapGesture { location in
            let w = canvasSize.width
            let h = canvasSize.height
            guard w > 0, h > 0 else { return }
            let hit = IndoorFloorplanGeometry.hitTestRoom(
                rooms, normX: Double(location.x / w), normY: Double(location.y / h))
            inspectedRoomId = (hit?.id == inspectedRoomId) ? nil : hit?.id
        }
    }

    private func roomLabel(room: IndoorRoom, canvasSize: CGSize) -> some View {
        Text(room.name)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                room.id == displayRoom?.id ? warmLamp.opacity(0.96) : Color(uiColor: .secondarySystemBackground).opacity(0.92),
                in: RoundedRectangle(cornerRadius: 7)
            )
            .offset(x: room.x * canvasSize.width + 6, y: room.y * canvasSize.height + 5)
    }

    /// 抽屉卡（IndoorFloorplanCanvas.kt:674-778）：房间名 / 是否在此 / 描述 / 家具摘要。
    private var roomFooter: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let target = displayRoom {
                Text(target.name).font(.subheadline.weight(.semibold))
                let caption = roomCaption(target)
                if !caption.isEmpty {
                    Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            Text("点选房间查看陈设（坐标来自网关 indoor_spaces，未做本地伪造）。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func roomCaption(_ room: IndoorRoom) -> String {
        var text = room.description
        let furn = room.furniture.prefix(6).joined(separator: "、")
        if !furn.isEmpty {
            text += (text.isEmpty ? "" : " ") + "（内有：" + furn + "）"
        }
        if text.isEmpty { text = "轻点其他房间可查看陈设" }
        return text
    }

    // MARK: - 绘制细节（上游 drawFlooringPattern / 阳光 / 兜底家具）

    private func drawFlooringPattern(context: inout GraphicsContext, room: IndoorRoom, rect: IndoorRect) {
        // IndoorFloorplanCanvas.kt:804-850：slate_tile 网格 / terrazzo 圆点 / 其余横向木纹。
        let lineColor = wallColor.opacity(isDark ? 0.14 : 0.09)
        let floorName = room.flooring.lowercased()
        if floorName == "slate_tile" {
            let step = 18.0
            var x = rect.x + step
            while x < rect.maxX - 4 {
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: rect.y)); $0.addLine(to: CGPoint(x: x, y: rect.maxY)) },
                               with: .color(lineColor), lineWidth: 1)
                x += step
            }
            var y = rect.y + step
            while y < rect.maxY - 4 {
                context.stroke(Path { $0.move(to: CGPoint(x: rect.x, y: y)); $0.addLine(to: CGPoint(x: rect.maxX, y: y)) },
                               with: .color(lineColor), lineWidth: 1)
                y += step
            }
        } else if floorName == "terrazzo" {
            let step = 16.0
            var y = rect.y + 10
            var row = 0
            while y < rect.maxY - 6 {
                var x = rect.x + (row % 2 == 0 ? 8 : 16)
                while x < rect.maxX - 6 {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1.6, y: y - 1.6, width: 3.2, height: 3.2)),
                                 with: .color(lineColor.opacity(0.9)))
                    x += step
                }
                y += step; row += 1
            }
        } else {
            let stepY = 12.0
            var y = rect.y + stepY
            while y < rect.maxY - 4 {
                context.stroke(Path { $0.move(to: CGPoint(x: rect.x + 2, y: y)); $0.addLine(to: CGPoint(x: rect.maxX - 2, y: y)) },
                               with: .color(lineColor), lineWidth: 1)
                y += stepY
            }
        }
    }

    private func drawDefaultSunlight(context: inout GraphicsContext, rect: IndoorRect) {
        // IndoorFloorplanCanvas.kt:518-541：无窗房间的默认阳光带。
        var path = Path()
        path.move(to: CGPoint(x: rect.x + rect.width * 0.18, y: rect.y))
        path.addLine(to: CGPoint(x: rect.x + rect.width * 0.62, y: rect.y))
        path.addLine(to: CGPoint(x: rect.x + rect.width * 0.74, y: rect.y + rect.height * 0.36))
        path.addLine(to: CGPoint(x: rect.x + rect.width * 0.10, y: rect.y + rect.height * 0.36))
        path.closeSubpath()
        context.fill(path, with: .color(sunlightColor))
    }

    private func drawFallbackFurniture(context: inout GraphicsContext, kind: String, rect: IndoorRect) {
        // IndoorFloorplanCanvas.kt:1110-1151 的简化轮廓（仅保留可辨认的几何块）。
        func block(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color, radius: Double = 5) {
            let r = CGRect(x: rect.x + rect.width * x, y: rect.y + rect.height * y,
                           width: rect.width * w, height: rect.height * h)
            context.fill(Path(roundedRect: r, cornerRadius: CGFloat(radius)), with: .color(color))
        }
        switch kind.lowercased() {
        case "living":
            block(0.14, 0.24, 0.46, 0.20, furnFabric)
            block(0.22, 0.52, 0.30, 0.16, furnWood.opacity(0.65))
            context.fill(Path(ellipseIn: CGRect(x: rect.x + rect.width * 0.82 - 6, y: rect.y + rect.height * 0.24 - 6, width: 12, height: 12)),
                         with: .color(plantColor.opacity(0.55)))
        case "study":
            block(0.16, 0.24, 0.58, 0.18, furnWood.opacity(0.78), radius: 4)
        case "bedroom":
            block(0.20, 0.22, 0.56, 0.46, furnFabric, radius: 6)
            block(0.26, 0.26, 0.20, 0.12, Color.white.opacity(isDark ? 0.24 : 0.82), radius: 3)
        case "balcony":
            context.fill(Path(ellipseIn: CGRect(x: rect.x + rect.width * 0.38 - 7, y: rect.y + rect.height * 0.54 - 7, width: 14, height: 14)),
                         with: .color(furnFabric))
        case "kitchen":
            block(0.22, 0.30, 0.56, 0.28, furnWood.opacity(0.75))
        default:
            break
        }
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255.0,
                  green: Double((hex >> 8) & 0xFF) / 255.0,
                  blue: Double(hex & 0xFF) / 255.0)
    }
}
