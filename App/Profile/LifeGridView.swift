import SwiftUI
import NowfrogCore

/// Where each square of a `LifeGrid` sits for a given width.
struct LifeGridMetrics {
    static let gutter: CGFloat = 26

    let width: CGFloat
    let columns: Int
    let rows: Int

    /// Week squares fill the width; month squares are capped so the grid stays a reasonable height.
    var cell: CGFloat {
        let fit = max(0, (width - Self.gutter) / CGFloat(max(columns, 1)))
        return columns > 20 ? fit : min(fit, 16)
    }
    var gap: CGFloat { cell * (columns > 20 ? 0.24 : 0.2) }
    var originX: CGFloat { Self.gutter + max(0, (width - Self.gutter - CGFloat(columns) * cell) / 2) }
    var height: CGFloat { CGFloat(rows) * cell }
    var radius: CGFloat { max(0.8, (cell - gap) * 0.3) }

    func rect(row: Int, column: Int) -> CGRect {
        CGRect(x: originX + CGFloat(column) * cell + gap / 2, y: CGFloat(row) * cell + gap / 2,
               width: cell - gap, height: cell - gap)
    }

    func row(at y: CGFloat) -> Int? {
        guard cell > 0, y >= 0 else { return nil }
        let r = Int(y / cell)
        return r < rows ? r : nil
    }
}

/// The time-spent tint of the grid: how busy each lived square was, in one colour.
struct LifeGridHeat {
    let heat: TimeSpentHeat
    let color: Color
    static let levels = 5
}

/// The squares grid, drawn with one `Canvas`: lived squares filled with the gradient, future ones outlined, decades
/// labelled on the left. Only the current square is a separate view, so it can pulse without redrawing the grid.
/// With `heat`, lived squares are tinted by the time spent in them instead (a faint fill when none), future ones stay
/// outlined, so lived and ahead still read apart.
struct LifeGridView: View {
    let grid: LifeGrid
    @Binding var selectedRow: Int?
    let animate: Bool
    var heat: LifeGridHeat? = nil

    @State private var width: CGFloat = 0

    init(grid: LifeGrid, selectedRow: Binding<Int?>, animate: Bool, heat: LifeGridHeat? = nil) {
        self.grid = grid
        _selectedRow = selectedRow
        self.animate = animate
        self.heat = heat
    }

    var body: some View {
        let m = LifeGridMetrics(width: width, columns: grid.columns, rows: grid.rows)
        let current = m.rect(row: grid.currentRow, column: grid.currentColumn)
        let snapshot = grid
        let selected = selectedRow
        let tint = heat
        Canvas { context, size in
            Self.draw(&context, size: size, metrics: m, grid: snapshot, selectedRow: selected, heat: tint)
        }
        .frame(maxWidth: .infinity)
        .frame(height: m.height)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            width = newWidth
        }
        .overlay(alignment: .topLeading) {
            if m.cell > 0 {
                PulsingSquare(size: current.size, radius: m.radius, animate: animate)
                    .offset(x: current.minX, y: current.minY)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(.rect)
        .onTapGesture { location in
            guard let row = m.row(at: location.y) else { return }
            selectedRow = selectedRow == row ? nil : row
        }
    }

    private nonisolated static func draw(_ context: inout GraphicsContext, size: CGSize, metrics m: LifeGridMetrics,
                                         grid: LifeGrid, selectedRow: Int?, heat: LifeGridHeat?) {
        guard m.cell > 0 else { return }
        var past = Path()
        var future = Path()
        var levels = [Path](repeating: Path(), count: LifeGridHeat.levels + 1)
        let corner = CGSize(width: m.radius, height: m.radius)
        let currentIndex = grid.currentIndex
        for row in 0..<grid.rows {
            for column in 0..<grid.columns {
                let index = row * grid.columns + column
                let r = m.rect(row: row, column: column)
                if index < currentIndex {
                    if let heat {
                        levels[heat.heat.bucket(index, of: LifeGridHeat.levels)].addRoundedRect(in: r, cornerSize: corner)
                    } else {
                        past.addRoundedRect(in: r, cornerSize: corner)
                    }
                } else if index > currentIndex {
                    future.addRoundedRect(in: r.insetBy(dx: 0.35, dy: 0.35), cornerSize: corner)
                }
            }
        }
        if let heat {
            context.fill(levels[0], with: .color(Color.primary.opacity(0.12)))
            for level in 1...LifeGridHeat.levels {
                let share = Double(level) / Double(LifeGridHeat.levels)
                context.fill(levels[level], with: .color(heat.color.opacity(0.3 + 0.7 * share)))
            }
        } else {
            context.fill(past, with: .linearGradient(Gradient(colors: LifeClockPalette.colors),
                                                     startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
        }
        context.stroke(future, with: .color(Color.primary.opacity(0.22)), lineWidth: m.cell > 12 ? 1 : 0.6)

        for row in stride(from: 0, to: grid.rows, by: 10) {
            let y = m.rect(row: row, column: 0).midY
            context.draw(Text("\(row)").font(.system(size: 9, weight: .semibold).monospacedDigit()).foregroundStyle(Color.secondary),
                         at: CGPoint(x: m.originX - 6, y: y), anchor: .trailing)
        }

        if let selected = selectedRow, selected < grid.rows {
            let first = m.rect(row: selected, column: 0)
            let last = m.rect(row: selected, column: grid.columns - 1)
            let band = first.union(last).insetBy(dx: -m.gap, dy: -m.gap)
            context.stroke(Path(roundedRect: band, cornerRadius: m.radius + m.gap),
                           with: .color(LifeClockPalette.current), lineWidth: 1.5)
        }
    }
}

/// The week (or month) being lived. Pulses unless Reduce Motion is on.
struct PulsingSquare: View {
    let size: CGSize
    let radius: CGFloat
    let animate: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let phase = animate ? (sin(t * 2 * .pi / 1.6) + 1) / 2 : 0.5
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LifeClockPalette.current)
                .frame(width: size.width, height: size.height)
                .scaleEffect(1 + 0.5 * phase)
                .shadow(color: LifeClockPalette.current.opacity(0.8 * phase), radius: 3 + 3 * phase)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// One row of week squares (this year of age), for the Today card.
struct LifeYearStrip: View {
    let grid: LifeGrid

    var body: some View {
        let grid = self.grid
        Canvas { context, size in
            let columns = grid.columns
            let cell = size.width / CGFloat(columns)
            let gap = cell * 0.25
            let corner = CGSize(width: (cell - gap) * 0.3, height: (cell - gap) * 0.3)
            var past = Path()
            var future = Path()
            var current = Path()
            for column in 0..<columns {
                let r = CGRect(x: CGFloat(column) * cell + gap / 2, y: 0, width: cell - gap, height: size.height)
                switch grid.state(row: grid.currentRow, column: column) {
                case .past: past.addRoundedRect(in: r, cornerSize: corner)
                case .current: current.addRoundedRect(in: r, cornerSize: corner)
                case .future: future.addRoundedRect(in: r.insetBy(dx: 0.35, dy: 0.35), cornerSize: corner)
                }
            }
            context.fill(past, with: .linearGradient(Gradient(colors: LifeClockPalette.colors),
                                                     startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
            context.fill(current, with: .color(LifeClockPalette.current))
            context.stroke(future, with: .color(Color.primary.opacity(0.22)), lineWidth: 0.6)
        }
        .frame(height: 9)
        .accessibilityHidden(true)
    }
}
