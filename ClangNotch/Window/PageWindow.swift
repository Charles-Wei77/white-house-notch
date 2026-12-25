import AppKit

/// The brief's window and the settings'. The app's menu is never on show, so the usual keys of a
/// window are answered here. ⌘Q closes it too: the notch goes on, and quitting is its power button's.
class PageWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "w", "q": performClose(nil)
        case "m": performMiniaturize(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
