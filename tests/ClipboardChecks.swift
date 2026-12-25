import AppKit

/// What a copy becomes in 剪贴板历史, with the app's own code on a pasteboard of its own.
@main
struct ClipboardChecks {
    @MainActor static func main() async throws {
        defer { try? FileManager.default.removeItem(at: ClipboardManager.imageFolder) }
        let manager = ClipboardManager.shared, board = manager.pasteboard
        manager.start()
        defer { manager.stop(); board.releaseGlobally() }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 120, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!

        /// The newest row after one copy with this text and, with `picture`, this image.
        func copy(_ text: String?, picture: Bool) async throws -> ClipboardItem? {
            board.clearContents()
            if let text { board.setString(text, forType: .string) }
            if picture { board.setData(png, forType: .png) }
            manager.poll()
            await manager.taking?.value
            return manager.items.first
        }
        let cells = try await copy("甲\t乙\n1\t2", picture: true)
        precondition(cells?.imageFile == nil && cells?.text == "甲\t乙\n1\t2", "Cells copied with a picture of them are their text")
        for beside in [nil, "https://example.com/a%20b.png", "\u{FFFC}"] {
            let picture = try await copy(beside, picture: true)
            guard let file = picture?.imageFile else { preconditionFailure("A picture stays one beside \(beside ?? "nothing")") }
            precondition(picture?.text.contains("400×120") == true && picture?.thumbnail?.size == NSSize(width: 96, height: 29))
            let kept = try Data(contentsOf: file)
            precondition(kept == png, "It is kept as it was copied")
        }
        // One cell with a link in it, as a spreadsheet copies it: a table of one beside the picture.
        board.clearContents()
        board.setString("https://example.com/apply", forType: .string)
        board.setString("https://example.com/apply", forType: .tabularText)
        board.setData(png, forType: .png)
        manager.poll()
        await manager.taking?.value
        precondition(manager.items.first?.text == "https://example.com/apply" && manager.items.first?.imageFile == nil,
                     "A cell with a link in it is its text")
        let link = try await copy("https://example.com", picture: false)
        precondition(link?.text == "https://example.com" && link?.imageFile == nil)
        let count = manager.items.count
        var said = 0
        let saying = manager.copied.sink { said += 1 }
        defer { saying.cancel() }
        _ = try await copy("https://example.com", picture: false)
        precondition(manager.items.count == count && said == 1, "The same text again is said, and no new row")

        /// Offers a text, and notes whether it was ever asked for.
        final class Phone: NSObject, NSPasteboardItemDataProvider {
            var wasAsked = false
            func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
                wasAsked = true
                item.setString("from the phone", forType: type)
            }
        }
        let phone = Phone(), item = NSPasteboardItem()
        item.setDataProvider(phone, forTypes: [.string])
        item.setData(Data(), forType: .init("com.apple.is-remote-clipboard"))
        board.clearContents()
        board.writeObjects([item])
        manager.poll()
        await manager.taking?.value
        precondition(manager.items.count == count && said == 2 && !phone.wasAsked, "A phone's copy is said, and not fetched")
        let canPutBack = await manager.lend()
        precondition(!canPutBack && !phone.wasAsked, "Nor is it to be put back")

        // An answer pasted into Claude: a copy made just before it is kept, the app's own two writes are not.
        board.clearContents()
        board.setString("just copied", forType: .string)
        let canPutThatBack = await manager.lend()
        precondition(canPutThatBack && manager.items.first?.text == "just copied" && said == 3)
        for own in ["the answer", "just copied"] {
            board.clearContents()
            board.setString(own, forType: .string)
            manager.ownWrite()
            manager.poll()
            await manager.taking?.value
        }
        precondition(manager.items.count == count + 1 && said == 3, "The app's own writes are no copies")
        manager.stop()
        let left = try FileManager.default.contentsOfDirectory(atPath: ClipboardManager.imageFolder.path)
        precondition(manager.items.isEmpty && left.isEmpty, "Turned off, nothing of it stays")
        print("PASS: a copied table stays text, a copied picture stays a picture, and both go when the history is off")
    }
}
