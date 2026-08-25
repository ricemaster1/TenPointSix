import Cocoa

// The pasteboard flavor set Finder's own file drags write, for drag-OUT. A bare NSURL only carries public.file-url;
// Finder windows accept that for copy but not move. Writing the Finder flavors makes the move land. (Set types only
// — the values are the URL string / path in the flavors Finder reads.)
func tpsPasteboardItem(for url: URL) -> NSPasteboardItem {
    let item = NSPasteboardItem()
    let abs = url.absoluteString
    item.setString(abs, forType: .fileURL)
    item.setString(abs, forType: .URL)
    item.setString(abs, forType: NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"))
    item.setString(abs, forType: NSPasteboard.PasteboardType("com.apple.finder.node"))   // Finder's own move flavor
    return item
}

// The item's icon for covers/ghosts. NSWorkspace.icon(forFile:) returns a blank gray generic glyph for PNGs on
// Sequoia (useless), and Finder's iconImageForNode: dies when Finder invalidates its cache on a cancelled drag. So
// draw the file itself: QuickLook-thumbnail of an image, else the workspace icon for apps/folders/docs. Renders a
// PNG as its thumbnail (SL-faithful), doesn't depend on Finder's cache, and isn't the broken NSWorkspace glyph.
func tpsFileIcon(for url: URL, size: CGFloat) -> NSImage {
    // images: the file content as its own thumbnail
    if let img = NSImage(contentsOfFile: url.path), !img.representations.isEmpty {
        let s = img.size
        if s.width > 0, s.height > 0 {
            let k = min(size / s.width, size / s.height)
            img.size = NSSize(width: s.width * k, height: s.height * k)
            return img
        }
    }
    let ic = NSWorkspace.shared.icon(forFile: url.path)
    ic.size = NSSize(width: size, height: size)
    return ic
}

// SL's drag ghost: the item's own icon (tpsFileIcon) with the name beside it, ~45% opaque over transparency — the
// see-through ghost, not AppKit's opaque thumbnail+filename chip.
func tpsDragGhost(url: URL, name: String, iconSize: CGFloat) -> NSImage {
    let iconA: CGFloat = 0.45, textA: CGFloat = 0.45
    let pad: CGFloat = 2, gap: CGFloat = 4
    let icon = tpsFileIcon(for: url, size: iconSize)
    let big = NSImage(size: NSSize(width: iconSize, height: iconSize))
    big.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    icon.draw(in: NSRect(x: 0, y: 0, width: iconSize, height: iconSize),
              from: NSRect(origin: .zero, size: icon.size), operation: .sourceOver, fraction: iconA)
    big.unlockFocus()
    let font = NSFont.systemFont(ofSize: 13)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(white: 0, alpha: textA)]
    let nameSize = (name as NSString).size(withAttributes: attrs)
    let w = iconSize + gap + nameSize.width + pad * 2, h = max(iconSize, nameSize.height) + pad * 2
    let out = NSImage(size: NSSize(width: w, height: h))
    out.lockFocus()
    big.draw(in: NSRect(x: pad, y: (h - iconSize) / 2, width: iconSize, height: iconSize),
             from: .zero, operation: .sourceOver, fraction: 1)
    (name as NSString).draw(at: NSPoint(x: pad + iconSize + gap, y: (h - nameSize.height) / 2), withAttributes: attrs)
    out.unlockFocus()
    return out
}

// The ⌘4 Cover Flow list's own drop engine. Finder's TDragAndDrop engine crashes the overlay (receiveDrop expects a
// real Finder drop view), so the copy/move is done synchronously here with FileManager: copy vs move by volume/⌥/⌘,
// "Replace?" prompts, and the drop sound. It never touches the drag session (no beginDrop, no TDragAndDrop, no async
// NSWorkspace.recycle), so it can't wedge the WindowServer; the WindowServer risk lives in drag-out, which is the
// bare AppKit drag. No undo: an earlier version's recycle-based undo both filled the Trash and wedged the session.

// Read the dragged file URLs off the pasteboard (all the URL-ish flavors Finder and other apps write).
func tpsDraggedURLs(_ info: NSDraggingInfo) -> [URL] {
    let pb = info.draggingPasteboard
    let classes = [NSURL.self]
    let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
    if let urls = pb.readObjects(forClasses: classes, options: opts) as? [URL], !urls.isEmpty {
        return urls.filter { $0.isFileURL }
    }
    if let filenames = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String], !filenames.isEmpty {
        return filenames.map { URL(fileURLWithPath: $0) }
    }
    return []
}

// Move when every source is on the target's volume and is user-writable; copy otherwise. ⌥ forces copy, ⌘ move.
func tpsDropIsMove(_ urls: [URL], into target: URL, modifiers: NSEvent.ModifierFlags) -> Bool {
    if modifiers.contains(.option) { return false }
    if modifiers.contains(.command) { return true }
    let tvol = (try? target.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject
    for u in urls {
        let uv = (try? u.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject
        let writable = (try? u.resourceValues(forKeys: [.isWritableKey]).isWritable) ?? false
        if uv == nil || tvol == nil || uv != tvol || !writable { return false }
    }
    return !urls.isEmpty
}

// A destination name that doesn't collide: "name 2", "name 3", … keeping the extension.
func tpsUniqueURL(for source: URL, in dir: URL) -> URL {
    let base = source.deletingPathExtension().lastPathComponent
    let ext = source.pathExtension
    if !FileManager.default.fileExists(atPath: dir.appendingPathComponent(source.lastPathComponent).path) {
        return dir.appendingPathComponent(source.lastPathComponent)
    }
    for n in 2...999 {
        let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
        let cand = dir.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: cand.path) { return cand }
    }
    return dir.appendingPathComponent(source.lastPathComponent)
}

enum TPSDropChoice { case replace, keepBoth, skip, cancel }

// Modal "Replace?" for one collision; Keep Both / Skip apply to the rest without re-prompting.
func tpsPromptReplace(_ name: String) -> TPSDropChoice {
    let a = NSAlert()
    a.messageText = "“\(name)” already exists in this location."
    a.informativeText = "Do you want to replace it with the one you’re moving?"
    a.alertStyle = .warning
    a.addButton(withTitle: "Replace")
    a.addButton(withTitle: "Keep Both")
    a.addButton(withTitle: "Skip")
    a.addButton(withTitle: "Stop")
    switch a.runModal() {
    case .alertFirstButtonReturn: return .replace
    case .alertSecondButtonReturn: return .keepBoth
    case .alertThirdButtonReturn: return .skip
    default: return .cancel
    }
}

// Perform the copy/move of `urls` into `targetDir`, prompting on collisions. Move is a real FileManager.moveItem
// (synchronous, never touches the Trash). Returns the URLs now in the folder.
func tpsPerformDrop(_ urls: [URL], into targetDir: URL, move: Bool) -> [URL] {
    let fm = FileManager.default
    var placed: [URL] = []
    var bulk: TPSDropChoice? = nil
    for src in urls {
        let dest = targetDir.appendingPathComponent(src.lastPathComponent)
        var final = dest
        if fm.fileExists(atPath: dest.path) {
            let choice = bulk ?? tpsPromptReplace(src.lastPathComponent)
            switch choice {
            case .replace: break
            case .keepBoth: bulk = .keepBoth; final = tpsUniqueURL(for: src, in: targetDir)
            case .skip: bulk = .skip; continue
            case .cancel: return placed
            }
        }
        do {
            if final == dest, fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            if move { try fm.moveItem(at: src, to: final) } else { try fm.copyItem(at: src, to: final) }
            placed.append(final)
        } catch {
            // a single failed item doesn't stop the rest
        }
    }
    return placed
}
