import Foundation
import os

@main
struct HookHTTPServerChecks {
    /// A port nothing has now, and whether something on this Mac answers there.
    static func freePort() -> UInt16 {
        for port in UInt16.random(in: 40_000..<50_000)... where !answers(port) { return port }
        preconditionFailure("no free port")
    }

    static func answers(_ port: UInt16) -> Bool {
        let end = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(end) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(end, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    static func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            usleep(50_000)
        }
        return done()
    }

    /// The app started while a copy under test had its port: it listens once that copy is gone.
    static func checkTakenPort() {
        let port = freePort(), copy = HookHTTPServer(), app = HookHTTPServer(), second = HookHTTPServer()
        copy.start(port: port, untilFree: false)
        precondition(wait(3) { answers(port) })
        let taken = OSAllocatedUnfairLock(initialState: 0)
        app.onError = { _ in taken.withLock { $0 += 1 } }
        second.onError = { _ in taken.withLock { $0 += 1 } }
        second.start(port: port, untilFree: false)
        app.start(port: port, untilFree: true)
        precondition(wait(3) { taken.withLock { $0 } >= 2 }, "Both hear that the port is taken")
        copy.stop()
        precondition(wait(5) { answers(port) }, "The app takes the port once it is free")
        app.stop()
        precondition(wait(3) { !answers(port) }, "The copy under test did not wait for it, and stopped is stopped")
        usleep(1_300_000)
        precondition(!answers(port))
    }

    static func main() {
        checkTakenPort()
        func head(_ lines: String...) -> String { lines.joined(separator: "\r\n") }
        func accepts(_ header: String) -> Bool {
            if case .accept = HookHTTPServer.verdict(forHeader: header) { return true }
            return false
        }
        func length(_ header: String) -> Int? {
            if case .accept(_, let length) = HookHTTPServer.verdict(forHeader: header) { return length }
            return nil
        }

        let local = head("POST /permission-hook HTTP/1.1", "Host: 127.0.0.1:4318", "Content-Length: 12")
        precondition(length(local) == 12, "The local hook curl is accepted with its length")
        if case .accept(let route, _) = HookHTTPServer.verdict(forHeader: local) {
            precondition(route == .permissionHook, "Routed to the permission hook")
        }
        if case .accept(let route, _) = HookHTTPServer.verdict(forHeader: head("POST /gemini-hook HTTP/1.1", "Host: 127.0.0.1:4318")) {
            precondition(route == .geminiHook, "Antigravity's hooks have their own route")
        } else {
            preconditionFailure("Antigravity's hook curl is accepted")
        }
        precondition(accepts(head("POST /permission-hook HTTP/1.1", "Host: localhost", "Content-Length: 2")),
                     "The SSH tunnel's curl posts to http://localhost/ with no port")
        precondition(accepts(head("POST /claude-hook HTTP/1.1", "Host: LOCALHOST:4318", "Content-Length: 2")),
                     "Host names are case-insensitive")
        precondition(length(head("POST /claude-hook HTTP/1.1", "Host: 127.0.0.1:4318")) == 0,
                     "No Content-Length means an empty body")

        precondition(!accepts(head("POST /permission-hook HTTP/1.1", "Host: 127.0.0.1:4318", "Content-Length: -1")),
                     "A negative length is refused (it crashed Data.prefix)")
        precondition(!accepts(head("POST /claude-hook HTTP/1.1", "Host: 127.0.0.1:4318", "Content-Length: abc")),
                     "A length that isn't a number is refused")
        precondition(!accepts(head("POST /claude-hook HTTP/1.1", "Host: 127.0.0.1:4318",
                                   "Content-Length: \(HookHTTPServer.maxBodyBytes + 1)")),
                     "An oversized body is refused before it is buffered")
        precondition(!accepts(head("POST /claude-hook HTTP/1.1", "Host: 127.0.0.1:4318",
                                   "Content-Length: 99999999999999999999999")),
                     "A length past Int is refused")
        precondition(!accepts(head("POST /permission-hook HTTP/1.1", "Host: 127.0.0.1:4318",
                                   "Origin: https://evil.example", "Content-Length: 2")),
                     "A browser page's request (it carries Origin) is refused")
        precondition(!accepts(head("POST /permission-hook HTTP/1.1", "Host: 127.0.0.1:4318",
                                   "origin: null", "Content-Length: 2")),
                     "Origin in any case, even null")
        precondition(!accepts(head("POST /permission-hook HTTP/1.1", "Host: evil.example:4318", "Content-Length: 2")),
                     "A DNS-rebound name in Host is refused")
        precondition(!accepts(head("POST /permission-hook HTTP/1.1", "Host: 127.0.0.1.evil.example", "Content-Length: 2")),
                     "Only the exact loopback names")
        precondition(!accepts(head("GET /permission-hook HTTP/1.1", "Host: 127.0.0.1:4318")),
                     "Only POST, the hooks' method")
        var replies: [Data?] = []
        let reply = HookReply { replies.append($0) }
        precondition(reply.isOpen && reply.send(nil))
        precondition(!reply.isOpen && !reply.send(Data()))
        precondition(replies.count == 1 && replies[0] == nil, "Passing back a request must not allow or deny it")
        print("HookHTTPServerChecks: all passed")
    }
}
