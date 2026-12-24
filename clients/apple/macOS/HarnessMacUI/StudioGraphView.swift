import HarnessContracts
import SwiftUI

public struct StudioGraphView: View {
    public enum DisplayMode: String, CaseIterable, Identifiable {
        case graph = "Graph"
        case accessibleList = "Accessible List"

        public var id: String { rawValue }
    }

    private static let cardSize = CGSize(width: 192, height: 86)

    @Bindable var model: HarnessAppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var displayMode: DisplayMode = .graph
    @State private var zoomScale: CGFloat = 1.0
    @State private var isShowingConnectSheet = false
    @State private var activeDragOffset: [String: CGSize] = [:]

    public init(model: HarnessAppModel) {
        self.model = model
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            if displayMode == .graph {
                VStack(spacing: 0) {
                    if model.agents.isEmpty {
                        ContentUnavailableView(
                            "No Agents in Studio",
                            systemImage: "point.3.connected.trianglepath.dotted",
                            description: Text("Use New Agent (+) in the toolbar to create an idle agent without triggering inference.")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        graphCanvasView
                        if !model.edges.isEmpty {
                            Divider()
                            edgeControlsStrip
                        }
                    }
                }
            } else {
                accessibleListView
            }

            floatingHUD
                .padding(.bottom, model.edges.isEmpty || displayMode == .accessibleList ? 14 : 52)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $isShowingConnectSheet) {
            ConnectEdgeSheet(model: model, isPresented: $isShowingConnectSheet)
        }
    }

    private var floatingHUD: some View {
        HStack(spacing: 10) {
            Picker("View", selection: $displayMode) {
                ForEach(DisplayMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 200)

            if displayMode == .graph {
                Divider().frame(height: 16)

                Button {
                    adjustZoom(by: -0.15)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Zoom Out")

                Text("\(Int(zoomScale * 100))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 38)

                Button {
                    adjustZoom(by: 0.15)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Zoom In")

                Button("Reset") {
                    if reduceMotion {
                        zoomScale = 1.0
                        model.resetNodeLayout()
                    } else {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            zoomScale = 1.0
                            model.resetNodeLayout()
                        }
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }

            Divider().frame(height: 16)

            Button {
                isShowingConnectSheet = true
            } label: {
                Label("Connect", systemImage: "arrow.triangle.branch")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .disabled(model.agents.count < 2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }

    private var graphCanvasView: some View {
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                // Freeform-inspired subtle dot-grid background + perimeter-anchored directed Bezier edges.
                Canvas { context, size in
                    let gridStep: CGFloat = 24
                    var x: CGFloat = gridStep
                    while x < size.width {
                        var y: CGFloat = gridStep
                        while y < size.height {
                            let dot = CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5)
                            context.fill(Path(ellipseIn: dot), with: .color(.secondary.opacity(0.18)))
                            y += gridStep
                        }
                        x += gridStep
                    }

                    for edge in model.edges {
                        guard let geometry = edgeGeometry(for: edge) else { continue }

                        var curve = Path()
                        curve.move(to: geometry.start)
                        curve.addCurve(to: geometry.end, control1: geometry.control1, control2: geometry.control2)

                        let strokeStyle = StrokeStyle(
                            lineWidth: edge.enabled ? 2.0 : 1.25,
                            dash: edge.enabled ? [] : [5, 4]
                        )
                        let edgeColor: Color = edge.enabled ? .accentColor.opacity(0.85) : .secondary.opacity(0.5)
                        context.stroke(curve, with: .color(edgeColor), style: strokeStyle)

                        // Origin dot at source card perimeter.
                        let originDot = CGRect(
                            x: geometry.start.x - 2.5,
                            y: geometry.start.y - 2.5,
                            width: 5,
                            height: 5
                        )
                        context.fill(Path(ellipseIn: originDot), with: .color(edgeColor))

                        // Filled directional arrowhead aligned to incoming Bezier tangent at target perimeter.
                        let tangentX = geometry.end.x - geometry.control2.x
                        let tangentY = geometry.end.y - geometry.control2.y
                        let fallbackDX = geometry.end.x - geometry.start.x
                        let fallbackDY = geometry.end.y - geometry.start.y
                        let angle = hypot(tangentX, tangentY) > 0.5
                            ? atan2(tangentY, tangentX)
                            : atan2(fallbackDY, fallbackDX)
                        let arrowLength: CGFloat = 10
                        let arrowSpread: CGFloat = .pi / 6

                        let tip = geometry.end
                        let wing1 = CGPoint(
                            x: tip.x - arrowLength * cos(angle - arrowSpread),
                            y: tip.y - arrowLength * sin(angle - arrowSpread)
                        )
                        let wing2 = CGPoint(
                            x: tip.x - arrowLength * cos(angle + arrowSpread),
                            y: tip.y - arrowLength * sin(angle + arrowSpread)
                        )
                        var arrow = Path()
                        arrow.move(to: tip)
                        arrow.addLine(to: wing1)
                        arrow.addLine(to: wing2)
                        arrow.closeSubpath()
                        context.fill(arrow, with: .color(edge.enabled ? .accentColor : .secondary))
                    }
                }
                .allowsHitTesting(false)

                // Delegation depth pills at the actual Bezier midpoint of each directed edge.
                ForEach(Array(model.edges.enumerated()), id: \.offset) { _, edge in
                    if let geometry = edgeGeometry(for: edge) {
                        Text("d:\(edge.maxDepth)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.ultraThinMaterial, in: Capsule())
                            .position(geometry.midpoint)
                            .allowsHitTesting(false)
                    }
                }

                // Elevated .regularMaterial continuous-corner (12pt) agent cards.
                ForEach(model.agents, id: \.id) { agent in
                    let point = effectivePosition(for: agent.id) ?? CGPoint(x: 160, y: 120)
                    let isSelected = model.selectedAgentId == agent.id

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusColor(for: agent.availability))
                                .frame(width: 8, height: 8)
                            Image(systemName: agent.isOrchestrator ? "crown.fill" : "cpu")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(agent.name)
                                .font(.headline)
                                .lineLimit(1)
                        }

                        Text(agent.role.isEmpty ? "No role" : agent.role)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 0)

                        HStack(spacing: 6) {
                            Text(agent.modelPolicy)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                                .lineLimit(1)
                            Spacer()
                            Text("rev \(agent.revision)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(12)
                    .frame(width: Self.cardSize.width, height: Self.cardSize.height, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.accentColor : Color.secondary.opacity(0.25),
                                lineWidth: isSelected ? 2 : 1
                            )
                    )
                    .shadow(color: .black.opacity(isSelected ? 0.12 : 0.05), radius: isSelected ? 8 : 4, y: 2)
                    .position(point)
                    .onTapGesture {
                        model.selectedAgentId = agent.id
                    }
                    .gesture(
                        DragGesture(coordinateSpace: .named("studioCanvas"))
                            .onChanged { value in
                                activeDragOffset[agent.id] = value.translation
                            }
                            .onEnded { value in
                                let base = model.nodePositions[agent.id] ?? CGPoint(x: 160, y: 120)
                                let updated = CGPoint(
                                    x: max(100, base.x + value.translation.width),
                                    y: max(70, base.y + value.translation.height)
                                )
                                activeDragOffset[agent.id] = nil
                                model.updateNodePosition(agentId: agent.id, position: updated)
                            }
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(agent.name), role \(agent.role), model \(agent.modelPolicy), status \(agent.availability.rawValue), revision \(agent.revision)")
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                    .accessibilityAction {
                        model.selectedAgentId = agent.id
                    }
                }
            }
            .coordinateSpace(name: "studioCanvas")
            .frame(width: canvasSize.width, height: canvasSize.height)
            .scaleEffect(zoomScale, anchor: .topLeading)
            .frame(
                width: canvasSize.width * zoomScale,
                height: canvasSize.height * zoomScale,
                alignment: .topLeading
            )
        }
    }

    private var accessibleListView: some View {
        List {
            Section("Agents (\(model.agents.count))") {
                ForEach(model.agents, id: \.id) { agent in
                    Button {
                        model.selectedAgentId = agent.id
                    } label: {
                        HStack {
                            Circle()
                                .fill(statusColor(for: agent.availability))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(agent.name)
                                    .font(.headline)
                                Text("\(agent.role) · \(agent.modelPolicy) · \(agent.workspaceId)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(agent.availability.rawValue) · rev \(agent.revision)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.selectedAgentId == agent.id ? .isSelected : [])
                }
            }

            Section("Directed Connections (\(model.edges.count))") {
                if model.edges.isEmpty {
                    Text("No directed connections configured.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(model.edges.enumerated()), id: \.offset) { _, edge in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(model.agentDisplayName(for: edge.fromAgentId)) → \(model.agentDisplayName(for: edge.toAgentId))")
                                Text("\(edge.fromAgentId) → \(edge.toAgentId) · delegation: \(edge.allowDelegation ? "on" : "off") · max_depth: \(edge.maxDepth)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("Enabled", isOn: Binding(
                                get: { edge.enabled },
                                set: { newValue in
                                    Task {
                                        _ = await model.updateGraphEdge(
                                            fromAgentId: edge.fromAgentId,
                                            toAgentId: edge.toAgentId,
                                            enabled: newValue
                                        )
                                    }
                                }
                            ))
                            .labelsHidden()
                            .accessibilityLabel("Enable edge \(edge.fromAgentId) to \(edge.toAgentId)")

                            Button("Remove", role: .destructive) {
                                Task {
                                    _ = await model.removeGraphEdge(
                                        fromAgentId: edge.fromAgentId,
                                        toAgentId: edge.toAgentId
                                    )
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
    }

    private var edgeControlsStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Text("Edges (\(model.edges.count)):")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(Array(model.edges.enumerated()), id: \.offset) { _, edge in
                    HStack(spacing: 6) {
                        Text("\(model.agentDisplayName(for: edge.fromAgentId)) → \(model.agentDisplayName(for: edge.toAgentId))")
                            .font(.caption)
                            .foregroundStyle(edge.enabled ? .primary : .secondary)

                        Button(edge.enabled ? "Disable" : "Enable") {
                            Task {
                                _ = await model.updateGraphEdge(
                                    fromAgentId: edge.fromAgentId,
                                    toAgentId: edge.toAgentId,
                                    enabled: !edge.enabled
                                )
                            }
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)

                        Button("Remove", role: .destructive) {
                            Task {
                                _ = await model.removeGraphEdge(
                                    fromAgentId: edge.fromAgentId,
                                    toAgentId: edge.toAgentId
                                )
                            }
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }

    private var canvasSize: CGSize {
        let maxX = model.nodePositions.values.map(\.x).max() ?? 600
        let maxY = model.nodePositions.values.map(\.y).max() ?? 400
        return CGSize(width: max(840, maxX + 240), height: max(580, maxY + 220))
    }

    private func effectivePosition(for agentId: String) -> CGPoint? {
        guard let base = model.nodePositions[agentId] else { return nil }
        let offset = activeDragOffset[agentId] ?? .zero
        return CGPoint(
            x: base.x + offset.width,
            y: base.y + offset.height
        )
    }

    private struct EdgeGeometry {
        let start: CGPoint
        let end: CGPoint
        let control1: CGPoint
        let control2: CGPoint
        let midpoint: CGPoint
    }

    private func edgeGeometry(for edge: GraphEdge) -> EdgeGeometry? {
        guard
            let fromCenter = effectivePosition(for: edge.fromAgentId),
            let toCenter = effectivePosition(for: edge.toAgentId)
        else {
            return nil
        }

        let dx = toCenter.x - fromCenter.x
        let dy = toCenter.y - fromCenter.y
        let distance = hypot(dx, dy)
        guard distance > 1 else { return nil }

        let dirX = dx / distance
        let dirY = dy / distance

        let hasReverse = model.edges.contains {
            $0.fromAgentId == edge.toAgentId && $0.toAgentId == edge.fromAgentId
        }
        let normalOffset: CGFloat = hasReverse ? 24 : 0
        let normX = -dirY * normalOffset
        let normY = dirX * normalOffset
        let portOffsetScale: CGFloat = hasReverse ? 0.5 : 0
        let portFromCenter = CGPoint(
            x: fromCenter.x - dirY * 12 * portOffsetScale,
            y: fromCenter.y + dirX * 12 * portOffsetScale
        )
        let portToCenter = CGPoint(
            x: toCenter.x - dirY * 12 * portOffsetScale,
            y: toCenter.y + dirX * 12 * portOffsetScale
        )

        let start = perimeterPoint(
            from: portFromCenter,
            directionX: dirX,
            directionY: dirY,
            padding: 3
        )
        let end = perimeterPoint(
            from: portToCenter,
            directionX: -dirX,
            directionY: -dirY,
            padding: 4
        )

        let spanX = end.x - start.x
        let spanY = end.y - start.y
        let control1: CGPoint
        let control2: CGPoint
        if abs(spanX) >= abs(spanY) {
            let handle = spanX * 0.45
            control1 = CGPoint(x: start.x + handle + normX, y: start.y + normY)
            control2 = CGPoint(x: end.x - handle + normX, y: end.y + normY)
        } else {
            let handle = spanY * 0.45
            control1 = CGPoint(x: start.x + normX, y: start.y + handle + normY)
            control2 = CGPoint(x: end.x + normX, y: end.y - handle + normY)
        }

        let midX = (start.x + 3 * control1.x + 3 * control2.x + end.x) / 8
        let midY = (start.y + 3 * control1.y + 3 * control2.y + end.y) / 8
        return EdgeGeometry(
            start: start,
            end: end,
            control1: control1,
            control2: control2,
            midpoint: CGPoint(x: midX, y: midY)
        )
    }

    private func perimeterPoint(
        from center: CGPoint,
        directionX: CGFloat,
        directionY: CGFloat,
        padding: CGFloat
    ) -> CGPoint {
        let halfW = Self.cardSize.width * 0.5
        let halfH = Self.cardSize.height * 0.5
        let tx = abs(directionX) > 0.0001 ? halfW / abs(directionX) : .greatestFiniteMagnitude
        let ty = abs(directionY) > 0.0001 ? halfH / abs(directionY) : .greatestFiniteMagnitude
        let t = min(tx, ty) + padding
        return CGPoint(
            x: center.x + directionX * t,
            y: center.y + directionY * t
        )
    }

    private func adjustZoom(by delta: CGFloat) {
        let next = min(2.0, max(0.4, zoomScale + delta))
        if reduceMotion {
            zoomScale = next
        } else {
            withAnimation(.easeInOut(duration: 0.15)) {
                zoomScale = next
            }
        }
    }

    private func statusColor(for availability: AgentAvailability) -> Color {
        switch availability {
        case .active: .green
        case .created: .blue
        case .paused: .orange
        case .archived, .deleted: .secondary
        }
    }
}

private struct ConnectEdgeSheet: View {
    @Bindable var model: HarnessAppModel
    @Binding var isPresented: Bool

    @State private var fromAgentId: String = ""
    @State private var toAgentId: String = ""
    @State private var allowDelegation: Bool = true
    @State private var maxDepth: Int = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect Agents")
                .font(.headline)

            Form {
                Picker("From Agent", selection: $fromAgentId) {
                    ForEach(model.agents, id: \.id) { agent in
                        Text("\(agent.name) (\(agent.id))").tag(agent.id)
                    }
                }
                Picker("To Agent", selection: $toAgentId) {
                    ForEach(model.agents, id: \.id) { agent in
                        Text("\(agent.name) (\(agent.id))").tag(agent.id)
                    }
                }
                Toggle("Allow Delegation", isOn: $allowDelegation)
                Stepper("Max Depth: \(maxDepth)", value: $maxDepth, in: 0...10)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Add Edge") {
                    Task {
                        let ok = await model.addGraphEdge(
                            fromAgentId: fromAgentId,
                            toAgentId: toAgentId,
                            allowDelegation: allowDelegation,
                            maxDepth: UInt32(max(0, maxDepth)),
                            enabled: true
                        )
                        if ok {
                            isPresented = false
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(fromAgentId.isEmpty || toAgentId.isEmpty || fromAgentId == toAgentId)
            }
        }
        .padding()
        .frame(width: 420)
        .onAppear {
            fromAgentId = model.selectedAgentId ?? model.agents.first?.id ?? ""
            toAgentId = model.agents.first(where: { $0.id != fromAgentId })?.id ?? fromAgentId
        }
    }
}
