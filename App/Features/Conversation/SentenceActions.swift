import SwiftUI
import UIKit

/// How the buttons for a tapped transcript sentence appear (Javier 2026-12-12: keep the sentence
/// highlighted in place and put Play / Edit Line / Copy right at the thumb, no pop-up repeating it).
enum SentenceActionsStyle: String, CaseIterable, Identifiable, Sendable {
    /// The iOS edit menu (the callout used for text selection), pointing at the tap.
    case editMenu
    /// A small Liquid Glass button bar floating just above the tap.
    case glassBar

    static let settingsKey = "sentenceActionsStyle"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .editMenu: "Edit menu"
        case .glassBar: "Button bar"
        }
    }
}

/// One button for a tapped sentence. `children` makes it a submenu (Said by…).
struct SentenceAction: Identifiable {
    let id = UUID()
    var title: String
    var systemImage: String?
    var isPrimary = true
    var children: [SentenceAction] = []
    var perform: () -> Void = {}
}

/// What to show: the tapped sentence's actions, anchored at the tap (window coordinates).
struct SentenceActionsRequest: Equatable {
    /// New for every tap, so tapping the same sentence again re-opens the buttons.
    let token: UUID
    let point: CGPoint
    let actions: [SentenceAction]
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.token == rhs.token && lhs.point == rhs.point }
}

/// Shows the buttons for the tapped sentence in the chosen style. Lay it over the transcript list.
struct SentenceActionsOverlay: View {
    let style: SentenceActionsStyle
    let request: SentenceActionsRequest?
    let onDismiss: () -> Void

    var body: some View {
        switch style {
        case .editMenu:
            EditMenuPresenter(request: request, onDismiss: onDismiss)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        case .glassBar:
            GeometryReader { geo in
                if let request {
                    SentenceGlassBar(actions: request.actions, onDone: onDismiss)
                        .position(barCenter(for: request.point, in: geo.frame(in: .global)))
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                        .id(request.token)
                }
            }
            .animation(.snappy(duration: 0.2), value: request?.token)
        }
    }

    @State private var barSize = CGSize(width: 260, height: 56)

    /// Just above the thumb (below it when the tap is near the top), kept on screen.
    private func barCenter(for global: CGPoint, in frame: CGRect) -> CGPoint {
        let local = CGPoint(x: global.x - frame.minX, y: global.y - frame.minY)
        let half = barSize.width / 2 + 8
        let x = min(max(local.x, half), frame.width - half)
        let gap: CGFloat = 34
        let above = local.y - gap - barSize.height / 2
        let y = above > barSize.height / 2 + 8 ? above : local.y + gap + barSize.height / 2
        return CGPoint(x: x, y: y)
    }
}

// MARK: Option B: glass button bar

private struct SentenceGlassBar: View {
    let actions: [SentenceAction]
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(actions.filter(\.isPrimary)) { action in
                Button {
                    action.perform()
                    onDone()
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: action.systemImage ?? "circle").font(.body.weight(.semibold))
                            .frame(height: 22)
                        Text(action.title).font(.caption2.weight(.medium))
                    }
                    .frame(minWidth: 56, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            let more = actions.filter { !$0.isPrimary }
            if !more.isEmpty {
                Menu {
                    ForEach(more) { item in
                        if item.children.isEmpty {
                            Button(item.title) { item.perform(); onDone() }
                        } else {
                            Menu(item.title) {
                                ForEach(item.children) { child in
                                    Button(child.title) { child.perform(); onDone() }
                                }
                            }
                        }
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "ellipsis").font(.body.weight(.semibold))
                            .frame(height: 22)
                        Text("More").font(.caption2.weight(.medium))
                    }
                    .frame(minWidth: 52, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        // A frosted base under the glass so the transcript doesn't show through the labels.
        .background(.thickMaterial, in: .capsule)
        .glassEffect(.regular.interactive(), in: .capsule)
        .fixedSize()
    }
}

// MARK: Option A: iOS edit menu

/// Presents a UIEditMenuInteraction menu at the tap. The view itself takes no touches.
private struct EditMenuPresenter: UIViewRepresentable {
    let request: SentenceActionsRequest?
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let interaction = UIEditMenuInteraction(delegate: context.coordinator)
        view.addInteraction(interaction)
        context.coordinator.interaction = interaction
        context.coordinator.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onDismiss = onDismiss
        guard let request else {
            if coordinator.presented != nil { coordinator.interaction?.dismissMenu() }
            return
        }
        guard request.token != coordinator.presented else { return }
        coordinator.presented = request.token
        coordinator.menu = Self.menu(for: request.actions)
        let point = view.convert(request.point, from: nil)
        let config = UIEditMenuConfiguration(identifier: request.token as NSUUID, sourcePoint: point)
        config.preferredArrowDirection = .automatic
        DispatchQueue.main.async { coordinator.interaction?.presentEditMenu(with: config) }
    }

    static func menu(for actions: [SentenceAction]) -> UIMenu {
        func element(_ action: SentenceAction) -> UIMenuElement {
            if action.children.isEmpty {
                return UIAction(title: action.title, image: action.systemImage.map { UIImage(systemName: $0) } ?? nil) { _ in
                    action.perform()
                }
            }
            return UIMenu(title: action.title, children: action.children.map(element))
        }
        return UIMenu(children: actions.map(element))
    }

    @MainActor
    final class Coordinator: NSObject, @MainActor UIEditMenuInteractionDelegate {
        weak var interaction: UIEditMenuInteraction?
        weak var view: UIView?
        var menu: UIMenu?
        var presented: UUID?
        var onDismiss: () -> Void = {}

        func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                                 menuFor configuration: UIEditMenuConfiguration,
                                 suggestedActions: [UIMenuElement]) -> UIMenu? {
            menu
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                                 willDismissMenuFor configuration: UIEditMenuConfiguration,
                                 animator: any UIEditMenuInteractionAnimating) {
            let id = configuration.identifier as? UUID
            animator.addCompletion { [weak self] in
                // A newer tap already replaced this menu: keep the new selection.
                guard let self, self.presented == id else { return }
                self.presented = nil
                self.onDismiss()
            }
        }
    }
}

// MARK: Which sentence is under the thumb

/// Marks each sentence's run in a paragraph's Text, so a touch can be mapped back to its line.
struct SentenceID: TextAttribute {
    let id: UUID
}

/// Where each sentence was last drawn, in the Text's own coordinates. Filled by SentenceHitRenderer.
final class SentenceHitMap: @unchecked Sendable {
    private var frames: [(id: UUID, rect: CGRect)] = []

    func record(_ frames: [(id: UUID, rect: CGRect)]) { self.frames = frames }

    /// The sentence at this point, or the nearest one on the same line (taps between words count).
    func sentence(at point: CGPoint) -> UUID? {
        if let hit = frames.first(where: { $0.rect.insetBy(dx: -4, dy: -3).contains(point) }) { return hit.id }
        return frames
            .filter { $0.rect.minY - 6 <= point.y && point.y <= $0.rect.maxY + 6 }
            .min { abs($0.rect.midX - point.x) < abs($1.rect.midX - point.x) }?.id
    }
}

/// Draws the text as usual and notes where each sentence landed.
struct SentenceHitRenderer: TextRenderer {
    let map: SentenceHitMap

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var frames: [(id: UUID, rect: CGRect)] = []
        for line in layout {
            for run in line {
                if let sentence = run[SentenceID.self] {
                    frames.append((sentence.id, run.typographicBounds.rect))
                }
            }
            context.draw(line)
        }
        map.record(frames)
    }
}

extension View {
    /// Tap a sentence, or touch and hold it (0.4 s, with a haptic), and report it with the
    /// touch point in window coordinates.
    func sentenceGestures(hits: SentenceHitMap, frame: CGRect,
                          onTap: @escaping (UUID, CGPoint) -> Void,
                          onHold: @escaping (UUID, CGPoint) -> Void) -> some View {
        modifier(SentenceGestures(hits: hits, frame: frame, onTap: onTap, onHold: onHold))
    }
}

private struct SentenceGestures: ViewModifier {
    let hits: SentenceHitMap
    let frame: CGRect
    let onTap: (UUID, CGPoint) -> Void
    let onHold: (UUID, CGPoint) -> Void
    @State private var holdCount = 0
    @State private var lastHold = Date.distantPast

    // UIKit recognizers: they report where the finger is, fire on a still hold, and leave
    // the list's scrolling alone.
    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(SentenceHoldRecognizer { point in
                guard let id = hits.sentence(at: point) else { return }
                lastHold = .now
                holdCount += 1
                onHold(id, global(point))
            })
            .gesture(SentenceTapRecognizer { point in
                // The finger lifting after a hold is not a tap.
                guard Date.now.timeIntervalSince(lastHold) > 0.6, let id = hits.sentence(at: point) else { return }
                onTap(id, global(point))
            })
            .sensoryFeedback(.selection, trigger: holdCount)
    }

    private func global(_ local: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + local.x, y: frame.minY + local.y)
    }
}

private struct SentenceHoldRecognizer: UIGestureRecognizerRepresentable {
    let action: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.4
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        guard recognizer.state == .began else { return }
        action(context.converter.localLocation)
    }
}

private struct SentenceTapRecognizer: UIGestureRecognizerRepresentable {
    let action: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer { UITapGestureRecognizer() }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        action(context.converter.localLocation)
    }
}
