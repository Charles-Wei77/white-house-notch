import CoreGraphics
import Foundation

// Prints the id of a window of process `pid` whose title contains `title`, for
// `screencapture -l`: one window, wherever it is and whatever covers it.
//   window-id <pid> <title>
guard CommandLine.arguments.count == 3, let pid = Int32(CommandLine.arguments[1]) else {
    FileHandle.standardError.write(Data("usage: window-id <pid> <title>\n".utf8))
    exit(2)
}
let title = CommandLine.arguments[2]
let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows where (window[kCGWindowOwnerPID as String] as? Int32) == pid {
    if (window[kCGWindowName as String] as? String ?? "").contains(title), let id = window[kCGWindowNumber as String] as? Int {
        print(id)
        exit(0)
    }
}
exit(1)
