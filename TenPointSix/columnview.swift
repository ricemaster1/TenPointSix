import Cocoa
import QuickLookThumbnailing
import ImageIO

// SL's column-view preview pane, laid over Finder's TColumnPreviewController: "▼ Preview:", the item fitted to the
// column, a gray-bold / black Lucida Grande 11 info grid, "More info…". Geometry measured off the SL VM.
final class TPSColumnPreview: NSView {
    override var isFlipped: Bool { true }
    var onMoreInfo: (() -> Void)?
    @objc private(set) var url: URL?
    @objc private(set) var image: NSImage?
    private var rows: [(String, String)] = []
    private var expanded = true
    @objc private(set) var reveal: CGFloat = 1        // the image section, 0 folded … 1 open (animated)
    private var revealFrom: CGFloat = 1, revealStart: Date?, revealTimer: Timer?
    private static let revealTime = 0.25
    private var pressed: String?                 // "triangle" / "button" while tracking
    private static let label = NSFont(name: "LucidaGrande-Bold", size: 11) ?? .boldSystemFont(ofSize: 11)
    private static let value = NSFont(name: "LucidaGrande", size: 11) ?? .systemFont(ofSize: 11)
    private static let gray = NSColor(srgbRed: 0x5e / 255.0, green: 0x5e / 255.0, blue: 0x5f / 255.0, alpha: 1)
    private static let labelRight: CGFloat = 79, valueLeft: CGFloat = 84, pitch: CGFloat = 16, imageTop: CGFloat = 25

    var contentHeight: CGFloat { url == nil ? 0 : buttonRect.maxY + 13 }
    func fitDocument() {                         // as the preview column's document: its width, at least its visible height
        guard let clip = superview as? NSClipView else { return }
        let visible = clip.bounds.height - clip.contentInsets.top - clip.contentInsets.bottom
        let f = NSRect(x: 0, y: 0, width: clip.bounds.width, height: max(visible, contentHeight))
        if frame != f { frame = f }
    }
    override func resize(withOldSuperviewSize oldSize: NSSize) { fitDocument() }
    // Finder puts its own preview view back into the column whenever it updates (a selection, a node change, a thumbnail
    // arriving): hidden again before every paint, so it never shows - that flash was the pane "blinking"
    override func viewWillDraw() { Self.hideFindersPreview(enclosingScrollView); super.viewWillDraw() }
    static func hideFindersPreview(_ column: NSScrollView?) {
        guard let column else { return }
        for v in column.subviews where v !== column.contentView && !(v is NSScroller) && !(v is NSVisualEffectView) && !v.isHidden {
            if !NSStringFromClass(type(of: v)).contains("Background") { v.isHidden = true }
        }
    }

    func show(_ u: URL?) {
        guard u != url else { fitDocument(); return }
        // the item's own icon at once (SL's art, through IconServices) - blanking the pane until Quick Look's
        // thumbnail landed is what made it blink on every selection
        let local = u.map(Self.isLocal) ?? true
        url = u; image = u.flatMap { tpsWorkspaceIcon($0) }; rows = u.map { Self.info($0, opening: local) } ?? []
        fitDocument(); needsDisplay = true
        guard let u else { return }
        if !local {                              // a share: the rows that open the file are round trips, so they come off the main thread
            DispatchQueue.global(qos: .userInitiated).async {
                let all = Self.info(u, opening: true)
                DispatchQueue.main.async { [weak self] in
                    guard let s = self, s.url == u else { return }
                    s.rows = all; s.fitDocument(); s.needsDisplay = true
                }
            }
        }
        let side = max(64, bounds.width - 20)
        let req = QLThumbnailGenerator.Request(fileAt: u, size: CGSize(width: side, height: side * 2), scale: window?.backingScaleFactor ?? 2,
                                               representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            let img = rep?.nsImage ?? tpsImageThumb(u, size: 512)    // that one decodes the whole file: off the main thread too
            DispatchQueue.main.async { [weak self] in
                guard let s = self, s.url == u else { return }
                s.image = img ?? tpsWorkspaceIcon(u)
                s.fitDocument(); s.needsDisplay = true
            }
        }
    }

    static func isLocal(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true }
    static func info(_ u: URL, opening: Bool = true) -> [(String, String)] {   // opening: Last opened and Dimensions too (they open the file)
        let keys: Set<URLResourceKey> = [.localizedTypeDescriptionKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .creationDateKey,
                                         .contentModificationDateKey]
        let rv = try? u.resourceValues(forKeys: keys)
        let day = DateFormatter(), time = DateFormatter()                 // SL: "7/27/09 10:18 PM" - 2-digit year, no comma
        day.setLocalizedDateFormatFromTemplate("yyMd"); time.setLocalizedDateFormatFromTemplate("jmm")
        time.amSymbol = time.amSymbol.uppercased(); time.pmSymbol = time.pmSymbol.uppercased()   // SL: AM/PM in capitals
        let date = { (d: Date) in (day.string(from: d) + " " + time.string(from: d)).replacingOccurrences(of: "\u{202F}", with: " ") }   // Lucida has no narrow nbsp
        var r: [(String, String)] = [("Name", u.lastPathComponent)]
        if let k = rv?.localizedTypeDescription { r.append(("Kind", k)) }
        if let s = rv?.totalFileAllocatedSize ?? rv?.fileAllocatedSize { r.append(("Size", ByteCountFormatter.string(fromByteCount: Int64(s), countStyle: .file) + " on disk")) }
        if let d = rv?.creationDate { r.append(("Created", date(d))) }
        if let d = rv?.contentModificationDate { r.append(("Modified", date(d))) }
        guard opening else { return r }
        if let md = MDItemCreateWithURL(nil, u as CFURL), let d = MDItemCopyAttribute(md, kMDItemLastUsedDate) as? Date { r.append(("Last opened", date(d))) }
        if let src = CGImageSourceCreateWithURL(u as CFURL, nil), CGImageSourceGetCount(src) > 0,
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int {
            r.append(("Dimensions", "\(w) × \(h)"))
        }
        return r
    }

    // the layout, top to bottom: triangle + "Preview:", image, grid, button
    private var fullImageRect: NSRect? {
        guard let img = image, img.size.width > 0, img.size.height > 0 else { return nil }
        let s = min(1, (bounds.width - 20) / img.size.width), w = (img.size.width * s).rounded(), h = (img.size.height * s).rounded()
        return NSRect(x: ((bounds.width - w) / 2).rounded(.down), y: Self.imageTop, width: w, height: h)
    }
    private var imageRect: NSRect? {                 // the part showing: unrolled from the top as it opens
        guard let r = fullImageRect, reveal > 0 else { return nil }
        return NSRect(x: r.minX, y: r.minY, width: r.width, height: (r.height * reveal).rounded())
    }
    private var triangleRect: NSRect { NSRect(x: 9, y: 4, width: 13, height: 13) }
    private var headerRect: NSRect { NSRect(x: 0, y: 0, width: 80, height: 21) }
    private func valueHeight(_ s: String) -> CGFloat {
        let r = (s as NSString).boundingRect(with: NSSize(width: max(10, bounds.width - Self.valueLeft - 2), height: 1000),
                                             options: [.usesLineFragmentOrigin], attributes: [.font: Self.value])
        return max(Self.pitch, ceil(r.height) + 2)
    }
    private var gridTop: CGFloat { (fullImageRect.map { Self.imageTop + (($0.height + 10) * reveal).rounded() } ?? Self.imageTop) }
    @objc var moreInfoFrame: NSRect { buttonRect }
    private var buttonRect: NSRect {                 // the button's ink (SL: 90×18, centred, 10 pt under the grid)
        let bottom = rows.reduce(gridTop) { $0 + valueHeight($1.1) }
        return NSRect(x: ((bounds.width - 90) / 2).rounded(.down), y: bottom + 10, width: 90, height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        guard url != nil else { return }
        NSGraphicsContext.current?.imageInterpolation = .none
        let press = pressed == "triangle" ? "-pressed" : ""
        if reveal > 0, reveal < 1, let ctx = NSGraphicsContext.current?.cgContext,
           let cg = tpsArt("disclosure-close" + press)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let r = triangleRect                    // turning: SL's ▶ rotated clockwise with the reveal, landing on its ▼
            ctx.saveGState()
            ctx.translateBy(x: r.midX, y: r.midY); ctx.rotate(by: .pi / 2 * reveal)
            ctx.scaleBy(x: 1, y: -1)                // CG draws images y-up; this view is flipped
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: -r.width / 2, y: -r.height / 2, width: r.width, height: r.height))
            ctx.restoreGState()
        } else {
            tpsArt((reveal >= 1 ? "disclosure-open" : "disclosure-close") + press)?.draw(in: triangleRect, from: .zero, operation: .sourceOver,
                                                                                          fraction: 1, respectFlipped: true, hints: nil)
        }
        ("Preview:" as NSString).draw(at: NSPoint(x: 23, y: 4), withAttributes: [.font: Self.value, .foregroundColor: NSColor.black])
        NSGraphicsContext.current?.imageInterpolation = .high
        if let r = imageRect, let full = fullImageRect, let img = image {
            NSGraphicsContext.saveGraphicsState(); r.clip()
            img.draw(in: full, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        var y = gridTop
        let right = NSMutableParagraphStyle(); right.alignment = .right
        for (k, v) in rows {
            (k as NSString).draw(in: NSRect(x: 0, y: y, width: Self.labelRight, height: Self.pitch),
                                 withAttributes: [.font: Self.label, .foregroundColor: Self.gray, .paragraphStyle: right])
            (v as NSString).draw(with: NSRect(x: Self.valueLeft, y: y, width: max(10, bounds.width - Self.valueLeft - 2), height: 1000),
                                 options: [.usesLineFragmentOrigin], attributes: [.font: Self.value, .foregroundColor: NSColor.black])
            y += valueHeight(v)
        }
        let b = buttonRect, active = window?.isKeyWindow ?? false
        NSGraphicsContext.current?.imageInterpolation = .none
        if pressed == nil, active {                  // SL's own pixels (its buttons are procedural): 94×22, left 0..14 | 15 | 78..93
            NSDrawThreePartImage(b.insetBy(dx: -2, dy: -2), tpsArt("pushbutton-small-sl", CGRect(x: 0, y: 0, width: 15, height: 22)),
                                 tpsArt("pushbutton-small-sl", CGRect(x: 15, y: 0, width: 1, height: 22)),
                                 tpsArt("pushbutton-small-sl", CGRect(x: 78, y: 0, width: 16, height: 22)), false, .sourceOver, 1, true)
        } else {
            let art = pressed == "button" ? "pushbutton-small-pressed" : "pushbutton-small-inactive"
            NSDrawThreePartImage(NSRect(x: b.minX - 3, y: b.minY - 4, width: b.width + 6, height: 27),   // 44×27 [17 10 17], nominal inset (5, 7, 34, 17)
                                 tpsArt(art, CGRect(x: 0, y: 0, width: 17, height: 27)), tpsArt(art, CGRect(x: 17, y: 0, width: 10, height: 27)),
                                 tpsArt(art, CGRect(x: 27, y: 0, width: 17, height: 27)), false, .sourceOver, 1, true)
        }
        let t = "More info…" as NSString, ts = t.size(withAttributes: [.font: Self.value])
        t.draw(at: NSPoint(x: (b.midX - ts.width / 2).rounded(), y: b.minY + (b.height - ts.height) / 2), withAttributes: [.font: Self.value, .foregroundColor: NSColor.black])
    }

    // SL reveals the image section (and turns the triangle) instead of popping it
    @objc func toggleDisclosure() {
        expanded.toggle()
        revealFrom = reveal; revealStart = Date()
        revealTimer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] tm in
            guard let s = self, let start = s.revealStart else { tm.invalidate(); return }
            let p = min(1, Date().timeIntervalSince(start) / Self.revealTime), e = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
            let target: CGFloat = s.expanded ? 1 : 0
            s.reveal = s.revealFrom + (target - s.revealFrom) * CGFloat(e)
            if p >= 1 { s.reveal = target; s.revealStart = nil; tm.invalidate() }
            s.fitDocument(); s.needsDisplay = true
        }
        RunLoop.main.add(t, forMode: .common)
        revealTimer = t
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let hit = headerRect.contains(p) ? "triangle" : buttonRect.contains(p) ? "button" : nil
        guard let target = hit else { return super.mouseDown(with: e) }
        let zone = target == "triangle" ? headerRect : buttonRect
        pressed = target; needsDisplay = true
        while let ev = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let inside = zone.contains(convert(ev.locationInWindow, from: nil))
            if ev.type == .leftMouseUp {
                pressed = nil; needsDisplay = true
                if inside { if target == "triangle" { toggleDisclosure() } else { onMoreInfo?() } }
                return
            }
            if (pressed != nil) != inside { pressed = inside ? target : nil; needsDisplay = true }
        }
    }
}

extension TPSCarousel {
    // the preview column (column view only): SL's pane becomes the column's document - it scrolls at its own height
    // under SL's scroller - and Finder's preview view and anything floated over the column are put away
    @objc public static func columnPreview(_ column: NSScrollView, show url: URL?, moreInfo: @escaping @convention(block) () -> Void) {
        let pane = column.documentView as? TPSColumnPreview ?? TPSColumnPreview(frame: column.contentView.bounds)
        if column.documentView !== pane { column.documentView = pane }
        if !(column.verticalScroller is TPSLegacyScroller) { adoptBrowserColumnScroller(column) }
        TPSColumnPreview.hideFindersPreview(column)
        pane.onMoreInfo = { moreInfo() }
        pane.show(url)
        column.tile(); column.needsDisplay = true    // scroller + SL's corner laid out like the list columns' (columnview.m)
    }
    @objc public static func columnPreviewPane(_ column: NSScrollView) -> NSView? { column.documentView as? TPSColumnPreview }
    @objc public static func isColumnPreview(_ v: NSView?) -> Bool { v is TPSColumnPreview }
    // Finder's own preview view, out of sight the moment it lands (and on every layout): waiting for a draw let it flash
    @objc public static func hideFindersPreview(in column: NSScrollView) -> Bool {
        guard column.documentView is TPSColumnPreview else { return false }
        var hid = false
        for v in column.subviews where v !== column.contentView && !(v is NSScroller) && !(v is NSVisualEffectView) && !v.isHidden {
            if !NSStringFromClass(type(of: v)).contains("Background") { v.isHidden = true; hid = true }
        }
        return hid
    }
}
