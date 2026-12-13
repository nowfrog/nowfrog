import SwiftUI

/// A Liquid Glass segmented control that behaves like iOS 26's own (the tab bar, UISegmentedControl): tap a segment,
/// or press and drag the selection across the segments (it swells into a lens under the finger, stretches with the
/// drag's speed and ticks a haptic on every segment it crosses), or flick sideways anywhere on the control; on
/// release the thumb springs onto the segment and the selection is committed once. A tap on the segment already
/// selected calls `onReselect` (Photos: Library again scrolls to the newest photos).
struct PhotoSegmentedControl<Value: Hashable, SegmentLabel: View>: View {
    let values: [Value]
    @Binding var selection: Value
    let segmentWidth: CGFloat
    let height: CGFloat
    let accessibilityName: (Value) -> String
    let onReselect: (() -> Void)?
    /// The segment's content; `true` while it is the one selected (or under the dragged thumb).
    let label: (Value, Bool) -> SegmentLabel

    /// The thumb's center while the finger moves it (nil at rest: it sits on the selection).
    @State private var dragX: CGFloat?
    @State private var pressed = false
    /// Horizontal stretch while dragging fast (0…0.18).
    @State private var stretch: CGFloat = 0
    /// The segment under the dragged thumb.
    @State private var hover: Int?
    /// Where inside the thumb the finger grabbed it (so it does not jump to center under the finger).
    @State private var grab: CGFloat = 0
    @State private var grabbedThumb = false
    @State private var tick = 0

    init(_ values: [Value], selection: Binding<Value>, segmentWidth: CGFloat, height: CGFloat,
         accessibilityName: @escaping (Value) -> String, onReselect: (() -> Void)? = nil,
         @ViewBuilder label: @escaping (Value, Bool) -> SegmentLabel) {
        self.values = values
        _selection = selection
        self.segmentWidth = segmentWidth
        self.height = height
        self.accessibilityName = accessibilityName
        self.onReselect = onReselect
        self.label = label
    }

    private var selectedIndex: Int { values.firstIndex(of: selection) ?? 0 }
    private var restingCenter: CGFloat { (CGFloat(selectedIndex) + 0.5) * segmentWidth }
    private var activeIndex: Int { hover ?? selectedIndex }

    private func index(at x: CGFloat) -> Int {
        min(max(Int(floor(x / segmentWidth)), 0), values.count - 1)
    }

    private func clampCenter(_ x: CGFloat) -> CGFloat {
        min(max(x, segmentWidth / 2), CGFloat(values.count) * segmentWidth - segmentWidth / 2)
    }

    var body: some View {
        let center = dragX ?? restingCenter
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(pressed ? 0.16 : 0.11))
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(pressed ? 0.35 : 0), lineWidth: 0.6)
                }
                .shadow(color: .black.opacity(pressed ? 0.18 : 0), radius: pressed ? 8 : 0, y: pressed ? 2 : 0)
                .frame(width: segmentWidth, height: height)
                .scaleEffect(x: pressed ? 1.1 + stretch : 1, y: pressed ? 1.1 - stretch * 0.35 : 1)
                .offset(x: center - segmentWidth / 2)
                .allowsHitTesting(false)
            HStack(spacing: 0) {
                ForEach(values.indices, id: \.self) { i in
                    label(values[i], i == activeIndex)
                        .frame(width: segmentWidth, height: height)
                        .contentShape(.capsule)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(accessibilityName(values[i]))
                        .accessibilityAddTraits(i == selectedIndex ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { commit(i, tapped: true) }
                }
            }
        }
        .frame(width: segmentWidth * CGFloat(values.count), height: height, alignment: .leading)
        .contentShape(.capsule)
        .gesture(drag)
        .padding(3)
        .glassEffect(.regular.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: tick)
        .accessibilityElement(children: .contain)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in
                if !pressed {
                    grabbedThumb = abs(v.startLocation.x - restingCenter) <= segmentWidth / 2
                    grab = grabbedThumb ? v.startLocation.x - restingCenter : 0
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.62)) { pressed = true }
                }
                let moved = abs(v.translation.width) > 5
                guard grabbedThumb || moved else { return }
                let x = clampCenter(v.location.x - grab)
                let speed = abs(v.velocity.width)
                if dragX == nil {
                    // Starting off the thumb: the lens slides under the finger first, then follows it.
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.78)) { dragX = x }
                } else {
                    dragX = x
                }
                withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.7)) {
                    stretch = min(0.18, speed / 4000)
                }
                let i = index(at: x)
                if i != activeIndex {
                    hover = i
                    tick += 1
                }
            }
            .onEnded { v in
                let moved = abs(v.translation.width) > 5
                if !moved {
                    commit(index(at: v.location.x), tapped: true)
                    return
                }
                // A flick carries on: where the thumb would come to rest decides the segment.
                let base = dragX ?? restingCenter
                let projected = clampCenter(base + (v.predictedEndTranslation.width - v.translation.width) * 0.5)
                let target = abs(v.velocity.width) > 350 ? index(at: projected) : index(at: base)
                if target != activeIndex { tick += 1 }
                commit(target, tapped: false)
            }
    }

    private func commit(_ i: Int, tapped: Bool) {
        let value = values[i]
        let same = value == selection
        withAnimation(.spring(response: 0.36, dampingFraction: 0.74)) {
            pressed = false
            dragX = nil
            stretch = 0
            hover = nil
            if !same { selection = value }
        }
        if tapped {
            if same { onReselect?() } else { tick += 1 }
        }
    }
}
