import SwiftUI
import UIKit

// Tap a transcript sentence to play from it; touch and hold it for Edit Line / Copy in the
// iOS edit menu, pointing at the thumb (Javier 2026-12-12, option A). No pop-up repeats the text.

/// One button for a tapped sentence. `children` makes it a submenu (Said by…).
struct SentenceAction: Identifiable {
    let id = UUID()
    var title: String
    var systemImage: String?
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

/// Shows the held sentence's buttons in the iOS edit menu at the thumb. Lay it over the transcript list.
struct SentenceActionsOverlay: View {
    let request: SentenceActionsRequest?
    let onDismiss: () -> Void

    var body: some View {
        EditMenuPresenter(request: request, onDismiss: onDismiss)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: iOS edit menu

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
    func sentenceGestures(hits: SentenceHitMap,
                          onTap: @escaping (UUID, CGPoint) -> Void,
                          onHold: @escaping (UUID, CGPoint) -> Void) -> some View {
        modifier(SentenceGestures(hits: hits, onTap: onTap, onHold: onHold))
    }
}

private struct SentenceGestures: ViewModifier {
    let hits: SentenceHitMap
    let onTap: (UUID, CGPoint) -> Void
    let onHold: (UUID, CGPoint) -> Void
    @State private var holdCount = 0
    @State private var lastHold = Date.distantPast

    // UIKit recognizers: they report where the finger is, fire on a still hold, and leave
    // the list's scrolling alone.
    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(SentenceHoldRecognizer { local, global in
                guard let id = hits.sentence(at: local) else { return }
                lastHold = .now
                holdCount += 1
                onHold(id, global)
            })
            .gesture(SentenceTapRecognizer { local, global in
                // The finger lifting after a hold is not a tap.
                guard Date.now.timeIntervalSince(lastHold) > 0.6, let id = hits.sentence(at: local) else { return }
                onTap(id, global)
            })
            .sensoryFeedback(.selection, trigger: holdCount)
    }
}

private struct SentenceHoldRecognizer: UIGestureRecognizerRepresentable {
    /// The touch in the Text's own space (to find the sentence) and in window space (to place the menu).
    let action: (_ local: CGPoint, _ global: CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.4
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        guard recognizer.state == .began else { return }
        action(context.converter.localLocation, context.converter.location(in: .global))
    }
}

private struct SentenceTapRecognizer: UIGestureRecognizerRepresentable {
    let action: (_ local: CGPoint, _ global: CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer { UITapGestureRecognizer() }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        action(context.converter.localLocation, context.converter.location(in: .global))
    }
}
