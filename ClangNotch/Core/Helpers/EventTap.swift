import CoreGraphics
import Foundation

/// An event tap on a thread of its own. Until an active tap has answered, macOS holds back every
/// later event of every app, the pointer's movement too: answered on the main thread, a click on
/// the notch kept the pointer still for as long as the notch took to open.
final class EventTap: @unchecked Sendable {
    /// Gives the event back, or nil to take it. Runs on the tap's thread.
    typealias Handler = (CGEventType, CGEvent) -> CGEvent?

    private let handler: Handler
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?

    /// Nil when macOS refuses the tap (no permission).
    init?(_ name: String, at location: CGEventTapLocation, options: CGEventTapOptions, mask: CGEventMask,
          handler: @escaping Handler) {
        self.handler = handler
        guard let port = CGEvent.tapCreate(
            tap: location, place: .headInsertEventTap, options: options, eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                return Unmanaged<EventTap>.fromOpaque(context).takeUnretainedValue().answer(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            return nil
        }
        self.port = port
        let ready = DispatchSemaphore(value: 0)
        // The thread holds on to `self` until its run loop stops, past an answer still being given.
        let thread = Thread { [self] in
            runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(runLoop, source, .commonModes)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        CGEvent.tapEnable(tap: port, enable: true)
    }

    /// Doesn't wait for the thread: its answer may be waiting for this one.
    func stop() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let runLoop { CFRunLoopStop(runLoop) }
    }

    private func answer(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        return handler(type, event).map(Unmanaged.passUnretained)
    }
}
