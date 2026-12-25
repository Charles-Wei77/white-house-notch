import AppKit
import Combine

@MainActor
final class ClipboardManager: ObservableObject {
    static let shared = ClipboardManager()

    @Published private(set) var items: [ClipboardItem] = []
    /// Each copy made in another app, for the 복사 방울 (`ClipboardOrbView`). Our own writes
    /// don't count (`ownWrite`).
    let copied = PassthroughSubject<Void, Never>()

    private let pasteboard = NSPasteboard.general
    private var lastChangeCount: Int = -1
    private var timer: Timer?
    /// The last copy seen being taken in, after those before it.
    private var taking: Task<Void, Never>?
    private let maxItems = 20
    /// Bigger images aren't kept: their thumbnail would be all there is to show.
    private let maxImageBytes = 50 * 1024 * 1024

    /// Copied images live here rather than in memory, and go when their item goes.
    nonisolated static let imageFolder: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("com.charles.whitehousenotch/Clipboard", isDirectory: true)
    }()

    private init() {
        Self.clearImageFolder()
        if AppSettings.shared.enableClipboardHistory { start() }
    }

    /// At launch and at quit: the history doesn't outlive the app.
    static func clearImageFolder() {
        // A verification copy shares the running app's cache.
        guard !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) else { return }
        try? FileManager.default.removeItem(at: imageFolder)
    }

    // MARK: - Lifecycle

    func start() {
        guard timer == nil, !DemoMode.isActive else { return }
        lastChangeCount = pasteboard.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        items.forEach(deleteImage)
        items = []
    }

    func syncWithSettings() {
        if AppSettings.shared.enableClipboardHistory {
            start()
        } else {
            stop()
        }
    }

    // MARK: - Polling

    private func poll() {
        guard Self.looks == 0 else { return }
        let current = pasteboard.changeCount
        guard current != lastChangeCount else { return }
        // Fewer than before: a copy from the phone was called off, and what was there before it is back.
        let isCopy = current > lastChangeCount
        lastChangeCount = current
        guard isCopy else { return }
        taking = Task { [taking] in
            await taking?.value
            await take(current)
        }
    }

    private func take(_ count: Int) async {
        // Copied again meanwhile, the next poll takes that instead.
        var isStillThere: Bool { timer != nil && pasteboard.changeCount == count }
        let found = await Self.look(at: pasteboard.name, making: [.fileURL, .string])
        guard isStillThere else { return }
        // What the phone copied is said, and stays there: fetching it for the history brought up
        // macOS's own "pasting from iPhone" window at every copy made on it (12-25).
        if found.contains(Self.fromPhone) {
            copied.send()
            return
        }

        // Skip transient / concealed (password manager) items
        let types = pasteboard.types ?? []
        let typeStrings = types.map(\.rawValue)
        // A transient item is an app's own passing data, not something the user copied.
        if typeStrings.contains("org.nspasteboard.TransientType") { return }
        // A password copied is still a copy: the orb says so, and the history leaves it out.
        if typeStrings.contains("org.nspasteboard.ConcealedType") {
            copied.send()
            return
        }

        // Only what the history can keep (files, an image, text) shows the orb: an app's own
        // format, such as Premiere's copied effect settings, kept it saying "copied" over
        // nothing (user report, 2026-11-17).
        let item = readItem()
        // What has text and a picture of it, as cells copied in a spreadsheet have, is the text; a
        // picture with only its own address beside it, as a browser may copy one, is the picture.
        if item.map({ isAddress($0, types: types) }) ?? true,
           let type = [NSPasteboard.PasteboardType.png, .tiff].first(where: types.contains) {
            _ = await Self.look(at: pasteboard.name, making: [type])
            guard isStillThere else { return }
            if let image = readImage(type) {
                copied.send()
                // A full screen's picture takes 50 ms to write and shrink: six frames, on the main thread.
                guard let item = await Task.detached(priority: .userInitiated, operation: { Self.imageItem(image) }).value else { return }
                if timer == nil { deleteImage(item) } else { add(item) }
                return
            }
        }
        guard let item else { return }
        copied.send()
        // Deduplicate against the most recent item
        if let first = items.first, first.text == item.text, first.files == item.files { return }
        add(item)
    }

    // MARK: - Asking what's there

    /// What macOS marks a copy made on an iPhone or iPad with.
    private nonisolated static let fromPhone = "com.apple.is-remote-clipboard"
    private nonisolated static let looking = DispatchQueue(label: "com.charles.whitehousenotch.clipboard", qos: .userInitiated)
    /// How many looks are out. Until they are back, `poll` asks nothing.
    private static var looks = 0
    /// The C interface sets itself up on first use, and two threads doing that at once crash.
    private static let isSetUp: Void = {
        let one = NSPasteboard.withUniqueName()
        one.setString("-", forType: .string)
        _ = types(on: one.name, making: [])
        one.releaseGlobally()
    }()

    /// The types on the clipboard, with the `wanted` ones (nil: all) made if an app only promised
    /// them, so that reading them doesn't wait. Away from the main thread: a phone's copy comes
    /// over the air, which held the whole notch for 1.5 to 23 s each time (12-25). `NSPasteboard`
    /// can't be asked there: it crashes when two threads use it. The C interface has an object of
    /// its own for each look. macOS keeps one line for each clipboard: asked meanwhile, on any
    /// thread, even the change count waits until the phone has answered.
    private static func look(at board: NSPasteboard.Name, making wanted: [NSPasteboard.PasteboardType]?) async -> Set<String> {
        _ = isSetUp
        looks += 1
        defer { looks -= 1 }
        return await withCheckedContinuation { done in
            looking.async { done.resume(returning: types(on: board, making: wanted)) }
        }
    }

    /// Before the app uses the clipboard for a moment (`ComposerSender.paste`): a copy just made is
    /// taken into the history first, and all of what's there made ready to be read, so that it can be
    /// put back. False for the phone's copy, which would have to be fetched for that.
    func lend() async -> Bool {
        await taking?.value
        if timer != nil { poll() }
        await taking?.value
        return await !Self.look(at: pasteboard.name, making: nil).contains(Self.fromPhone)
    }

    private nonisolated static func types(on name: NSPasteboard.Name, making wanted: [NSPasteboard.PasteboardType]?) -> Set<String> {
        var created: Pasteboard?
        var count = 0
        guard PasteboardCreate(name.rawValue as CFString, &created) == noErr, let board = created else { return [] }
        PasteboardSynchronize(board)
        guard PasteboardGetItemCount(board, &count) == noErr, count > 0 else { return [] }
        let items: [(id: PasteboardItemID, types: [String])] = (1...count).compactMap { index in
            var id: PasteboardItemID?
            var types: CFArray?
            guard PasteboardGetItemIdentifier(board, index, &id) == noErr, let id,
                  PasteboardCopyItemFlavors(board, id, &types) == noErr, let types = types as? [String] else { return nil }
            return (id, types)
        }
        let all = Set(items.flatMap(\.types))
        // Nor is a password asked for, or what an app passes to itself, except to be put back.
        guard !all.contains(fromPhone),
              wanted == nil || all.isDisjoint(with: ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]) else { return all }
        for item in items {
            for type in item.types {
                if let wanted {
                    guard wanted.contains(where: { $0.rawValue == type }) else { continue }
                } else {
                    // Those the system would make itself from another.
                    var flags = PasteboardFlavorFlags()
                    PasteboardGetItemFlavorFlags(board, item.id, type as CFString, &flags)
                    guard !flags.contains(.systemTranslated) else { continue }
                }
                var data: CFData?
                PasteboardCopyItemFlavorData(board, item.id, type as CFString, &data)
            }
        }
        return all
    }

    // MARK: - Taking it

    private func add(_ item: ClipboardItem) {
        items.insert(item, at: 0)
        if items.filter({ !$0.isPinned }).count > maxItems,
           let oldest = items.lastIndex(where: { !$0.isPinned }) {
            deleteImage(items[oldest])
            items.remove(at: oldest)
        }
    }

    /// Files first (Finder also puts their names on the pasteboard as text), then text.
    private func readItem() -> ClipboardItem? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let names = urls.map(\.lastPathComponent)
            let text = names.count == 1 ? names[0] : L("\(names[0]) 외 \(names.count - 1)개", "\(names[0]) and \(names.count - 1) more", "\(names[0]) 和另外 \(names.count - 1) 个")
            return ClipboardItem(text: text, copiedAt: Date(), kind: .files(urls))
        }
        guard let text = pasteboard.string(forType: .string), !words(of: text).isEmpty else { return nil }
        return ClipboardItem(text: text, copiedAt: Date())
    }

    /// U+FFFC stands where a picture is in copied text.
    private func words(of text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}")))
    }

    /// Text that is nothing but an address, and not a cell's: those come with a table or rich text.
    private func isAddress(_ item: ClipboardItem, types: [NSPasteboard.PasteboardType]) -> Bool {
        let words = words(of: item.text)
        return item.files == nil && !words.contains(where: \.isWhitespace) && URL(string: words)?.scheme != nil
            && !types.contains(.tabularText) && !types.contains(.rtf)
    }

    private struct CopiedImage: Sendable {
        let data: Data
        let type: NSPasteboard.PasteboardType
        let width: Int, height: Int
    }

    /// The picture on the pasteboard, its header read: what isn't one is left out here.
    private func readImage(_ type: NSPasteboard.PasteboardType) -> CopiedImage? {
        guard let data = pasteboard.data(forType: type), data.count <= maxImageBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CopiedImage(data: data, type: type, width: width, height: height)
    }

    private nonisolated static func imageItem(_ image: CopiedImage) -> ClipboardItem? {
        // A 96 pt thumbnail, so the row doesn't hold the full image in memory.
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 192,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(image.data as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let folder = imageFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(UUID().uuidString + (image.type == .png ? ".png" : ".tiff"))
        guard (try? image.data.write(to: file)) != nil else { return nil }
        let size = "\(image.width)×\(image.height)"
        return ClipboardItem(text: L("이미지 \(size)", "Image \(size)", "图片 \(size)"), copiedAt: Date(),
                             kind: .image(file: file, type: image.type,
                                          thumbnail: NSImage(cgImage: small, size: NSSize(width: Double(small.width) / 2, height: Double(small.height) / 2))))
    }

    private func deleteImage(_ item: ClipboardItem) {
        if let file = item.imageFile { try? FileManager.default.removeItem(at: file) }
    }

    // MARK: - Actions

    func copyToClipboard(_ item: ClipboardItem) {
        guard !DemoMode.isActive else { return }
        switch item.kind {
        case .text:
            pasteboard.clearContents()
            pasteboard.setString(item.text, forType: .string)
        case .files(let urls):
            pasteboard.clearContents()
            pasteboard.writeObjects(urls as [NSURL])
        case .image(let file, let type, _):
            guard let data = try? Data(contentsOf: file) else { return }
            pasteboard.clearContents()
            pasteboard.setData(data, forType: type)
        }
        ownWrite()
    }

    /// What's there now the app put there: `poll` doesn't take it for a copy.
    func ownWrite() {
        lastChangeCount = pasteboard.changeCount
    }

    func remove(_ item: ClipboardItem) {
        deleteImage(item)
        items.removeAll { $0.id == item.id }
    }

    func togglePin(_ item: ClipboardItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].isPinned.toggle()
    }

    /// Clears everything except pinned items.
    func clearUnpinned() {
        items.filter { !$0.isPinned }.forEach(deleteImage)
        items.removeAll { !$0.isPinned }
    }
}

// MARK: - Demo

extension ClipboardManager {
    /// `--demo`: made-up history; the real pasteboard is never read or written.
    func demoApply(_ items: [ClipboardItem]) {
        self.items = items
    }

    /// `--demo --demo-scene tools`: a made-up copy, added as a real one is (the list shows it under
    /// the pinned ones).
    func demoAdd(_ item: ClipboardItem) {
        items.insert(item, at: 0)
    }
}
