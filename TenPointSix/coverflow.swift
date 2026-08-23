import Cocoa
import QuartzCore

// Self-contained SL Cover Flow: carousel + filename label + scrubber + list, lifted/extended from the
// standalone deliverable. NO CoverFlowFinder deps. imagekit.m mounts TPSCarousel over Finder's gallery
// and pushes [TPSItem] (icon + name + metadata) + selection; this file renders + handles interaction.

private func tpsLog(_ s: String) {
    guard let d = "\(Int(Date().timeIntervalSince1970)) \(s)\n".data(using: .utf8) else { return }
    let p = "/tmp/tenpointsix-debug.log"
    if let fh = FileHandle(forWritingAtPath: p) { fh.seekToEndOfFile(); fh.write(d); try? fh.close() }
    else { try? d.write(to: URL(fileURLWithPath: p)) }
}

// ── item model (built by imagekit.m from the folder's file URLs; drives both carousel and list) ──
@objc public final class TPSItem: NSObject {
    @objc public let icon: NSImage
    @objc public let name: String
    @objc public let modified: String
    @objc public let size: String
    @objc public let kind: String
    @objc public init(icon: NSImage, name: String, modified: String, size: String, kind: String) {
        self.icon = icon; self.name = name; self.modified = modified; self.size = size; self.kind = kind
    }
}

// ─── CoverFlowGeometry (verbatim; tuned for SL) ───
enum CoverFlowGeometry {
    static let perspective: CGFloat = -1.0 / 1000.0
    static let sideAngle: CGFloat = 60
    static let sideScale: CGFloat = 0.75
    static let centreZOffset: CGFloat = 50
    static let spacingRatio: CGFloat = 0.22
    static let sideOffsetRatio: CGFloat = 0.62
    static let coverHeightFraction: CGFloat = 0.56
    static let downwardTilt: CGFloat = 0.0

    static func baseCoverSize(viewSize: CGSize) -> CGFloat {
        min(viewSize.height * coverHeightFraction, viewSize.width * 0.24, 340)
    }

    struct Placement { let position: CGPoint; let transform: CATransform3D; let zPosition: CGFloat }

    static func placement(offsetFromCentre diff: Int, viewSize: CGSize, baseCoverSize: CGFloat) -> Placement {
        let centreX = viewSize.width / 2, centreY = viewSize.height / 2
        let spacing = baseCoverSize * spacingRatio, sideOffset = baseCoverSize * sideOffsetRatio
        let xPosition: CGFloat; let angle: CGFloat
        if diff == 0 { xPosition = centreX; angle = 0 }
        else if diff < 0 { xPosition = centreX - sideOffset + CGFloat(diff + 1) * spacing; angle = sideAngle }
        else { xPosition = centreX + sideOffset + CGFloat(diff - 1) * spacing; angle = -sideAngle }
        let scale: CGFloat = diff == 0 ? 1.0 : sideScale
        var t = CATransform3DIdentity
        t.m34 = perspective
        t = CATransform3DTranslate(t, 0, 0, diff == 0 ? centreZOffset : 0)
        t = CATransform3DRotate(t, angle * .pi / 180, 0, 1, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        return Placement(position: CGPoint(x: xPosition, y: centreY + baseCoverSize * 0.10), transform: t,
                         zPosition: CGFloat(1000 - abs(diff) * 10))
    }
}

final class TPSCoverFlowView: NSView {
    var images: [NSImage] = [] { didSet { rebuild() } }
    var names: [String] = []
    var selectedIndex = 0 { didSet { if oldValue != selectedIndex { positionAll() } } }
    private var bg: CAGradientLayer?
    private var covers: [CALayer] = []
    private var nameLayer: CATextLayer?
    private var builtW: CGFloat = -1, builtH: CGFloat = -1   // size the covers were last built at

    override init(frame: NSRect) { super.init(frame: frame); setup() }
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        let g = CAGradientLayer()
        g.frame = bounds
        g.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        g.colors = [NSColor(white: 0.10, alpha: 1).cgColor, NSColor.black.cgColor]   // SL near-black
        g.startPoint = CGPoint(x: 0.5, y: 1); g.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(g); bg = g
        let nl = CATextLayer()
        nl.alignmentMode = .center
        nl.foregroundColor = NSColor.white.cgColor
        nl.fontSize = 13
        nl.truncationMode = .middle
        nl.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        nl.zPosition = 2000
        layer?.addSublayer(nl); nameLayer = nl
    }

    override func layout() {
        super.layout(); bg?.frame = bounds
        // The flow starts at zero size and gets its real frame only when the container lays out — so the
        // covers (built from `images didSet`) are size-0 and invisible until we rebuild at the real size.
        if abs(bounds.width - builtW) > 0.5 || abs(bounds.height - builtH) > 0.5 {
            builtW = bounds.width; builtH = bounds.height
            rebuild()                       // recreate covers at the current size (also runs positionAll)
        } else {
            positionAll()
        }
    }

    private func rebuild() {
        covers.forEach { $0.removeFromSuperlayer() }; covers.removeAll()
        let base = CoverFlowGeometry.baseCoverSize(viewSize: bounds.size)
        for img in images { let c = makeCover(img, side: base); covers.append(c); layer?.addSublayer(c) }
        if selectedIndex >= images.count { selectedIndex = max(0, images.count - 1) }
        positionAll()
    }

    private func makeCover(_ img: NSImage, side: CGFloat) -> CALayer {
        let w = side, h = side
        let container = CALayer()
        container.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        container.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let imageLayer = CALayer()
        imageLayer.frame = CGRect(x: 0, y: 0, width: w, height: h)
        imageLayer.contents = cg
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.masksToBounds = true
        container.addSublayer(imageLayer)
        let reflH = h * 0.4
        let reflContainer = CALayer()
        reflContainer.frame = CGRect(x: 0, y: -reflH - 4, width: w, height: reflH)
        reflContainer.masksToBounds = true
        let reflImage = CALayer()
        reflImage.frame = CGRect(x: 0, y: reflH - h, width: w, height: h)
        reflImage.masksToBounds = true
        reflImage.transform = CATransform3DMakeScale(1, -1, 1)
        reflImage.contents = cg
        reflImage.contentsGravity = .resizeAspect
        reflContainer.addSublayer(reflImage)
        let mask = CAGradientLayer()
        mask.frame = reflContainer.bounds
        mask.colors = [NSColor.white.withAlphaComponent(0.25).cgColor, NSColor.clear.cgColor]
        mask.startPoint = CGPoint(x: 0.5, y: 1); mask.endPoint = CGPoint(x: 0.5, y: 0.2)
        reflContainer.mask = mask
        container.addSublayer(reflContainer)
        return container
    }

    private func positionAll() {
        let base = CoverFlowGeometry.baseCoverSize(viewSize: bounds.size)
        layer?.sublayerTransform = CoverFlowGeometry.downwardTilt == 0 ? CATransform3DIdentity : {
            var t = CATransform3DIdentity; t.m34 = CoverFlowGeometry.perspective
            return CATransform3DRotate(t, CoverFlowGeometry.downwardTilt * .pi / 180, 1, 0, 0)
        }()
        CATransaction.begin(); CATransaction.setDisableActions(false)
        for (i, cover) in covers.enumerated() {
            let p = CoverFlowGeometry.placement(offsetFromCentre: i - selectedIndex,
                                                viewSize: bounds.size, baseCoverSize: base)
            cover.position = p.position; cover.transform = p.transform; cover.zPosition = p.zPosition
        }
        // filename label centred just below the front cover (SL feel)
        if let nl = nameLayer {
            CATransaction.setDisableActions(true)
            nl.string = (selectedIndex >= 0 && selectedIndex < names.count) ? names[selectedIndex] : ""
            let cy = bounds.height / 2 + base * 0.10
            nl.frame = CGRect(x: 8, y: cy - base / 2 - 24, width: max(0, bounds.width - 16), height: 18)
        }
        CATransaction.commit()
    }

    // ── interaction ──
    var onSelect: ((Int) -> Void)?       // user moved the selection (scroll / click / arrow)
    var onActivate: ((Int) -> Void)?     // double-click / Return (open/enter — Stage 2c)
    private var scrollAccum: CGFloat = 0

    override var acceptsFirstResponder: Bool { true }

    private func step(_ delta: Int) {
        guard !images.isEmpty else { return }
        let next = max(0, min(selectedIndex + delta, images.count - 1))
        if next != selectedIndex { selectedIndex = next; onSelect?(next) }
    }

    override func scrollWheel(with e: NSEvent) {
        guard !images.isEmpty else { return }
        let d = abs(e.scrollingDeltaX) >= abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
        scrollAccum += d
        let threshold: CGFloat = e.hasPreciseScrollingDeltas ? 42 : 2
        while abs(scrollAccum) >= threshold {
            step(scrollAccum > 0 ? -1 : 1)
            scrollAccum += (scrollAccum > 0 ? -threshold : threshold)
        }
    }

    override func mouseDown(with e: NSEvent) {
        guard !covers.isEmpty else { return }
        let p = convert(e.locationInWindow, from: nil)
        var best = selectedIndex, bestDx = CGFloat.greatestFiniteMagnitude
        for (i, c) in covers.enumerated() { let dx = abs(c.position.x - p.x); if dx < bestDx { bestDx = dx; best = i } }
        if e.clickCount >= 2 { selectedIndex = best; onSelect?(best); onActivate?(best); return }
        if best != selectedIndex { selectedIndex = best; onSelect?(best) }
    }

    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 123: step(-1)
        case 124: step(1)
        case 36, 76: onActivate?(selectedIndex)
        default: super.keyDown(with: e)
        }
    }
}

// ─── SL scrubber (verbatim deliverable + drag) ───
final class TPSScrubberView: NSView {
    var value: CGFloat = 0.3
    let atlas = NSImage(contentsOfFile: "/System/Library/Frameworks/Quartz.framework/Frameworks/ImageKit.framework/Versions/A/Resources/ik_hud_scroller.tif")
    override var isOpaque: Bool { false }
    lazy var arrowL: NSImage? = maskedArrow(CGRect(x: 5, y: 3, width: 11, height: 10))
    lazy var arrowR: NSImage? = maskedArrow(CGRect(x: 34, y: 3, width: 11, height: 10))

    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.backgroundColor = .clear }
    required init?(coder: NSCoder) { fatalError() }

    // ── interaction: ◀/▶ caps step one item; drag the track to scrub ──
    var onScrub: ((CGFloat) -> Void)?
    var onStep: ((Int) -> Void)?
    private func valueForX(_ x: CGFloat) -> CGFloat {
        let capW: CGFloat = 24, margin: CGFloat = 8, knobW: CGFloat = 42
        let gutL = margin + capW, gutR = bounds.width - margin - capW
        let travel = (gutR - gutL) - knobW
        guard travel > 0 else { return 0 }
        return max(0, min(1, (x - gutL - knobW / 2) / travel))
    }
    private func scrubTo(_ e: NSEvent) {
        value = valueForX(convert(e.locationInWindow, from: nil).x); needsDisplay = true; onScrub?(value)
    }
    override func mouseDown(with e: NSEvent) {
        let x = convert(e.locationInWindow, from: nil).x
        let capW: CGFloat = 24, margin: CGFloat = 8
        if x <= margin + capW { onStep?(-1); return }                 // left cap -> previous item
        if x >= bounds.width - margin - capW { onStep?(1); return }    // right cap -> next item
        scrubTo(e)
    }
    override func mouseDragged(with e: NSEvent) { scrubTo(e) }

    func maskedArrow(_ crop: CGRect) -> NSImage? {
        guard let cg = atlas?.cgImage(forProposedRect: nil, context: nil, hints: nil)?.cropping(to: crop) else { return nil }
        let w = cg.width, h = cg.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        for i in 0..<(w * h) {
            let lum = (Int(p[i*4]) + Int(p[i*4+1]) + Int(p[i*4+2])) / 3
            let t = max(0, lum - 55)
            let a = min(255, t * 3)
            let c = UInt8(235 * a / 255)
            p[i*4] = c; p[i*4+1] = c; p[i*4+2] = c; p[i*4+3] = UInt8(a)
        }
        return ctx.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: w, height: h)) }
    }

    override func draw(_ dirty: NSRect) {
        NSGraphicsContext.current?.imageInterpolation = .high
        let sh: CGFloat = 18, capW: CGFloat = 24, margin: CGFloat = 8
        let sy = bounds.height - sh - 10, sx = margin, ex = bounds.width - margin
        let gutL = sx + capW, gutR = ex - capW
        let body = NSGradient(colors: [NSColor(white: 0.19, alpha: 1), NSColor(white: 0.10, alpha: 1), NSColor(white: 0.08, alpha: 1)],
                              atLocations: [0, 0.5, 1], colorSpace: .deviceGray)!
        let frame = NSRect(x: sx, y: sy, width: ex - sx, height: sh)
        let fpath = NSBezierPath(roundedRect: frame, xRadius: sh / 2, yRadius: sh / 2)
        let gutPath = NSBezierPath(roundedRect: NSRect(x: gutL, y: sy, width: gutR - gutL, height: sh), xRadius: sh / 2, yRadius: sh / 2)
        func reflection(_ area: NSRect, _ shape: NSBezierPath, _ a: CGFloat = 0.5) {
            NSGraphicsContext.saveGraphicsState(); shape.addClip()
            let h = area.height * 0.42
            let band = NSRect(x: area.minX, y: area.maxY - h, width: area.width, height: h)
            NSGradient(starting: NSColor(white: 0.38, alpha: a), ending: NSColor(white: 0.38, alpha: 0.0))!.draw(in: band, angle: -90)
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.saveGraphicsState(); fpath.addClip(); body.draw(in: frame, angle: -90); NSGraphicsContext.restoreGraphicsState()
        reflection(frame, fpath)
        NSGraphicsContext.saveGraphicsState(); fpath.addClip(); NSColor(white: 0.30, alpha: 1).setFill(); gutPath.fill(); NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0.82, alpha: 0.95).setStroke(); fpath.lineWidth = 1.5; fpath.stroke()
        NSGraphicsContext.saveGraphicsState(); fpath.addClip(); NSColor(white: 0.82, alpha: 0.9).setStroke(); gutPath.lineWidth = 1.5; gutPath.stroke(); NSGraphicsContext.restoreGraphicsState()
        let ay = sy + sh / 2
        arrowL?.draw(in: NSRect(x: sx + capW/2 - 6, y: ay - 6, width: 12, height: 12))
        arrowR?.draw(in: NSRect(x: ex - capW/2 - 6, y: ay - 6, width: 12, height: 12))
        let knobW: CGFloat = 42, travel = (gutR - gutL) - knobW
        let kx = gutL + value * travel
        let kr = NSRect(x: kx, y: sy, width: knobW, height: sh)
        let kpath = NSBezierPath(roundedRect: kr, xRadius: sh / 2, yRadius: sh / 2)
        NSGraphicsContext.saveGraphicsState(); kpath.addClip(); NSColor.black.setFill(); kr.fill(); body.draw(in: kr, angle: -90); NSGraphicsContext.restoreGraphicsState()
        reflection(kr, kpath)
        NSColor(white: 0.92, alpha: 1).setStroke(); kpath.lineWidth = 1.5; kpath.stroke()
    }
}

// ─── SL-style list below the flow (Name · Date Modified · Size · Kind) ───
final class TPSListView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var items: [TPSItem] = [] { didSet { table.reloadData() } }
    var onSelect: ((Int) -> Void)?
    var onActivate: ((Int) -> Void)?
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var suppress = false

    override init(frame: NSRect) { super.init(frame: frame); build() }
    required init?(coder: NSCoder) { fatalError() }

    // The scroll view's content height must track numberOfRows*rowHeight; after a pane RESIZE the range
    // could go stale and clamp scrolling (the "stops at Pictures" bug). Keep it filling + recompute.
    override func layout() {
        super.layout()
        scroll.frame = bounds
        table.noteNumberOfRowsChanged()   // force documentView height = content, so the scroller reaches all rows
        tpsLog("listLayout bounds=\(Int(bounds.width))x\(Int(bounds.height)) clipH=\(Int(scroll.contentView.bounds.height)) tableH=\(Int(table.frame.height)) rows=\(table.numberOfRows) rowH=\(Int(table.rowHeight))")
    }

    private func col(_ id: String, _ title: String, _ w: CGFloat) -> NSTableColumn {
        let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        c.title = title; c.width = w; c.minWidth = 40
        return c
    }

    private func build() {
        scroll.frame = bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false          // always show the scroller so it's clearly scrollable
        scroll.scrollerStyle = .legacy             // classic (space-taking) scroller, SL-style
        scroll.drawsBackground = true
        scroll.borderType = .noBorder
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 18
        table.gridStyleMask = []
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.addTableColumn(col("name", "Name", 260))
        table.addTableColumn(col("mod", "Date Modified", 170))
        table.addTableColumn(col("size", "Size", 80))
        table.addTableColumn(col("kind", "Kind", 120))
        scroll.documentView = table
        addSubview(scroll)
    }

    func numberOfRows(in _: NSTableView) -> Int { items.count }

    func tableView(_ tv: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column = column, row < items.count else { return nil }
        let item = items[row]
        let isName = column.identifier.rawValue == "name"
        let cell = (tv.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView) ?? {
            let c = NSTableCellView(); c.identifier = column.identifier
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingTail; tf.font = NSFont.systemFont(ofSize: 11)
            tf.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(tf); c.textField = tf
            if isName {
                let iv = NSImageView(); iv.translatesAutoresizingMaskIntoConstraints = false
                c.addSubview(iv); c.imageView = iv
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                    iv.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 15), iv.heightAnchor.constraint(equalToConstant: 15),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 4),
                    tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                    tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                ])
            } else {
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 4),
                    tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                    tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                ])
            }
            return c
        }()
        switch column.identifier.rawValue {
        case "name": cell.textField?.stringValue = item.name; cell.imageView?.image = item.icon
        case "mod":  cell.textField?.stringValue = item.modified
        case "size": cell.textField?.stringValue = item.size
        case "kind": cell.textField?.stringValue = item.kind
        default: break
        }
        return cell
    }

    func tableViewSelectionDidChange(_ note: Notification) {
        if suppress { return }
        let r = table.selectedRow
        if r >= 0 { onSelect?(r) }
    }

    @objc private func doubleClicked() {
        let r = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        if r >= 0 { onActivate?(r) }
    }

    func selectRow(_ i: Int) {
        guard i >= 0, i < items.count else { return }
        suppress = true
        table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        table.scrollRowToVisible(i)
        suppress = false
    }
}

// ─── Container: carousel (top) + scrubber + list (bottom), three-way synced ───
final class TPSContainer: NSView {
    let flow = TPSCoverFlowView(frame: .zero)
    let scrubber = TPSScrubberView(frame: .zero)
    let list = TPSListView(frame: .zero)
    var onActivate: ((Int) -> Void)?
    var onUserSelect: ((Int) -> Void)?   // user moved the selection -> imagekit.m writes it back to Finder
    var topInset: CGFloat = 0            // Finder content insets: toolbar (top) + path/status bars (bottom)
    var bottomInset: CGFloat = 0
    private enum Src { case flow, list, scrubber, ext }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor
        addSubview(flow); addSubview(list); addSubview(scrubber)
        flow.onSelect = { [weak self] i in self?.sync(from: .flow, i) }
        list.onSelect = { [weak self] i in self?.sync(from: .list, i) }
        scrubber.onScrub = { [weak self] v in
            guard let s = self else { return }
            let n = s.flow.images.count
            s.sync(from: .scrubber, n > 1 ? Int((v * CGFloat(n - 1)).rounded()) : 0)
        }
        scrubber.onStep = { [weak self] d in guard let s = self else { return }; s.sync(from: .scrubber, s.flow.selectedIndex + d) }
        flow.onActivate = { [weak self] i in self?.onActivate?(i) }
        list.onActivate = { [weak self] i in self?.onActivate?(i) }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func sync(from src: Src, _ i: Int) {
        let n = flow.images.count
        guard n > 0 else { return }
        let idx = max(0, min(i, n - 1))
        if src != .flow { flow.selectedIndex = idx }      // flow didSet repositions (no onSelect re-fire)
        if src != .list { list.selectRow(idx) }           // suppress flag prevents onSelect re-fire
        scrubber.value = n > 1 ? CGFloat(idx) / CGFloat(n - 1) : 0; scrubber.needsDisplay = true
        if src != .ext { onUserSelect?(idx) }             // user-driven -> push to Finder (not on Finder-driven)
    }

    func selectExternally(_ i: Int) { sync(from: .ext, i) }   // Finder-driven selection -> update all three

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let scrubberH: CGFloat = 40
        let bottom = max(0, bottomInset), top = max(0, topInset)   // keep clear of Finder's path/status bars + toolbar
        let usableH = max(120, h - top - bottom)
        let listH = max(70, (usableH - scrubberH) * 0.52)
        let flowH = max(0, usableH - scrubberH - listH)
        list.frame = NSRect(x: 0, y: bottom, width: w, height: listH)                    // bottom = above the path/status bars
        scrubber.frame = NSRect(x: 0, y: bottom + listH, width: w, height: scrubberH)
        flow.frame = NSRect(x: 0, y: bottom + listH + scrubberH, width: w, height: flowH) // top = below the toolbar
        tpsLog("containerLayout bounds=\(Int(w))x\(Int(h)) insets(t=\(Int(top)) b=\(Int(bottom))) list=\(NSStringFromRect(list.frame))")
    }
}

// ─── Obj-C entry the Finder hook (imagekit.m) calls. STATELESS: Finder's gallery VC drives it. ───
@objc public final class TPSCarousel: NSObject {
    @objc public static func makeView() -> NSView {
        return TPSContainer(frame: NSRect(x: 0, y: 0, width: 640, height: 520))
    }
    private static func c(_ v: NSView) -> TPSContainer? { v as? TPSContainer }

    @objc public static func update(_ container: NSView, items: [TPSItem]) {
        guard let t = c(container) else { return }
        t.flow.images = items.map { $0.icon }
        t.flow.names = items.map { $0.name }
        t.list.items = items
        tpsLog("TPSCarousel.update: \(items.count) items")
    }
    @objc public static func imageCount(_ container: NSView) -> Int { c(container)?.flow.images.count ?? 0 }
    // Finder's content insets (toolbar top, path/status bars bottom) so our layout stays inside the visible pane.
    @objc public static func setContentInsetsTop(_ top: CGFloat, bottom: CGFloat, container: NSView) {
        guard let t = c(container), (t.topInset != top || t.bottomInset != bottom) else { return }
        t.topInset = top; t.bottomInset = bottom; t.needsLayout = true
    }
    @objc public static func setSelected(_ container: NSView, index: Int) { c(container)?.selectExternally(index) }

    // Stage 2c: imagekit.m sets this to open a file / navigate into a folder by index.
    @objc public static func setActivateHandler(_ container: NSView, handler: @escaping @convention(block) (Int) -> Void) {
        c(container)?.onActivate = { handler($0) }
    }
    // User moved the selection -> imagekit.m writes it back to Finder (so the path bar / info panel follow).
    @objc public static func setSelectionHandler(_ container: NSView, handler: @escaping @convention(block) (Int) -> Void) {
        c(container)?.onUserSelect = { handler($0) }
    }
}
