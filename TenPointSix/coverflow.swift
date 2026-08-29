import Cocoa
import QuartzCore

// SL Cover Flow: carousel + filename label + scrubber + outline list. imagekit.m drives it.
private func tpsLog(_ s: String) {
    guard let d = "\(Int(Date().timeIntervalSince1970)) \(s)\n".data(using: .utf8) else { return }
    let p = "/tmp/tenpointsix-debug.log"
    if let fh = FileHandle(forWritingAtPath: p) { fh.seekToEndOfFile(); fh.write(d); try? fh.close() }
    else { try? d.write(to: URL(fileURLWithPath: p)) }
}

// display data for one file/folder (one list row ↔ one cover)
@objc public final class TPSItem: NSObject {
    @objc public let icon: NSImage
    @objc public let name: String
    @objc public let modified: String
    @objc public let size: String
    @objc public let kind: String
    @objc public let url: NSURL?
    @objc public let isDir: Bool
    @objc public init(icon: NSImage, name: String, modified: String, size: String, kind: String,
                      url: NSURL?, isDir: Bool) {
        self.icon = icon; self.name = name; self.modified = modified; self.size = size; self.kind = kind
        self.url = url; self.isDir = isDir
    }
}

// Dragging out is a plain file-URL drag: Finder's windows and the Desktop then move/copy natively. We don't offer
// .delete, so AppKit never routes it to the Trash (an earlier version recycled on .delete and Trashed Desktop drops).
final class TPSNode: NSObject {
    let item: TPSItem
    weak var parent: TPSNode?
    var children: [TPSNode]?          // nil = not loaded
    init(_ item: TPSItem, parent: TPSNode?) { self.item = item; self.parent = parent }
    var isFolder: Bool { item.isDir }
    var url: URL? { item.url as URL? }
}

enum CoverFlowGeometry {
    // fixed sizes (never read window pixels). Covers are bottom-anchored on floorFromBottom; list absorbs
    // vertical window growth; horizontal growth reveals more covers (truncation). Tunable aesthetics:
    static let coverSize: CGFloat = 100         // cover longer-edge, points
    static let flowPaneHeight: CGFloat = 215    // fixed carousel band (scrubber sits inside it, as in SL)
    static let floorFromBottom: CGFloat = 102   // floor line (cover↔reflection) up from the flow bottom

    // SL constants (binary-verified from sl-imagekit.x86_64)
    static let sideAngle: CGFloat = 60   // SL binary-verified: glRotatef(±60, 0,1,0) @0xc89f4
    private static let quad: CGFloat = 500
    private static let cellMargin: CGFloat = 90
    private static let firstSideWorld: CGFloat = 455   // center↔first-side gap (515 SL; pulled in to taste)
    private static let sideDepthWorld: CGFloat = 375
    private static let zScreen: CGFloat = 1.8897352
    private static let m34Coeff: CGFloat = 1.0583493
    private static let infoSpace: CGFloat = 103

    static var s: CGFloat { coverSize / quad }                                            // world→points scale
    static var cameraDZ: CGFloat { 250 * zScreen * (coverSize + infoSpace) / coverSize }   // eye distance (world units)
    static var depthShrink: CGFloat { cameraDZ / (cameraDZ + sideDepthWorld) }             // how much a side cover shrinks from its z push-back
    static var perspective: CGFloat { -m34Coeff / (coverSize + infoSpace) }                // CATransform3D.m34 (≡ SL's 55.8° fovy)
    static var sideDepth: CGFloat { -sideDepthWorld * s }                                  // side-cover z push-back (points)
    static var firstSideOffset: CGFloat { firstSideWorld * s * depthShrink }               // centre → first side cover gap (points)
    static var sideSpacing: CGFloat { cellMargin * s * depthShrink }                       // gap between successive side covers (points)

    struct Placement { let position: CGPoint; let transform: CATransform3D; let zPosition: CGFloat }

    // cover #diff's screen placement: centre flat; sides fanned ±60° about the base, pushed back in z, spaced uniformly.
    // `diff` is continuous (CGFloat) so the carousel glides smoothly between covers during the settling motion.
    // SL does NOT visibly rotate a cover into place — the previous/next cover just BLENDS into the straight one:
    // it stays at its side angle until it's essentially at centre, then is flat. So the fan angle is near-binary:
    // full 60° at the sides, snapping to flat only within a tiny centre zone (reads as a blend, not a rotation).
    static func placement(offsetFromCentre diff: CGFloat, viewSize: CGSize) -> Placement {
        let cx = viewSize.width / 2
        let x: CGFloat, angle: CGFloat, depth: CGFloat
        let d = abs(diff)
        // fan ramp: full 60° at the sides, flattening to 0 as a cover crosses the last ~0.35 of centre. With the
        // bezier's fast start, that final ~0.35 of approach takes ~0.1–0.2 s — so the incoming cover visibly
        // morphs into the straight one over that window instead of snapping instantly or unfolding slowly.
        let rotT = min(1, max(0, (d - 0.0) / 0.35))   // 0 at centre, full 60° by d=0.35
        if d < 0.001 { x = cx; angle = 0; depth = 0 }
        else if diff > 0 { x = cx + firstSideOffset + CGFloat(diff - 1) * sideSpacing; angle = -sideAngle * rotT; depth = sideDepth }
        else { x = cx - firstSideOffset - CGFloat(-diff - 1) * sideSpacing; angle = sideAngle * rotT; depth = sideDepth }
        var t = CATransform3DIdentity
        t.m34 = perspective
        t = CATransform3DTranslate(t, 0, 0, depth)
        t = CATransform3DRotate(t, angle * .pi / 180, 0, 1, 0)
        return Placement(position: CGPoint(x: x, y: floorFromBottom), transform: t, zPosition: CGFloat(1000 - abs(diff)))
    }

    // covers shown each side of centre at this width; extras are hidden (horizontal truncation, never scaling)
    static func visiblePerSide(width: CGFloat) -> Int {
        max(1, Int(floor((250 * width / coverSize - 425) / 90)))
    }
}

// the 3-D cover carousel: per-cover layers (icon + reflection + fog) over a near-black gradient, plus the filename label
final class TPSCoverFlowView: NSView, NSDraggingSource {
    var images: [NSImage] = [] { didSet { rebuild() } }
    var names: [String] = []
    var urls: [URL?] = []
    var selectedIndex = 0 { didSet { if oldValue != selectedIndex { driveToSelection() } } }
    private var displayIndex: CGFloat = 0
    private var bg: CAGradientLayer?
    private var covers: [CALayer] = []
    private var nameLayer: CATextLayer?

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

    override func layout() { super.layout(); bg?.frame = bounds; positionAll() }

    private func rebuild() {
        covers.forEach { $0.removeFromSuperlayer() }; covers.removeAll()
        let base = CoverFlowGeometry.coverSize
        for img in images { let c = makeCover(img, side: base); covers.append(c); layer?.addSublayer(c) }
        if selectedIndex >= images.count { selectedIndex = max(0, images.count - 1) }
        displayIndex = CGFloat(selectedIndex)   // snap on rebuild (no glide into a fresh folder)
        positionAll()
    }

    // Crop the icon's transparent margins so the content fills the cover edge-to-edge (SL items fill their
    // quad), letting the reflection touch the content's bottom instead of the padded square's bottom.
    private func trimToOpaque(_ img: NSImage) -> NSImage {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return img }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return img }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return img }
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where p[(y * w + x) * 4 + 3] > 12 {
            if x < minX { minX = x }; if x > maxX { maxX = x }; if y < minY { minY = y }; if y > maxY { maxY = y }
        } }
        guard maxX >= minX, maxY >= minY else { return img }
        let rowW = maxX - minX + 1
        var floorY = maxY, fy = maxY        // floor = lowest FULLY-OPAQUE row (α>220): skips soft icon drop-shadows, keeps opaque photo thumbnails
        while fy >= minY {
            var cnt = 0
            for x in minX...maxX where p[(fy * w + x) * 4 + 3] > 220 { cnt += 1 }
            if cnt * 10 >= rowW { floorY = fy; break }
            fy -= 1
        }
        let r = CGRect(x: minX, y: minY, width: rowW, height: floorY - minY + 1)
        guard let c = cg.cropping(to: r) else { return img }
        return NSImage(cgImage: c, size: NSSize(width: r.width, height: r.height))
    }

    // one cover: trimmed icon fit inside a square cell (uniform spacing), bottom-aligned on the floor, plus mirror + fog overlay
    private func makeCover(_ raw: NSImage, side: CGFloat) -> CALayer {
        let img = trimToOpaque(raw)
        let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let aspect = (cg.map { $0.height > 0 ? CGFloat($0.width) / CGFloat($0.height) : 1 }) ?? 1
        let iconW = side * min(aspect, 1), iconH = side * min(1 / aspect, 1)  // fit trimmed art within a SQUARE cell (SL pins the longer edge)
        let ox = (side - iconW) / 2
        let container = CALayer()
        container.bounds = CGRect(x: 0, y: 0, width: side, height: side)      // square cell ⇒ uniform spacing regardless of icon shape
        container.anchorPoint = CGPoint(x: 0.5, y: 0.0)   // bottom-centre ⇒ base on the floor line
        let imageLayer = CALayer()
        imageLayer.frame = CGRect(x: ox, y: 0, width: iconW, height: iconH)   // bottom-aligned + h-centred in the cell
        imageLayer.contents = cg
        imageLayer.contentsGravity = .resize
        imageLayer.masksToBounds = true
        container.addSublayer(imageLayer)
        let reflContainer = CALayer()
        reflContainer.frame = CGRect(x: ox, y: -iconH, width: iconW, height: iconH)
        reflContainer.masksToBounds = true
        reflContainer.backgroundColor = NSColor.black.cgColor   // opaque floor (not a transparent overlay)
        let reflImage = CALayer()
        reflImage.frame = CGRect(x: 0, y: 0, width: iconW, height: iconH)
        reflImage.masksToBounds = true
        reflImage.transform = CATransform3DMakeScale(1, -1, 1)
        reflImage.contents = cg
        reflImage.contentsGravity = .resize
        reflContainer.addSublayer(reflImage)
        let fade = CAGradientLayer()        // darken the mirror INTO the floor; SL ~0.35 at base, gentle fade
        fade.frame = reflContainer.bounds
        fade.colors = [NSColor.black.withAlphaComponent(0.5).cgColor,
                       NSColor.black.withAlphaComponent(0.72).cgColor,
                       NSColor.black.cgColor]
        fade.locations = [0, 0.85, 1]
        fade.startPoint = CGPoint(x: 0.5, y: 1); fade.endPoint = CGPoint(x: 0.5, y: 0)
        reflContainer.addSublayer(fade)
        container.addSublayer(reflContainer)
        let darken = CALayer()                              // SL fog = OPAQUE blend toward black bg, not alpha (alpha shows covers behind)
        darken.name = "fog"
        darken.frame = CGRect(x: ox, y: -iconH, width: iconW, height: 2 * iconH)
        darken.backgroundColor = NSColor.black.cgColor
        darken.opacity = 0
        container.addSublayer(darken)
        return container
    }

    private func positionAll() {
        layer?.sublayerTransform = CATransform3DIdentity   // perspective is per-cover now
        let w = bounds.width
        let visPerSide = CoverFlowGeometry.visiblePerSide(width: w)
        // disable implicit CA animations: we drive position/transform every frame ourselves, so any CA ease on
        // top would smear the glide and override our timing (making every easing feel identical). Drive directly.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, cover) in covers.enumerated() {
            let diff = CGFloat(i) - displayIndex           // the settle (side covers' glide)
            cover.isHidden = abs(diff) > CGFloat(visPerSide) + 0.5
            // PLAIN INSTANT STRAIGHTEN: the selected cover is placed by its distance from the SELECTION (selDiff),
            // so it's flat at centre the instant it's selected — no rotation animation, no blackness, no teleport.
            // Side covers glide by displayIndex to their new slots (the visible settle).
            let selDiff = CGFloat(i) - CGFloat(selectedIndex)
            let isSelected = abs(selDiff) < 0.5
            let placeDiff = isSelected ? selDiff : diff
            let p = CoverFlowGeometry.placement(offsetFromCentre: placeDiff, viewSize: bounds.size)
            cover.position = p.position; cover.transform = p.transform; cover.zPosition = p.zPosition
            let t = min(1, abs(p.position.x - w / 2) / max(1, w / 2))
            cover.sublayers?.first { $0.name == "fog" }?.opacity = isSelected ? 0 : Float(min(1, t * t * 2.0))
        }
        if let nl = nameLayer {
            CATransaction.setDisableActions(true)
            nl.string = (selectedIndex >= 0 && selectedIndex < names.count) ? names[selectedIndex] : ""
            nl.frame = CGRect(x: 8, y: CoverFlowGeometry.floorFromBottom - 24, width: max(0, w - 16), height: 18)
        }
        CATransaction.commit()
    }

    var onSelect: ((Int) -> Void)?
    var onActivate: ((Int) -> Void)?
    private var scrollAccum: CGFloat = 0

    // SL's stopping motion: the carousel glides the offset to the selection over SL's own IKScrollAnimationCurve,
    // reverse-engineered from sl-imagekit.x86_64 — a cubic Bézier (0.0729, 0.8769) → (0, 0.9975). That's an
    // extreme ease-out: the bulk of the travel closes almost immediately, then a long soft settle into the stop.
    // The selected cover is already straight (handled in placement); this curve is the visible "stopping effect".
    private var motionTimer: Timer?
    private var motionFrom: CGFloat = 0, motionStart = Date()

    // Solve SL's IKScrollAnimationCurve x→y: cubic Bézier P0(0,0) P1(0.0729,0.8769) P2(0,0.9975) P3(1,1),
    // bisecting t for x(t), returning y(t) — like IKTimingFunctionSolve in the binary.
    private static func slStopCurve(_ x: CGFloat) -> CGFloat {
        let x1: CGFloat = 0.0729, y1: CGFloat = 0.8769, x2: CGFloat = 0.0, y2: CGFloat = 0.9975
        var lo: CGFloat = 0, hi: CGFloat = 1
        for _ in 0..<24 {
            let t = (lo + hi) / 2, u = 1 - t
            let cx = 3*u*u*t*x1 + 3*u*t*t*x2 + t*t*t          // x(t), x3=1
            if cx < x { lo = t } else { hi = t }
        }
        let t = (lo + hi) / 2, u = 1 - t
        return 3*u*u*t*y1 + 3*u*t*t*y2 + t*t*t                // y(t), y0=0, y3=1
    }

    private func driveToSelection() {
        motionTimer?.invalidate()
        motionFrom = displayIndex
        motionStart = Date()
        let dur: TimeInterval = 0.45                       // the bezier settle (SL's measured step duration)
        motionTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let s = self else { t.invalidate(); return }
            let target = CGFloat(s.selectedIndex)
            let el = Date().timeIntervalSince(s.motionStart)
            if el >= dur {
                s.displayIndex = target
                s.motionTimer?.invalidate(); s.motionTimer = nil
                s.positionAll()
                return
            }
            let ease = TPSCoverFlowView.slStopCurve(CGFloat(el / dur))   // SL's own curve, the settle
            s.displayIndex = s.motionFrom + (target - s.motionFrom) * ease
            s.positionAll()
        }
    }

    override var acceptsFirstResponder: Bool { false }   // keep the list focused (blue selection)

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

    private var dragDown: NSEvent?           // mouse-down that may turn into dragging the clicked cover out

    override func mouseDown(with e: NSEvent) {
        guard !covers.isEmpty else { return }
        let p = convert(e.locationInWindow, from: nil)
        var best = selectedIndex, bestDx = CGFloat.greatestFiniteMagnitude
        for (i, c) in covers.enumerated() { let dx = abs(c.position.x - p.x); if dx < bestDx { bestDx = dx; best = i } }
        if e.clickCount >= 2 { dragDown = nil; selectedIndex = best; onSelect?(best); onActivate?(best); return }
        if best != selectedIndex { selectedIndex = best; onSelect?(best) }
        dragDown = e
    }

    override func mouseDragged(with e: NSEvent) {
        guard let down = dragDown else { return }
        let p0 = convert(down.locationInWindow, from: nil), p = convert(e.locationInWindow, from: nil)
        guard hypot(p.x - p0.x, p.y - p0.y) >= 4 else { return }
        dragDown = nil
        let i = selectedIndex
        guard i >= 0, i < images.count, i < urls.count, let url = urls[i] else { return }
        draggedURL = url
        // the full Finder flavor set (a bare NSURL only writes public.file-url, which Finder windows won't move)
        let item = NSDraggingItem(pasteboardWriter: tpsPasteboardItem(for: url))
        let ghost = tpsDragGhost(url: url, name: i < names.count ? names[i] : url.lastPathComponent, iconSize: 96)
        item.setDraggingFrame(NSRect(x: p.x - ghost.size.width / 2, y: p.y - ghost.size.height / 2,
                                     width: ghost.size.width, height: ghost.size.height), contents: ghost)
        beginDraggingSession(with: [item], event: e, source: self)
    }

    override func mouseUp(with e: NSEvent) { dragDown = nil }

    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // offer .move only for a same-volume drag so AppKit doesn't badge it with the green ⊕ (SL shows none)
        if let u = draggedURL, tpsDropIsMove([u], into: currentFolderURL ?? u.deletingLastPathComponent(), modifiers: []) { return .move }
        return [.copy, .move, .link, .generic]   // no .delete
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation op: NSDragOperation) {
        onDraggedOut?()
    }
    var onDraggedOut: (() -> Void)?
    private var draggedURL: URL?
    var currentFolderURL: URL?

    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 123: step(-1)
        case 124: step(1)
        case 36, 76: onActivate?(selectedIndex)
        default: super.keyDown(with: e)
        }
    }
}

// SL's Cover Flow scroller (IKGLScroller). SL 9-slices ImageKit's ik_hud_scroller.tif, which only exists at 1x,
// so the art is redrawn as vectors fitted to that atlas's pixels: crisp on Retina, same look as the VM.
final class TPSScrubberView: NSView {
    static let barHeight: CGFloat = 16

    // -[IKImageFlowView _adjustScroller]: inset 110 each side ((W−100)/2 under 320 wide), 16 up from the flow's bottom
    static func slFrame(in flow: NSRect) -> NSRect {
        let inset = flow.width >= 320 ? 110 : CGFloat(Int((flow.width - 100) * 0.5))
        return NSRect(x: flow.minX + inset, y: flow.minY + 16, width: max(0, flow.width - 2 * inset), height: barHeight)
    }

    var value: CGFloat = 0 { didSet { value = min(1, max(0, value)); if value != oldValue { needsDisplay = true } } }
    var itemCount = 0 { didSet { if itemCount != oldValue { needsDisplay = true } } }
    var visiblePerSide = 3                  // the flow's covers per side; sets the track-click page size
    var onScrub: ((CGFloat) -> Void)?       // knob drag / track page / ⌥-click
    var onStep: ((Int) -> Void)?            // ◀ ▶ caps: ±1 cover per tick

    // -[IKImageFlowView dataSourceDidChange]: 1 − 0.04·(n−1), or 1/n once that leaves (0, 1]
    private var knobProportion: CGFloat {
        guard itemCount > 0 else { return 1 }
        let p = 1 - 0.04 * CGFloat(itemCount - 1)
        return (p <= 0 || p > 1) ? 1 / CGFloat(itemCount) : p
    }
    // -[IKImageFlowView pageScrollValue]: clamp(covers per side, 1, 8) / (n−1)
    private var pageScroll: CGFloat {
        itemCount > 1 ? CGFloat(min(max(visiblePerSide, 1), 8)) / CGFloat(itemCount - 1) : 0
    }
    // -[IKGLScroller _knobFrame]: 20px arrow zones each end, knob at least 26
    private var gutterW: CGFloat { max(0, bounds.width - 40) }
    private var knobW: CGFloat { max(26, knobProportion * gutterW) }
    private var knobX: CGFloat { 20 + value * (gutterW - knobW) }

    override var isOpaque: Bool { false }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.backgroundColor = .clear }
    required init?(coder: NSCoder) { fatalError() }

    private var clicked = 0, pushed = 0      // parts: 1 ◀, 2 ▶, 3 track left of knob, 4 track right, 5 knob
    private var hotPoint = NSPoint.zero, hotValue: CGFloat = 0
    private var repeatTimer: Timer?, repeatCount = 0

    private func part(at p: NSPoint) -> Int {
        guard itemCount > 1, p.x >= 0, p.y >= 0, p.x < bounds.width, p.y < Self.barHeight else { return 0 }
        if p.x <= 20 { return 1 }
        if p.x >= bounds.width - 20 { return 2 }
        return p.x < knobX ? 3 : (p.x < knobX + knobW ? 5 : 4)
    }

    // track click pages; ⌥ jumps instead (swapped by "Jump to the spot that's clicked")
    private func jumps(_ e: NSEvent) -> Bool {
        let opt = e.modifierFlags.contains(.option)
        return UserDefaults.standard.bool(forKey: "AppleScrollerPagingBehavior") ? !opt : opt
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let prt = part(at: p)
        clicked = prt; pushed = prt
        guard prt != 0 else { return }
        hotPoint = p; hotValue = value
        switch prt {
        case 1, 2: startRepeat()
        case 3, 4:
            let travel = gutterW - knobW
            if travel > 0 {
                let click = (p.x - 20 - 0.5 * knobW) / travel
                if jumps(e) { value = click; onScrub?(value); hotValue = value }
                else { hotValue = click; startRepeat() }      // page toward the click, stopping there
            }
        default: break
        }
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        switch clicked {
        case 3, 4, 5:
            if clicked == 5 || jumps(e) {          // relative drag: keeps the grab offset
                let travel = gutterW - knobW
                guard travel > 0 else { return }
                value = hotValue + (p.x - hotPoint.x) / travel
                onScrub?(value)
            } else {                                 // paging pauses while off the clicked side of the knob
                let prt = part(at: p)
                if prt == clicked { if pushed != prt { pushed = prt; needsDisplay = true }; resumeRepeat() }
                else { if pushed != 0 { pushed = 0; needsDisplay = true }; pauseRepeat() }
            }
        case 1, 2:                                   // cap un-highlights + pauses when the pointer leaves it
            let prt = part(at: p)
            if prt != pushed { pushed = prt; needsDisplay = true }
            if pushed == clicked { resumeRepeat() } else { pauseRepeat() }
        default: break
        }
    }

    override func mouseUp(with e: NSEvent) {
        pauseRepeat()
        if clicked != 0 || pushed != 0 { clicked = 0; pushed = 0; repeatCount = 0; needsDisplay = true }
    }

    private func startRepeat() { repeatCount = 0; pauseRepeat(); tick() }
    private func resumeRepeat() { if repeatTimer == nil { tick() } }
    private func pauseRepeat() { repeatTimer?.invalidate(); repeatTimer = nil }

    // -[IKGLScroller _arrowScrolling]: step now, again after 0.5s, then 0.1s ×5, then every 0.03s
    private func tick() {
        repeatTimer = nil
        switch pushed {
        case 1: onStep?(-1)
        case 2: onStep?(1)
        case 3: value = max(value - pageScroll, hotValue); onScrub?(value)
        case 4: value = min(value + pageScroll, hotValue); onScrub?(value)
        default: return
        }
        repeatCount += 1
        let delay = repeatCount == 1 ? 0.5 : (repeatCount <= 6 ? 0.1 : 0.03)
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)        // keeps ticking during mouse tracking
        repeatTimer = t
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let nc = NotificationCenter.default
        if let w = window {
            nc.removeObserver(self, name: NSWindow.didBecomeMainNotification, object: w)
            nc.removeObserver(self, name: NSWindow.didResignMainNotification, object: w)
        }
        if newWindow == nil { pauseRepeat() }
        if let w = newWindow {
            nc.addObserver(self, selector: #selector(mainWindowChanged), name: NSWindow.didBecomeMainNotification, object: w)
            nc.addObserver(self, selector: #selector(mainWindowChanged), name: NSWindow.didResignMainNotification, object: w)
        }
    }
    @objc private func mainWindowChanged(_ n: Notification) { needsDisplay = true }

    // One atlas row's glass, in its 0–255 grey levels. Gloss runs y 1→6 and glow y 10→15 (y down from the top).
    private struct Glass { let rim, base, arrow, gutter: CGFloat; let gloss, glow: (CGFloat, CGFloat) }
    private static let inactive = Glass(rim: 129, base: 0, arrow: 129, gutter: 38, gloss: (35.5, 20.5), glow: (0.5, 25.5))   // row 0
    private static let active = Glass(rim: 179, base: 0, arrow: 179, gutter: 77, gloss: (72, 42), glow: (1.5, 36.5))         // row 1
    private static let held = Glass(rim: 179, base: 50, arrow: 255, gutter: 77, gloss: (107.4, 83.6), glow: (51.1, 79.9))    // lit cap, rows 2/3

    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private static func grey(_ v: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: srgb, components: [v / 255, v / 255, v / 255, a])!
    }
    private static func stadium(_ r: CGRect) -> CGPath {
        let rad = max(0, min(r.width, r.height) / 2)
        return CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
    }
    private static func band(_ ctx: CGContext, _ r: CGRect, _ y0: CGFloat, _ y1: CGFloat, _ v: (CGFloat, CGFloat)) {
        guard let g = CGGradient(colorsSpace: srgb, colors: [grey(v.0), grey(v.1)] as CFArray, locations: [0, 1]) else { return }
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.clip(to: CGRect(x: r.minX, y: y0, width: r.width, height: y1 - y0))
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: y0), end: CGPoint(x: 0, y: y1), options: [])
    }
    // glass inside the 1px rim: flat base, top gloss band (rounded lower corners), bottom glow
    private static func body(_ ctx: CGContext, _ r: CGRect, _ g: Glass) {
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.addPath(stadium(r.insetBy(dx: 1, dy: 1))); ctx.clip()
        ctx.setFillColor(grey(g.base)); ctx.fill(r)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: CGRect(x: r.minX + 1, y: -8, width: max(0, r.width - 2), height: 14),
                           cornerWidth: min(7, max(0, r.width - 2) / 2), cornerHeight: 7, transform: nil))
        ctx.clip()
        band(ctx, r, 1, 6, g.gloss)
        ctx.restoreGState()
        band(ctx, r, 10, 15, g.glow)
    }
    // ring fill, not a stroke (CG's stroke AA is lopsided on the diagonals); outer 8.2 matches the atlas's bright fringe
    private static func rim(_ ctx: CGContext, _ r: CGRect, _ g: Glass) {
        ctx.addPath(stadium(r.insetBy(dx: -0.2, dy: -0.2))); ctx.addPath(stadium(r.insetBy(dx: 1, dy: 1)))
        ctx.setFillColor(grey(g.rim)); ctx.fillPath(using: .evenOdd)
    }

    override func draw(_ dirty: NSRect) {
        guard itemCount > 1, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width, track = CGRect(x: 0, y: 0, width: w, height: Self.barHeight)
        let g = (pushed == 0 && !(window?.isMainWindow ?? false)) ? Self.inactive : Self.active
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.translateBy(x: 0, y: Self.barHeight); ctx.scaleBy(x: 1, y: -1)     // atlas orientation: y down

        // track: glass with a capsule gutter cut 21px in from each end; a held arrow lights its whole cap
        let hole = Self.stadium(CGRect(x: 21.25, y: 0.38, width: max(0, w - 42.5), height: 15.24))
        let cut = Self.stadium(CGRect(x: 19.95, y: -0.92, width: max(0, w - 39.9), height: 17.84))
        ctx.saveGState()
        ctx.addRect(track); ctx.addPath(cut); ctx.clip(using: .evenOdd)
        Self.body(ctx, track, g)
        if pushed == 1 || pushed == 2 {
            ctx.clip(to: CGRect(x: pushed == 1 ? 0 : w - 25, y: 0, width: 25, height: Self.barHeight))
            Self.body(ctx, track, Self.held)
        }
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(Self.stadium(track)); ctx.clip()
        ctx.addPath(cut); ctx.addPath(hole)
        ctx.setFillColor(Self.grey(g.rim)); ctx.fillPath(using: .evenOdd)          // gutter rim
        ctx.addPath(hole)
        ctx.setFillColor(Self.grey(255, g.gutter / 255)); ctx.fillPath()           // translucent gutter
        ctx.restoreGState()
        Self.rim(ctx, track, g)
        for (left, lit) in [(true, pushed == 1), (false, pushed == 2)] {
            let base = left ? 15 : w - 15, apex = left ? 8.02 : w - 8.02
            ctx.move(to: CGPoint(x: base, y: 3.64)); ctx.addLine(to: CGPoint(x: base, y: 12.36))
            ctx.addLine(to: CGPoint(x: apex, y: 8)); ctx.closePath()
            ctx.setFillColor(Self.grey(lit ? Self.held.arrow : g.arrow)); ctx.fillPath()
        }

        // knob: same glass, never lit (_IKRoundRect: floor x, ceil width)
        let knob = CGRect(x: floor(knobX), y: 0, width: ceil(knobW), height: Self.barHeight)
        Self.body(ctx, knob, g)
        Self.rim(ctx, knob, g)
    }
}

// SL disclosure triangle: #989898 (white when selected), 5×7 scaled, ▶ collapsed → ▼ expanded. Only a click
// animates the rotation (~0.12s); ←/→ and expandItem: do NOT animate (SL only animates on click). The outline
// starts the animation by calling animateToggle from its click path; setExpanded keeps the visual state in sync
// without animating (reloads, drops, arrow-key expansion in other views).
final class TPSDisclosureButton: NSButton {
    private var isExpanded = false, animStart: Date?
    private var animTimer: Timer?
    var isPressed = false {   // SL: the triangle goes darker while the mouse is held on it
        didSet { if isPressed != oldValue { needsDisplay = true } }
    }

    // SL: the triangle darkens while the mouse is held on it (before the click's rotation)
    override func mouseDown(with e: NSEvent) { isPressed = true; super.mouseDown(with: e) }
    override func mouseUp(with e: NSEvent) { isPressed = false; super.mouseUp(with: e) }

    // SL: only a click animates. Called by the outline on a click-driven toggle.
    func animateToggle(to expanded: Bool) {
        isExpanded = expanded
        animStart = Date()
        animTimer?.invalidate()
        animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let s = self else { t.invalidate(); return }
            if Date().timeIntervalSince(s.animStart ?? Date()) >= 0.12 { t.invalidate(); s.animTimer = nil }
            s.needsDisplay = true
        }
        needsDisplay = true
    }

    // no animation: used when the row's expansion state is read (arrow keys, reload, drops)
    func setExpanded(_ expanded: Bool, animate: Bool) {
        if animate { animateToggle(to: expanded); return }
        isExpanded = expanded; animTimer?.invalidate(); animTimer = nil; animStart = nil; needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        var expanded = isExpanded, selected = false, emphasized = false
        var v: NSView? = superview
        while let cur = v {
            if let rv = cur as? NSTableRowView { selected = rv.isSelected; emphasized = rv.isEmphasized }
            if let ov = cur as? NSOutlineView {
                let r = ov.row(for: self)
                if r >= 0, let it = ov.item(atRow: r) {
                    let ex = ov.isItemExpanded(it)
                    if animTimer == nil { isExpanded = ex; expanded = ex }   // stay in sync when not animating
                }
                break
            }
            v = cur.superview
        }
        // angle: 0 (▶ right) → 90° (▼ down) over 0.12s when animating
        var a: CGFloat = expanded ? .pi / 2 : 0
        if let start = animStart {
            let t = min(1, max(0, Date().timeIntervalSince(start) / 0.12))
            a = expanded ? t * (.pi / 2) : (1 - t) * (.pi / 2)
        }
        let color: NSColor = isPressed ? NSColor(srgbRed: 70/255, green: 78/255, blue: 90/255, alpha: 1)
                          : (selected && emphasized) ? .white
                          : NSColor(srgbRed: 152/255.0, green: 152/255.0, blue: 152/255.0, alpha: 1)
        let s: CGFloat = 1.5, cx = bounds.midX, cy = bounds.midY, w = 5 * s, h = 7 * s
        let p = NSBezierPath()
        p.move(to: NSPoint(x: cx - w/2, y: cy + h/2)); p.line(to: NSPoint(x: cx - w/2, y: cy - h/2)); p.line(to: NSPoint(x: cx + w/2, y: cy))
        p.close()
        let rot = NSAffineTransform()
        rot.translateX(by: cx, yBy: cy); rot.rotate(byRadians: a); rot.translateX(by: -cx, yBy: -cy)
        p.transform(using: rot as AffineTransform)
        color.setFill(); p.fill()
    }
}

// SL's Aqua column header: a glossy blue header (blue gradient + white sheen), thin separators, a dark sort arrow
// on the sorted column. Set as the outline's headerView; click a column to sort by it (toggles direction).
final class TPSHeaderView: NSTableHeaderView {
    var sortColumn = "name", sortAscending = true
    var onSort: ((String, Bool) -> Void)?
    private func aquaHeaderColor(_ y: CGFloat, _ h: CGFloat) -> NSColor {
        let t = h > 0 ? y / h : 0
        func c(_ r: Int, _ g: Int, _ b: Int) -> NSColor { NSColor(srgbRed: CGFloat(r)/255, green: CGFloat(g)/255, blue: CGFloat(b)/255, alpha: 1) }
        if t < 0.16 { return c(0xBE, 0xD9, 0xF2) }
        if t < 0.32 { return c(0xA4, 0xCB, 0xEF) }
        if t < 0.48 { return c(0x90, 0xC2, 0xF0) }
        if t < 0.64 { return c(0xB7, 0xE0, 0xFF) }
        if t < 0.80 { return c(0x9C, 0xE0, 0xF2) }
        return c(0x87, 0xC5, 0xE8)
    }
    override func draw(_ dirtyRect: NSRect) {
        let h = bounds.height
        for i in 0..<Int(ceil(h)) {
            aquaHeaderColor(CGFloat(i), h).setFill()
            NSRect(x: 0, y: CGFloat(i), width: bounds.width, height: 1).fill()
        }
        NSColor(white: 1, alpha: 0.55).setFill()
        let titleFont = NSFont.systemFont(ofSize: 11, weight: .regular)
        var x: CGFloat = 0
        for c in tableView?.tableColumns ?? [] {
            let colw = c.width
            NSRect(x: x, y: 2, width: 1, height: h - 4).fill()
            let title = c.title
            let attrs: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: NSColor(white: 0.10, alpha: 1)]
            let ts = (title as NSString).size(withAttributes: attrs)
            (title as NSString).draw(at: NSPoint(x: x + (colw - ts.width) / 2, y: (h - ts.height) / 2 - 1), withAttributes: attrs)
            if c.identifier.rawValue == sortColumn {
                let aw: CGFloat = 9, ah: CGFloat = 6, ax = x + colw - aw - 6, ay = (h - ah) / 2
                let p = NSBezierPath()
                if sortAscending { p.move(to: NSPoint(x: ax, y: ay + ah)); p.line(to: NSPoint(x: ax + aw / 2, y: ay)); p.line(to: NSPoint(x: ax + aw, y: ay + ah)) }
                else { p.move(to: NSPoint(x: ax, y: ay)); p.line(to: NSPoint(x: ax + aw / 2, y: ay + ah)); p.line(to: NSPoint(x: ax + aw, y: ay)) }
                p.close()
                NSColor(white: 0.10, alpha: 1).setFill(); p.fill()
            }
            x += colw
        }
        NSColor(white: 0.60, alpha: 1).setFill(); NSRect(x: 0, y: h - 1, width: bounds.width, height: 1).fill()
    }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        var x: CGFloat = 0
        for c in tableView?.tableColumns ?? [] {
            if p.x >= x, p.x < x + c.width {
                if sortColumn == c.identifier.rawValue { sortAscending.toggle() }
                else { sortColumn = c.identifier.rawValue; sortAscending = true }
                needsDisplay = true
                onSort?(sortColumn, sortAscending)
                return
            }
            x += c.width
        }
        super.mouseDown(with: e)
    }
}

final class TPSOutline: NSOutlineView {
    var onToggleHidden: (() -> Void)?        // ⇧⌘.

    // SL's ⌘4 Cover Flow: ←/→ navigate the carousel, they do NOT expand/collapse disclosure triangles (only a
    // click expands, with the little rotation). The outline is the focused view, so forward ←/→ to the carousel's
    // step instead of letting them disclose; everything else goes through.
    var onArrowKey: ((Int) -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 123 { onArrowKey?(-1); return }
        if event.keyCode == 124 { onArrowKey?(1); return }
        super.keyDown(with: event)
    }
    // disclosure triangles get DARKER while pressed (SL: a darker slate, not just rotation). The outline sets this
    // on mouseDown/up on the button; the button reads it in draw.
    var pressedDisclosure: TPSDisclosureButton?
    // keep the disclosure button's visual state in sync without animating (reloads, drops, other-view expansion)
    func syncDisclosureButtons() {
        for r in 0..<numberOfRows {
            guard let it = item(atRow: r), let cell = view(atColumn: 0, row: r, makeIfNecessary: false) as? NSTableCellView,
                  let btn = cell.subviews.compactMap({ $0 as? TPSDisclosureButton }).first else { continue }
            btn.setExpanded(isItemExpanded(it), animate: false)
        }
    }
    // SL's drop-target look: the row goes a deep saturated blue with the name in a rounded pale pill (see
    // sl-dnd-behaviour_2026-11-21_14-22-47). We draw it ourselves over the row instead of AppKit's flat highlight.
    var dropRow = -1 {
        didSet {
            if dropRow != oldValue {
                if oldValue >= 0 { setNeedsDisplay(rect(ofRow: oldValue)) }
                if dropRow >= 0 { setNeedsDisplay(rect(ofRow: dropRow)) }
            }
        }
    }
    override func draggingExited(_ s: NSDraggingInfo?) { dropRow = -1; super.draggingExited(s) }
    override func draggingEnded(_ s: NSDraggingInfo) { dropRow = -1; super.draggingEnded(s) }
    override func concludeDragOperation(_ s: NSDraggingInfo?) { dropRow = -1; super.concludeDragOperation(s) }
    override func drawBackground(inClipRect clipRect: NSRect) {
        // stripes first, then the SL drop-target highlight over its row
        let rh = rowHeight
        guard rh > 0 else { super.drawBackground(inClipRect: clipRect); return }
        let alt = NSColor(srgbRed: 0xED/255.0, green: 0xF3/255.0, blue: 0xFE/255.0, alpha: 1)
        var row = Int(floor(clipRect.minY / rh))
        var y = CGFloat(row) * rh
        while y < clipRect.maxY {
            ((row & 1) == 0 ? NSColor.white : alt).setFill()
            NSRect(x: clipRect.minX, y: y, width: clipRect.width, height: rh).fill()
            y += rh; row += 1
        }
        guard dropRow >= 0, dropRow < numberOfRows else { return }
        let r = rect(ofRow: dropRow).intersection(clipRect)
        if !r.isEmpty { NSColor(srgbRed: 0x1D/255, green: 0x3C/255, blue: 0x9E/255, alpha: 1).setFill(); r.fill() }
    }

    // ⇧⌘. (⇧. arrives as ">"); Finder's own handler is on a view we hid, so forward it ourselves.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if let h = onToggleHidden, mods == [.command, .shift],
           (event.charactersIgnoringModifiers == "." || event.charactersIgnoringModifiers == ">" || event.keyCode == 47) {
            h(); return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // Shift the triangle toward the icon (SL gap ≈ 11px) without changing the 21px indent.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        var f = super.frameOfOutlineCell(atRow: row)
        if f.width > 0 { f.origin.x += 7 }
        return f
    }

    override func makeView(withIdentifier identifier: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        if identifier == NSOutlineView.disclosureButtonIdentifier {
            let btn = TPSDisclosureButton()
            btn.identifier = identifier
            btn.isBordered = false
            btn.setButtonType(.onOff)
            btn.title = ""
            btn.imagePosition = .noImage
            btn.target = self
            btn.action = #selector(disclosureClicked(_:))
            return btn
        }
        return super.makeView(withIdentifier: identifier, owner: owner)
    }

    // SL: only a click expands with the little rotation; the triangle darkens while pressed. The button darkens
    // itself on mouseDown/up (the outline's hit-test was in the wrong coordinate space), the click animates.
    @objc private func disclosureClicked(_ btn: TPSDisclosureButton) {
        let r = row(for: btn)
        guard r >= 0, let it = item(atRow: r) else { btn.isPressed = false; return }
        btn.isPressed = false
        let expand = !isItemExpanded(it)
        if expand { expandItem(it) } else { collapseItem(it) }
        btn.animateToggle(to: expand)
    }
}

// the expandable outline file list below the carousel (lazy-loads a folder's children on first expand)
final class TPSListView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private(set) var roots: [TPSNode] = []
    var showHidden = false
    var onSelectionChanged: (() -> Void)?
    var onActivate: ((TPSNode) -> Void)?
    private let outline = TPSOutline()
    private let scroll = NSScrollView()
    private var suppress = false
    var focusTarget: NSView { outline }
    var onToggleHidden: (() -> Void)? {
        get { outline.onToggleHidden } set { outline.onToggleHidden = newValue }
    }
    var onArrowKey: ((Int) -> Void)? {
        get { outline.onArrowKey } set { outline.onArrowKey = newValue }
    }

    override init(frame: NSRect) { super.init(frame: frame); build() }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        outline.noteNumberOfRowsChanged()   // keep the scroller reaching every row after resize
        outline.syncDisclosureButtons()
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
        scroll.autohidesScrollers = false
        scroll.scrollerStyle = .legacy
        scroll.drawsBackground = true
        scroll.borderType = .noBorder
        outline.usesAlternatingRowBackgroundColors = true    // extends the table to fill the clip (empty rows stripe)
        outline.rowHeight = 19
        outline.gridStyleMask = []
        outline.style = .plain
        outline.indentationPerLevel = 21
        outline.dataSource = self
        outline.delegate = self
        outline.allowsMultipleSelection = true
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.setDraggingSourceOperationMask(.move, forLocal: true)          // same-volume drags: no green ⊕
        outline.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)   // no .delete
        outline.registerForDraggedTypes([.fileURL, .URL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])
        let name = col("name", "Name", 260)
        outline.addTableColumn(name)
        outline.addTableColumn(col("mod", "Date Modified", 170))
        outline.addTableColumn(col("size", "Size", 80))
        outline.addTableColumn(col("kind", "Kind", 120))
        outline.outlineTableColumn = name
        scroll.documentView = outline
        addSubview(scroll)
    }

    func setRoots(_ items: [TPSItem]) {
        roots = items.map { TPSNode($0, parent: nil) }
        outline.reloadData()
    }

    // Rebuild the roots from the current ⌘4 folder's directory listing (same enumeration as nested children).
    // The container calls this on a drop-in / drag-out / layout, then re-drives the carousel from it — so both
    // always reflect the folder without depending on Finder's own item set. Returns the items for the carousel.
    func refreshRootsFromFolder() -> [TPSItem] {
        guard let url = currentFolderURL else { return [] }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .localizedTypeDescriptionKey, .isDirectoryKey]
        let opts: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
        guard let kids = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: opts) else { return [] }
        var items: [TPSItem] = []
        for ku in kids.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
            let rv = try? ku.resourceValues(forKeys: Set(keys))
            let isDir = rv?.isDirectory ?? false
            let ic = tpsFileIcon(for: ku, size: 128)
            let mod = rv?.contentModificationDate.map { df.string(from: $0) } ?? ""
            let sz = isDir ? "--" : (rv?.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "")
            let kind = rv?.localizedTypeDescription ?? (isDir ? "Folder" : "")
            items.append(TPSItem(icon: ic, name: ku.lastPathComponent, modified: mod, size: sz, kind: kind, url: ku as NSURL, isDir: isDir))
        }
        roots = items.map { TPSNode($0, parent: nil) }
        outline.reloadData()
        return items
    }

    private func loadChildren(_ node: TPSNode) -> [TPSNode] {
        if let c = node.children { return c }
        var out: [TPSNode] = []
        if node.isFolder, let url = node.url {
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .localizedTypeDescriptionKey, .isDirectoryKey]
            let opts: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
            let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
            if let kids = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: opts) {
                for ku in kids.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
                    let rv = try? ku.resourceValues(forKeys: Set(keys))
                    let isDir = rv?.isDirectory ?? false
                    let ic = NSWorkspace.shared.icon(forFile: ku.path); ic.size = NSSize(width: 128, height: 128)
                    let mod = rv?.contentModificationDate.map { df.string(from: $0) } ?? ""
                    let sz = isDir ? "--" : (rv?.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "")
                    let kind = rv?.localizedTypeDescription ?? (isDir ? "Folder" : "")
                    let it = TPSItem(icon: ic, name: ku.lastPathComponent, modified: mod, size: sz, kind: kind, url: ku as NSURL, isDir: isDir)
                    out.append(TPSNode(it, parent: node))
                }
            }
        }
        node.children = out
        return out
    }

    func outlineView(_ ov: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? TPSNode else { return roots.count }
        return loadChildren(node).count
    }
    func outlineView(_ ov: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? TPSNode else { return roots[index] }
        return loadChildren(node)[index]
    }
    func outlineView(_ ov: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? TPSNode)?.isFolder ?? false
    }

    // Highlight only: a folder row gets the SL deep-blue target look, else the whole list (background). The
    // copy/move decision is made on drop (tpsDropIsMove). Drag-in image = the SL see-through ghost (the source
    // icon stays put; a faded copy trails the cursor), and return .move when the drag can move so AppKit doesn't
    // badge it with the green ⊕ (SL shows no badge).
    func outlineView(_ ov: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard !tpsDraggedURLs(info).isEmpty else { outline.dropRow = -1; return [] }
        let urls = tpsDraggedURLs(info)
        info.enumerateDraggingItems(options: [], for: ov, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, idx, _ in
            let u = (item.item as? NSPasteboardItem).flatMap { ($0.string(forType: .fileURL) ?? $0.string(forType: NSPasteboard.PasteboardType("com.apple.finder.node"))).flatMap(URL.init(string:)) }
            if let u {
                let ghost = tpsDragGhost(url: u, name: u.lastPathComponent, iconSize: 64)
                var f = item.draggingFrame; f.size = ghost.size
                item.setDraggingFrame(f, contents: ghost)
            }
        }
        var target = item as? TPSNode
        if index == NSOutlineViewDropOnItemIndex, let n = target, !n.isFolder { target = n.parent }
        let dir = dropDirectory(for: target) ?? currentFolderURL
        guard let dir else { outline.dropRow = -1; return [] }
        dropTargetDir = dir
        let onFolder = index == NSOutlineViewDropOnItemIndex && (target?.isFolder ?? false)
        outline.dropRow = onFolder ? ov.row(forItem: target!) : -1
        ov.setDropItem(onFolder ? target : nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return tpsDropIsMove(urls, into: dir, modifiers: []) ? .move : info.draggingSourceOperationMask.intersection([.copy, .move])
    }

    // The folder a drop would land in: the folder row itself, else the level's parent folder (or current folder).
    private func dropDirectory(for node: TPSNode?) -> URL? {
        if let n = node, n.isFolder { return n.url }
        if let n = node, let p = n.parent { return p.url }          // nested level: that folder
        return nil                                                  // roots: current folder (set by container)
    }
    var currentFolderURL: URL?     // the ⌘4 folder, set by imagekit.m via the container
    private var dropTargetDir: URL?

    // The drop is our own synchronous copy/move (dnd.swift) — Finder's engine crashes the overlay. Target: the
    // folder row, else that level's folder, else the current folder. Sound + refresh follow.
    var onDroppedIntoFolder: (() -> Void)?    // imagekit.m hooks this to re-read Finder's gallery items
    var onDraggedOut: (() -> Void)?           // an item left the ⌘4 folder (drag-out) — rebuild from the listing
    func outlineView(_ ov: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        outline.dropRow = -1
        let urls = tpsDraggedURLs(info)
        var target = item as? TPSNode
        if index == NSOutlineViewDropOnItemIndex, let n = target, !n.isFolder { target = n.parent }
        guard let dir = dropDirectory(for: target) ?? dropTargetDir ?? currentFolderURL, !urls.isEmpty else { return false }
        let move = tpsDropIsMove(urls, into: dir, modifiers: NSEvent.modifierFlags)
        let placed = tpsPerformDrop(urls, into: dir, move: move)
        guard !placed.isEmpty else { return false }
        NSSound(named: NSSound.Name("Purr"))?.play()
        if let n = target, n.isFolder { refreshChildren(of: n) }
        onDroppedIntoFolder?()
        return true
    }

    // the copy/move runs synchronously, so re-list the folder a couple of times as Finder catches up
    private func refreshChildren(of n: TPSNode) {
        for delay in [0.5, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let s = self, n.children != nil, s.outline.row(forItem: n) >= 0 else { return }
                n.children = nil
                s.outline.reloadItem(n, reloadChildren: true)
            }
        }
    }

    func outlineView(_ ov: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        (item as? TPSNode)?.item.url
    }
    // SL's drag ghost: the item's own icon (64px for a row) + name, ~45% opaque, not AppKit's opaque thumbnail
    func outlineView(_ ov: NSOutlineView, draggingSession s: NSDraggingSession, willBeginAt p: NSPoint, forItems items: [Any]) {
        s.enumerateDraggingItems(options: [], for: ov, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, idx, _ in
            guard idx < items.count, let node = items[idx] as? TPSNode else { return }
            let ghost = tpsDragGhost(url: node.url ?? URL(fileURLWithPath: "/"), name: node.item.name, iconSize: 64)
            var f = item.draggingFrame; f.size = ghost.size
            item.setDraggingFrame(f, contents: ghost)
        }
    }
    // an item left the ⌘4 folder (moved out) — rebuild both halves from the folder listing
    func outlineView(_ ov: NSOutlineView, draggingSession s: NSDraggingSession, endedAt p: NSPoint, operation op: NSDragOperation) {
        onDraggedOut?()
    }

    func outlineView(_ ov: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
        rowView.backgroundColor = .clear   // stripes come from drawBackground
    }

    func outlineView(_ ov: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let column = column, let node = item as? TPSNode else { return nil }
        let it = node.item
        let isName = column.identifier.rawValue == "name"
        let cell = (ov.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView) ?? {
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
                    iv.widthAnchor.constraint(equalToConstant: 16), iv.heightAnchor.constraint(equalToConstant: 16),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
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
        case "name": cell.textField?.stringValue = it.name; cell.imageView?.image = it.icon
        case "mod":  cell.textField?.stringValue = it.modified
        case "size": cell.textField?.stringValue = it.size
        case "kind": cell.textField?.stringValue = it.kind
        default: break
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ note: Notification) {
        if suppress { return }
        onSelectionChanged?()
    }

    @objc private func doubleClicked() {
        let r = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        if r >= 0, let node = outline.item(atRow: r) as? TPSNode { onActivate?(node) }
    }

    func caretNode() -> TPSNode? { outline.item(atRow: outline.selectedRow) as? TPSNode }
    // top-level selected rows only (map 1:1 to Finder nodes; nested excluded — dive-later)
    func selectedTopLevelIndices() -> IndexSet {
        var out = IndexSet()
        for row in outline.selectedRowIndexes {
            if let node = outline.item(atRow: row) as? TPSNode, node.parent == nil,
               let i = roots.firstIndex(where: { $0 === node }) { out.insert(i) }
        }
        return out
    }

    func selectNode(_ node: TPSNode) {   // suppressed; caller does the follow-up
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        suppress = true
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        suppress = false
    }

    func selectRootIndices(_ set: IndexSet, active: Int) {   // Finder -> carousel; suppressed
        var rows = IndexSet()
        for i in set where i >= 0 && i < roots.count { let r = outline.row(forItem: roots[i]); if r >= 0 { rows.insert(r) } }
        suppress = true
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        if active >= 0 && active < roots.count { let r = outline.row(forItem: roots[active]); if r >= 0 { outline.scrollRowToVisible(r) } }
        suppress = false
    }
}

// ─── Container: carousel (top) + scrubber + list (bottom), three-way synced ───
final class TPSContainer: NSView {
    let flow = TPSCoverFlowView(frame: .zero)
    let scrubber = TPSScrubberView(frame: .zero)
    let list = TPSListView(frame: .zero)
    var onActivate: ((Int) -> Void)?
    var onUserSelectNodes: ((IndexSet) -> Void)?   // TOP-LEVEL selection -> imagekit.m writes it to Finder
    var onToggleHidden: (() -> Void)?              // ⇧⌘. -> imagekit.m toggles Finder's show-all-files + rebuilds
    var topInset: CGFloat = 0            // Finder content insets: toolbar (top) + path/status bars (bottom)
    var bottomInset: CGFloat = 0
    private var currentParent: TPSNode?           // whose children the flow currently shows (nil = roots)
    private var currentLevelNodes: [TPSNode] = [] // the flow's current sibling level (follows the caret)
    // the ⌘4 folder, for drops on the list background; the Cover Flow area is NOT a drop target (SL parity)
    var currentFolderURL: URL? {
        didSet {
            list.currentFolderURL = currentFolderURL
            folderSig = nil
            watchFolder()                 // rebuild whenever the folder's listing changes (drop-in, drag-out, external)
        }
    }
    var onDroppedIntoFolder: (() -> Void)? { didSet { list.onDroppedIntoFolder = onDroppedIntoFolder } }
    var onDraggedOut: (() -> Void)? { didSet { list.onDraggedOut = onDraggedOut } }

    // The folder listing drives both halves. Rebuild on a real change (name/count sig), coalesced; this fires on
    // drag-out (the file leaves) and drop-in (it appears) without depending on AppKit's endedAt: (which doesn't
    // fire on a successful move-out), and on external changes too.
    private var folderSig: String?
    private var folderTimer: Timer?
    private func watchFolder() {
        folderTimer?.invalidate()
        folderTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            guard let s = self, let url = s.currentFolderURL else { return }
            let sig = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).joined(separator: "\u{1}")
            guard sig != s.folderSig else { return }
            let first = s.folderSig == nil
            s.folderSig = sig
            if !first { s.refreshFromFolder() }
        }
    }
    deinit { folderTimer?.invalidate() }

    private func setFlowLevel(_ nodes: [TPSNode]) {   // names/urls first: setting images rebuilds + relabels
        currentLevelNodes = nodes
        flow.names = nodes.map { $0.item.name }
        flow.urls = nodes.map { $0.url }
        flow.images = nodes.map { $0.item.icon }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor
        addSubview(flow); addSubview(list); addSubview(scrubber)
        flow.onSelect = { [weak self] i in self?.selectInCurrentLevel(i) }
        list.onSelectionChanged = { [weak self] in self?.handleListSelection() }
        scrubber.onScrub = { [weak self] v in
            guard let s = self else { return }
            let n = s.currentLevelNodes.count
            s.selectInCurrentLevel(n > 1 ? Int((v * CGFloat(n - 1)).rounded(.toNearestOrEven)) : 0)   // SL rintf
        }
        scrubber.onStep = { [weak self] d in guard let s = self else { return }; s.selectInCurrentLevel(s.flow.selectedIndex + d) }
        flow.onActivate = { [weak self] i in self?.onActivate?(i) }         // Phase C: open file / enter folder
        flow.onDraggedOut = { [weak self] in self?.refreshFromFolder() }    // a cover left the ⌘4 folder
        list.onArrowKey = { [weak self] d in self?.selectInCurrentLevel((self?.flow.selectedIndex ?? 0) + d) }
        list.onActivate = { [weak self] _ in self?.onActivate?(0) }         // Phase C
        list.onToggleHidden = { [weak self] in self?.onToggleHidden?() }    // ⇧⌘. from the outline
        list.onDroppedIntoFolder = { [weak self] in self?.refreshFromFolder() }   // a drop landed in the ⌘4 folder
        list.onDraggedOut = { [weak self] in self?.refreshFromFolder() }          // an item left the ⌘4 folder
    }
    required init?(coder: NSCoder) { fatalError() }

    func setRoots(_ items: [TPSItem]) {
        list.showHidden = items.contains { $0.name.hasPrefix(".") }
        list.setRoots(items)
        currentParent = nil
        setFlowLevel(list.roots)
        flow.selectedIndex = 0
        scrubber.itemCount = list.roots.count
        scrubber.value = 0; scrubber.needsDisplay = true
        folderSig = nil                    // treat the new folder as fresh; watchFolder seeds the sig
    }

    // Rebuild list + carousel from the ⌘4 folder's directory listing (item added by a drop-in, removed by a
    // drag-out, or changed externally). Both derive from the one listing, so they stay in lockstep.
    private func refreshFromFolder() {
        guard list.currentFolderURL != nil else { return }
        let sel = flow.selectedIndex
        _ = list.refreshRootsFromFolder()
        currentParent = nil
        setFlowLevel(list.roots)
        flow.selectedIndex = max(0, min(sel, max(0, list.roots.count - 1)))
        scrubber.itemCount = list.roots.count
        scrubber.needsDisplay = true
    }

    private func handleListSelection() {
        guard let caret = list.caretNode() else { return }
        showLevelFor(caret)
        let top = list.selectedTopLevelIndices()
        if !top.isEmpty { onUserSelectNodes?(top) }
    }

    private func selectInCurrentLevel(_ i: Int) {
        let n = currentLevelNodes.count
        guard n > 0 else { return }
        let node = currentLevelNodes[max(0, min(i, n - 1))]
        list.selectNode(node)
        showLevelFor(node)
        let top = list.selectedTopLevelIndices()
        if !top.isEmpty { onUserSelectNodes?(top) }
    }

    // flow shows the caret's sibling level; rebuild covers only when the level changes
    private func showLevelFor(_ caret: TPSNode) {
        let parent = caret.parent
        let level = parent?.children ?? list.roots
        if parent !== currentParent {
            currentParent = parent
            setFlowLevel(level)
        }
        let n = level.count
        let idx = level.firstIndex { $0 === caret } ?? 0
        flow.selectedIndex = n > 0 ? max(0, min(idx, n - 1)) : 0
        scrubber.itemCount = n
        scrubber.value = n > 1 ? CGFloat(flow.selectedIndex) / CGFloat(n - 1) : 0; scrubber.needsDisplay = true
    }

    // Finder -> carousel (always top-level): apply root indices + show the root level.
    func selectExternally(_ i: Int) { selectExternallySet(IndexSet(integer: i), active: i) }
    func selectExternallySet(_ set: IndexSet, active: Int) {
        guard !list.roots.isEmpty else { return }
        list.selectRootIndices(set, active: active)
        if currentParent != nil {                     // back to roots from a nested level
            currentParent = nil
            setFlowLevel(list.roots)
        }
        let n = list.roots.count
        let a = (active >= 0 && active < n) ? active : (set.first ?? 0)
        flow.selectedIndex = n > 0 ? max(0, min(a, n - 1)) : 0
        scrubber.itemCount = n
        scrubber.value = n > 1 ? CGFloat(flow.selectedIndex) / CGFloat(n - 1) : 0; scrubber.needsDisplay = true
    }

    // focus the list (blue selection) on open; non-stealing
    func grabFocusIfNeeded() {
        guard let win = window else { return }
        let fr = win.firstResponder
        if let v = fr as? NSView, v.isDescendant(of: self) { return }
        if fr is NSText { return }
        win.makeFirstResponder(list.focusTarget)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let bottom = max(0, bottomInset), top = max(0, topInset)   // Finder's path/status bars + toolbar
        let usableH = max(120, h - top - bottom)
        let flowH = min(CoverFlowGeometry.flowPaneHeight, max(0, usableH - 70))   // FIXED band; list takes the rest
        let listH = max(70, usableH - flowH)
        list.frame = NSRect(x: 0, y: bottom, width: w, height: listH)
        flow.frame = NSRect(x: 0, y: bottom + listH, width: w, height: flowH)
        scrubber.frame = TPSScrubberView.slFrame(in: flow.frame)   // overlays the reflections, like SL's GL overlay
        scrubber.visiblePerSide = CoverFlowGeometry.visiblePerSide(width: w)
    }
}

// Obj-C entry the Finder hook (imagekit.m) calls.
@objc public final class TPSCarousel: NSObject {
    @objc public static func makeView() -> NSView {
        return TPSContainer(frame: NSRect(x: 0, y: 0, width: 640, height: 520))
    }
    private static func c(_ v: NSView) -> TPSContainer? { v as? TPSContainer }

    @objc public static func update(_ container: NSView, items: [TPSItem]) {
        c(container)?.setRoots(items)
    }
    @objc public static func imageCount(_ container: NSView) -> Int { c(container)?.flow.images.count ?? 0 }
    @objc public static func rootCount(_ container: NSView) -> Int { c(container)?.list.roots.count ?? 0 }
    @objc public static func setContentInsetsTop(_ top: CGFloat, bottom: CGFloat, container: NSView) {
        guard let t = c(container), (t.topInset != top || t.bottomInset != bottom) else { return }
        t.topInset = top; t.bottomInset = bottom; t.needsLayout = true
    }
    @objc public static func setSelected(_ container: NSView, index: Int) { c(container)?.selectExternally(index) }
    @objc public static func setSelectedIndices(_ container: NSView, indices: NSIndexSet, active: Int) {
        c(container)?.selectExternallySet(indices as IndexSet, active: active)
    }
    @objc public static func grabFocus(_ container: NSView) { c(container)?.grabFocusIfNeeded() }
    @objc public static func setHiddenToggleHandler(_ container: NSView, handler: @escaping @convention(block) () -> Void) {
        c(container)?.onToggleHidden = { handler() }
    }
    @objc public static func setDroppedHandler(_ container: NSView, handler: @escaping @convention(block) () -> Void) {
        c(container)?.onDroppedIntoFolder = { handler() }
    }
    @objc public static func setActivateHandler(_ container: NSView, handler: @escaping @convention(block) (Int) -> Void) {
        c(container)?.onActivate = { handler($0) }
    }
    @objc public static func setSelectionHandler(_ container: NSView, handler: @escaping @convention(block) (NSIndexSet) -> Void) {
        c(container)?.onUserSelectNodes = { handler($0 as NSIndexSet) }
    }
    // the ⌘4 folder, for drops on the list background; called every sync
    @objc public static func setCurrentFolder(_ container: NSView, url: NSURL?) {
        c(container)?.currentFolderURL = url as URL?
    }
    // forget the item-set signature so the next tps_sync rebuilds (used after a drop adds/removes a file)
    @objc public static func invalidateItems(_ container: NSView) {
        objc_setAssociatedObject(container, "TPS.sig", nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}
