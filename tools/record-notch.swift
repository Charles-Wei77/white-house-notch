import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

// The top middle of the built-in screen, where the notch opens, at the display's own rate (120 Hz
// on this Mac), for looking at an animation frame by frame:
//
//   swiftc tools/record-notch.swift -o "$TMPDIR/record-notch"
//   record-notch <seconds> <out.mp4> [<width pt> <height pt>] [--pid <pid> | --app <pid>]
//
// With --pid only that app's windows go in, over the wallpaper and the bare menu bar: no other
// window, menu or status item of this Mac ends up in the video. Those are the windows it has
// when the recording starts. With --app it is the app itself, over black: a window it opens
// later (the brief, from `--motion-bench`) is in the video too.
//
// Next to the video it writes <out>.frames.json: the host time (CACurrentMediaTime's clock, in
// seconds) of every frame the screen really changed in. A gap longer than one refresh while
// something moves is a frame the screen missed, whichever thread was late; the app's own
// `--motion-bench` sees only its main thread.

let args = CommandLine.arguments
guard args.count >= 3, let seconds = Double(args[1]) else {
    FileHandle.standardError.write(Data("usage: record-notch <seconds> <out.mp4> [<width pt> <height pt>]\n".utf8))
    exit(2)
}
let outURL = URL(fileURLWithPath: args[2])
let dimensions = args.dropFirst(3).prefix { $0 != "--pid" && $0 != "--app" }
let widthPt = dimensions.count == 2 ? Double(dimensions[3]) ?? 600 : 600
let heightPt = dimensions.count == 2 ? Double(dimensions[4]) ?? 600 : 600
let onlyPid: pid_t?
let wholeApp = args.dropFirst(3).contains("--app")
if let flag = args.dropFirst(3).firstIndex(where: { $0 == "--pid" || $0 == "--app" }) {
    guard flag + 2 == args.count, let pid = pid_t(args[flag + 1]), pid > 0 else { exit(2) }
    onlyPid = pid
} else {
    onlyPid = nil
}

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    var started = false
    var frames: [Double] = []
    let queue = DispatchQueue(label: "record-notch")

    init(url: URL, width: Int, height: Int) throws {
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 40_000_000,
                AVVideoExpectedSourceFrameRateKey: 120,
                AVVideoMaxKeyFrameIntervalKey: 120,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete
        else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
        if !started {
            writer.startWriting()
            writer.startSession(atSourceTime: pts)
            started = true
        }
        frames.append(pts.seconds)
        if input.isReadyForMoreMediaData { input.append(buffer) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        FileHandle.standardError.write(Data("stream stopped: \(error)\n".utf8))
    }
}

let done = DispatchSemaphore(value: 0)
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        // The built-in display: the one with the notch (the main display on this Mac).
        guard let display = content.displays.first(where: { CGDisplayIsBuiltin($0.displayID) != 0 }) ?? content.displays.first else {
            print("no display"); exit(1)
        }
        let scale = Double(CGDisplayCopyDisplayMode(display.displayID)?.pixelWidth ?? display.width) / Double(display.width)
        let source = CGRect(x: (Double(display.width) - widthPt) / 2, y: 0, width: widthPt, height: heightPt)
        let config = SCStreamConfiguration()
        config.sourceRect = source
        config.width = Int(widthPt * scale)
        config.height = Int(heightPt * scale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        config.queueDepth = 8
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let recorder = try Recorder(url: outURL, width: config.width, height: config.height)
        let filter: SCContentFilter
        if let onlyPid, wholeApp {
            guard let app = content.applications.first(where: { $0.processID == onlyPid }) else {
                print("no app with pid \(onlyPid)"); exit(1)
            }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        } else if let onlyPid {
            // The app's own windows, the wallpaper and the menu bar's backdrop (not its items).
            let windows = content.windows.filter { w in
                w.owningApplication?.processID == onlyPid
                    || (w.owningApplication?.bundleIdentifier == "com.apple.WindowManager" && w.title == "Wallpaper")
                    || (w.owningApplication == nil && (w.title == "Menubar" || (w.title ?? "").hasSuffix("Backstop")))
            }
            filter = SCContentFilter(display: display, including: windows)
        } else {
            filter = SCContentFilter(display: display, excludingWindows: [])
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: recorder)
        try stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: recorder.queue)
        try await stream.startCapture()
        try await Task.sleep(for: .seconds(seconds))
        try await stream.stopCapture()
        recorder.queue.sync {}
        recorder.input.markAsFinished()
        await recorder.writer.finishWriting()
        let json = try JSONSerialization.data(withJSONObject: ["scale": scale, "frames": recorder.frames])
        try json.write(to: outURL.deletingPathExtension().appendingPathExtension("frames.json"))
        print("wrote \(outURL.path): \(recorder.frames.count) frames")
    } catch {
        print("record failed: \(error)")
        exit(1)
    }
    done.signal()
}
done.wait()
