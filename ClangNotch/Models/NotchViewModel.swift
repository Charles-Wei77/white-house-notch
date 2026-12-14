// NotchViewModel.swift
// View model for notch state and animations

import SwiftUI
import Combine

enum NotchState {
    case closed
    case open
    case peeking
}

@MainActor
final class NotchViewModel: ObservableObject {
    @Published private(set) var notchState: NotchState = .closed
    @Published var notchSize: CGSize
    @Published var closedNotchSize: CGSize
    /// True while a collapse from the open panel or a dropdown is still travelling onto the
    /// physical notch. The surface stays drawn until it lands, instead of being scaled away
    /// mid-flight by the closed-notch dismiss effect.
    @Published private(set) var isSettlingClosed = false
    private var settleTask: Task<Void, Never>?

    private var animationSpring: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .interactiveSpring(response: 0.38, dampingFraction: 0.8, blendDuration: 0)
            : notchOpenSpring
    }
    private var peekTask: Task<Void, Never>?
    /// True while the outline moves in Core Animation (`NotchShell`): the open panel opening or
    /// closing, or a dropdown that came while it folded. SwiftUI's own trim and glow stay out of
    /// the way meanwhile; the shell draws the trim.
    @Published private(set) var shellActive = false
    /// Whether the closed notch shows anything once a collapse lands (wings, a glow); without,
    /// the surface melts away as it lands (`IdleLandingFade`). Kept up to date by the view.
    var closedNotchShows = true
    private var closedPresentationWidth: CGFloat
    private var hasMeasuredClosedPresentation = false

    init() {
        let size = getClosedNotchSize()
        self.notchSize = size
        self.closedNotchSize = size
        self.closedPresentationWidth = size.width

        // Recompute the notch shape when displays change (connect/disconnect external).
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                self?.recomputeNotchSize()
            }
        }
        // Another display picked in 설정 has its own notch, or none.
        NotificationCenter.default.addObserver(forName: .notchDisplayChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.recomputeNotchSize() }
        }
    }

    private func recomputeNotchSize() {
        NotchDetector.refreshChosenDisplay()
        let size = getClosedNotchSize()
        closedNotchSize = size
        if notchState == .closed {
            notchSize = CGSize(width: max(size.width, closedPresentationWidth), height: size.height)
            if shellActive {
                // A collapse still folding lands on the new notch.
                NotchShell.shared.reland(on: closedOutline, fadeAtLanding: !closedNotchShows) { [weak self] in
                    self?.shellLanded()
                }
            }
        }
    }

    /// The closed wings are content-sized. Keep their rendered outer width as the
    /// next resize animation's real starting point instead of the camera width.
    func updateClosedPresentationWidth(_ width: CGFloat) {
        guard notchState == .closed else { return }
        let measuredWidth = max(closedNotchSize.width, width)
        guard abs(measuredWidth - closedPresentationWidth) > 0.5 else { return }
        closedPresentationWidth = measuredWidth

        if shellActive {
            // The outline is still folding onto the closed notch: it lands on the new width.
            NotchShell.shared.reland(on: closedOutline, fadeAtLanding: !closedNotchShows) { [weak self] in
                self?.shellLanded()
            }
            hasMeasuredClosedPresentation = true
            withoutAnimation { notchSize = CGSize(width: measuredWidth, height: closedNotchSize.height) }
        } else if hasMeasuredClosedPresentation {
            withAnimation(closedWingResizeAnimation) {
                notchSize = CGSize(width: measuredWidth, height: closedNotchSize.height)
            }
        } else {
            hasMeasuredClosedPresentation = true
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                notchSize = CGSize(width: measuredWidth, height: closedNotchSize.height)
            }
        }
    }

    /// Once the closed surface has shrunk into the camera, reset its invisible
    /// layout so the next entrance starts from the physical notch width.
    func resetClosedPresentationAfterDismiss() {
        guard notchState == .closed else { return }
        closedPresentationWidth = closedNotchSize.width
        hasMeasuredClosedPresentation = false
        notchSize = closedNotchSize
    }

    func open(size: CGSize = openNotchSize) {
        peekTask?.cancel()
        endSettling()
        guard notchState != .open else {
            resizeOpen(to: size)
            return
        }
        let shell = NotchShell.shared
        // A collapse still folding (a click on it) turns round where it is; the picture of the
        // panel it was fading out goes, and SwiftUI builds the panel again.
        shell.hideSnapshot()
        // The outline goes out to the render server first (`move` flushes), so it is moving
        // while SwiftUI builds the open panel, once, at its final size.
        shell.move(from: swiftUIOutline, to: openOutline(size), motion: NotchShell.openMotion) { [weak self] in
            self?.shellOpened()
        }
        withoutAnimation {
            notchState = .open
            notchSize = size
            shellActive = true
        }
    }

    func resizeOpen(to size: CGSize) {
        guard notchState == .open else { return }
        if shellActive {
            // The outline is still opening: aim it at the new size, lay the panel out once for it.
            guard size != notchSize else { return }
            NotchShell.shared.move(from: openOutline(notchSize), to: openOutline(size),
                                   motion: NotchShell.openMotion) { [weak self] in self?.shellOpened() }
            withoutAnimation { notchSize = size }
            return
        }
        withAnimation(animationSpring) { notchSize = size }
    }

    /// Resizes a dropdown in place; unlike `peek` it may pass `maximumPeekHeight`.
    func resizePeek(to size: CGSize) {
        guard notchState == .peeking else { return }
        if shellActive {
            // The outline is still springing out to the dropdown: aim it at the new size.
            guard size != notchSize else { return }
            NotchShell.shared.move(from: openOutline(notchSize), to: openOutline(size), motion: NotchShell.openMotion,
                                   dropdown: true) { [weak self] in self?.shellOpened() }
            withoutAnimation { notchSize = size }
            return
        }
        withAnimation(animationSpring) { notchSize = size }
    }

    /// How the notch is collapsing right now; the view animates its size with the same curve.
    private(set) var closeAnimation = notchCloseAnimation
    /// How long that collapse takes.
    private(set) var closeDuration = notchCloseDuration

    func close() {
        peekTask?.cancel()
        guard notchState == .open else {
            collapseToClosed()
            return
        }
        foldShell()
    }

    /// The open panel, or a dropdown still springing out on the render server, folds there: the
    /// outline starts shrinking, a picture of the panel goes over it and fades out, and SwiftUI
    /// switches to the closed notch at once, as it did when it drew the collapse.
    private func foldShell() {
        let shell = NotchShell.shared
        let from = swiftUIOutline
        shell.move(from: from, to: closedOutline, motion: NotchShell.closeMotion,
                   fadeAtLanding: !closedNotchShows, dropdown: notchState == .peeking) { [weak self] in
            self?.shellLanded()
        }
        // Taking the picture keeps the main thread a while; the outline is already moving.
        shell.freezeContent(from)
        closeAnimation = notchCloseAnimation
        closeDuration = NotchShell.closeDuration
        settleTask?.cancel()
        withoutAnimation {
            notchSize = CGSize(width: closedPresentationWidth, height: closedNotchSize.height)
            notchState = .closed
            isSettlingClosed = true
            shellActive = true
        }
    }

    // MARK: - The outline in Core Animation (`NotchShell`)

    private func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    /// The outline SwiftUI draws now, at rest.
    private var swiftUIOutline: NotchShell.Outline {
        notchState == .closed ? closedOutline : openOutline(notchSize)
    }

    private func openOutline(_ size: CGSize) -> NotchShell.Outline {
        NotchShell.Outline(width: size.width, height: size.height,
                           top: cornerRadiusInsets.opened.top, bottom: cornerRadiusInsets.opened.bottom)
    }

    private var closedOutline: NotchShell.Outline {
        NotchShell.Outline(width: closedPresentationWidth, height: closedNotchSize.height,
                           top: cornerRadiusInsets.closed.top, bottom: cornerRadiusInsets.closed.bottom)
    }

    private func shellOpened() {
        // SwiftUI's trim first: the change opens the transaction that `finish` then joins, so
        // both go to the screen in one frame. The other way round the trim is gone for a frame.
        withoutAnimation { shellActive = false }
        NotchShell.shared.finish()
    }

    /// The outline is on the camera: the closed notch SwiftUI has drawn since the collapse began
    /// is all there is now.
    private func shellLanded() {
        settleTask?.cancel()
        withoutAnimation {
            shellActive = false
            isSettlingClosed = false
        }
        NotchShell.shared.finish()
    }

    /// Folds a dropdown away (`dropdownFoldAnimation`); the open notch still closes with `close()`.
    func fold() {
        peekTask?.cancel()
        collapseToClosed(animation: dropdownFoldAnimation, duration: dropdownFoldDuration)
    }

    private func collapseToClosed(animation: Animation = notchCloseAnimation, duration: TimeInterval = notchCloseDuration) {
        if notchState == .peeking, shellActive {
            // A dropdown the outline is still drawing folds back the same way.
            foldShell()
            return
        }
        let wasExpanded = notchState != .closed
        closeAnimation = animation
        closeDuration = duration
        withAnimation(animation) {
            notchSize = CGSize(width: closedPresentationWidth, height: closedNotchSize.height)
            notchState = .closed
            if wasExpanded { isSettlingClosed = true }
        }
        guard wasExpanded else { return }
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.isSettlingClosed = false
        }
    }

    private func endSettling() {
        settleTask?.cancel()
        isSettlingClosed = false
    }

    /// Briefly expand the notch to show a notification, then return to closed state
    func peek(duration: TimeInterval?, additionalHeight: CGFloat = 60, width: CGFloat = questionNotchWidth) {
        guard notchState != .open else { return }

        peekTask?.cancel()
        endSettling()

        // Expand to a smaller "peek" size
        let peekSize = CGSize(
            width: width,
            height: min(maximumPeekHeight, closedNotchSize.height + additionalHeight)
        )

        if shellActive {
            // A collapse still folding turns round where it is, on the render server, as a click
            // on it does; SwiftUI builds the dropdown once, at its size.
            let shell = NotchShell.shared
            shell.hideSnapshot()
            shell.move(from: swiftUIOutline, to: openOutline(peekSize), motion: NotchShell.openMotion,
                       dropdown: true) { [weak self] in
                self?.shellOpened()
            }
            withoutAnimation {
                notchState = .peeking
                notchSize = peekSize
            }
        } else {
            withAnimation(animationSpring) {
                notchState = .peeking
                notchSize = peekSize
            }
        }

        if let duration {
            peekTask = Task {
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }

                await MainActor.run { collapseToClosed() }
            }
        }
    }
}
