import SwiftUI
import UIKit
import NowfrogCore

/// The "gratta e vinci" when Atlas opens: the places found since the last look (`AtlasRevealPlan`), one at a time in
/// order of first visit, on the same world map. For each, the map flies to the place, a coating card lies exactly on
/// its outline, and Andrea scratches it off with a coin; under the coating the place's green (the maps' green, never a
/// flag: v3 painted the reveal in the globe's style, so with Flags the Dutch gemeenten came up red). Past ~60 % the rest
/// clears with a flourish, the place is remembered as seen at once, and the next one comes. "Reveal" clears the
/// current one, "Reveal All" the rest.
@MainActor @Observable
final class AtlasRevealDirector {
    struct Inputs {
        let plan: AtlasRevealPlan
        /// The merged file with everything (the end state).
        let file: AtlasFile
        let outlines: AtlasOutlines
        let dark: Bool
        let reduceMotion: Bool
    }

    /// The step on screen (1-based) and how many there are.
    private(set) var number = 0
    private(set) var total = 0
    private(set) var title = ""
    private(set) var subtitle = ""
    /// A card is up, waiting for the coin.
    private(set) var scratching = false
    private(set) var done = false
    /// What the map shows while the reveal runs (the places of the steps not yet scratched still unexplored).
    private(set) var paint: AtlasWorldPaint?

    @ObservationIgnored var onFinish: (@MainActor (_ summary: String) -> Void)?

    @ObservationIgnored private let map: AtlasMapHandle
    @ObservationIgnored private let model: AtlasModel
    @ObservationIgnored private var waiting: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var inputs: Inputs?

    init(map: AtlasMapHandle, model: AtlasModel) {
        self.map = map
        self.model = model
    }

    private func paint(afterSteps k: Int, _ i: Inputs) -> AtlasWorldPaint {
        AtlasWorldPaint(file: i.plan.file(i.file, afterSteps: k), year: nil, dark: i.dark)
    }

    /// The map as it was at the last look (the new places still unexplored), before anything else is shown.
    func prepare(_ inputs: Inputs) {
        self.inputs = inputs
        total = inputs.plan.steps.count
        paint = paint(afterSteps: 0, inputs)
    }

    /// Runs the whole queue (after `prepare`); returns when every place is revealed.
    func play() async {
        guard let inputs else { return }
        for (k, step) in inputs.plan.steps.enumerated() {
            if cancelled { break }
            await run(step, index: k, inputs)
        }
        finish()
    }

    /// Clears the place on screen without scratching it.
    func revealCurrent() {
        if scratching { map.view?.revealNow() } else { resume() }
    }

    /// Clears every place left at once.
    func revealAll() {
        cancelled = true
        map.view?.revealNow()
        resume()
    }

    private func resume() {
        let w = waiting
        waiting = nil
        w?.resume()
    }

    // MARK: one place

    private func run(_ step: AtlasRevealPlan.Step, index k: Int, _ i: Inputs) async {
        number = k + 1
        let unitLabel = i.file.country(step.country)?.unitLabel ?? "places"
        let countryName = i.file.country(step.country)?.name ?? step.country
        var level = AtlasShade.level(days: 1)
        switch step {
        case let .country(id, units):
            title = i.file.country(id)?.name ?? id
            let n = units.count
            subtitle = n == 0 ? "New country"
                : "New country · \(n.formatted()) \(n == 1 ? AtlasLabels.singular(unitLabel) : unitLabel)"
        case let .unit(id, _):
            let u = i.file.units.first { $0.id == id }
            title = u?.name ?? id
            subtitle = "New \(AtlasLabels.singular(unitLabel)) in \(countryName)"
            if let u { level = AtlasShade.level(days: u.days.count, photos: u.photos.count, manual: u.manual) }
        }
        let target = step.isCountry ? i.outlines.world.first { $0.id == step.id }
            : (i.outlines.units.first { $0.id == step.id } ?? model.outline(step.id))
        if let target, let view = map.view {
            // fly there, the place framed between the header and the cards
            let box = step.isCountry ? target.mainBox : target.box
            await view.fly(to: box)
            guard !cancelled else { return }
            let outline = step.isCountry ? AtlasOutline(id: target.id, box: box, rings: target.rings(near: box, degrees: 4),
                                                        name: target.name) : target
            let t = AtlasScratchTarget(id: step.id, level: step.isCountry ? .country : .unit, outline: outline,
                                       color: AtlasPalette.mapGreen(level: level, dark: i.dark))
            scratching = true
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                waiting = cont
                view.reveal(t) { [weak self] in self?.resume() }
            }
            scratching = false
        }
        // remembered at once: quitting now reveals only the rest next time
        model.saveRevealed(i.plan.seen(afterSteps: k + 1, base: model.seen))
        paint = paint(afterSteps: k + 1, i)
        guard !cancelled else { return }
        try? await Task.sleep(for: .milliseconds(i.reduceMotion ? 300 : 1100))
        map.view?.endReveal()
    }

    private func finish() {
        guard !done, let i = inputs else { return }
        done = true
        resume()
        map.view?.endReveal()
        model.markRevealed()
        paint = nil
        onFinish?(i.plan.summary)
    }
}
