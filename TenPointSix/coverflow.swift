import Cocoa
import QuartzCore
import UniformTypeIdentifiers
import AVFoundation
import QuickLookThumbnailing

private let tpsCacheDir = (getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()) + "/Library/Caches/TenPointSix"

private func tpsLog(_ s: String) {
    guard let d = "\(Int(Date().timeIntervalSince1970)) \(s)\n".data(using: .utf8) else { return }
    let p = tpsCacheDir + "/tenpointsix-debug.log"
    if let fh = FileHandle(forWritingAtPath: p) { fh.seekToEndOfFile(); fh.write(d); try? fh.close() }
    else { try? d.write(to: URL(fileURLWithPath: p)) }
}

// display data for one file/folder (one list row <-> one cover)
@objc public final class TPSItem: NSObject {
    @objc public var icon: NSImage
    @objc public let name: String
    @objc public let modified: String
    @objc public let size: String
    @objc public let kind: String
    @objc public let url: NSURL?
    @objc public let isDir: Bool
    // raw sortable values (the display strings above are formatted and don't sort correctly)
    public let modDate: Date?       // for Date Modified sorting/grouping
    public let sizeBytes: Int64     // for Size sorting (folders = -1)
    var iconKey: NSString?          // tpsIconCache key (path|date|size)
    var thumbPending = false        // showing its type icon until the background thumbnail lands
    var placeholder: NSImage?       // that type icon: a thumbnail far from the selection goes back to it
    var stamp = TPSStamp()          // the file at creation: a refresh keeps the item while it still matches
    lazy var path: String = url?.path ?? ""   // a refresh's lookup key (URL.path costs ~10 µs a call at 20k rows)
    lazy var label: Int = tpsLabel(url as URL?)   // SL's label, read when its row first draws
    @objc public convenience init(icon: NSImage, name: String, modified: String, size: String,
                                  kind: String, url: NSURL?, isDir: Bool) {
        self.init(icon: icon, name: name, modified: modified, size: size, kind: kind,
                  url: url, isDir: isDir, modDate: nil, sizeBytes: isDir ? -1 : 0)
    }
    @objc public init(icon: NSImage, name: String, modified: String, size: String, kind: String,
                      url: NSURL?, isDir: Bool, modDate: Date?, sizeBytes: Int64) {
        self.icon = icon; self.name = name; self.modified = modified; self.size = size; self.kind = kind
        self.url = url; self.isDir = isDir
        self.modDate = modDate; self.sizeBytes = sizeBytes
    }
}

// Dragging out is a plain file-URL drag: Finder's windows and the Desktop then move/copy natively. We don't offer
// .delete, so AppKit never routes it to the Trash (an earlier version recycled on .delete and Trashed Desktop drops).
final class TPSNode: NSObject {
    let item: TPSItem
    weak var parent: TPSNode?
    var children: [TPSNode]?          // nil = not loaded
    var isSection = false           // an Arrange By section-header row (not a file; no disclosure, styled bold)
    init(_ item: TPSItem, parent: TPSNode?) { self.item = item; self.parent = parent }
    var isFolder: Bool { item.isDir && !isSection }
    var url: URL? { item.url as URL? }
}

enum CoverFlowGeometry {
    // Covers scale with the pane (-[IKImageFlowView imageRenderedSize]: height − 103), bottom-anchored on the floor;
    // they're built at coverSize and scaled. The grip sets the pane height; the window never does.
    static let coverSize: CGFloat = 100         // build size of a cover's layers
    static let flowPaneHeight: CGFloat = 180    // default pane height: SL opens new windows at its minimum
    static let floorFromBottom: CGFloat = 88    // SL heightOfInfoSpace: floor line (cover↔reflection) up from the pane bottom
    static let flowMinHeight: CGFloat = 180     // +[TFlowSplitView flowViewMinHeight]
    static let listMinHeight: CGFloat = 128     // -[TBrowserViewController minimumViewSize].height
    static func cover(forPane h: CGFloat) -> CGFloat { max(1, h - infoSpace) }

    // SL constants (binary-verified from sl-imagekit.x86_64)
    static let sideAngle: CGFloat = 60   // SL binary-verified: glRotatef(±60, 0,1,0) @0xc89f4
    private static let quad: CGFloat = 500
    private static let cellMargin: CGFloat = 90
    private static let sideGapWorld: CGFloat = 425     // ±425 side push-out @0x1d1d0c (first side cover at ±515)
    private static let sideDepthWorld: CGFloat = 375
    private static let zScreen: CGFloat = 1.8897352
    private static let m34Coeff: CGFloat = 1.0583493
    private static let infoSpace: CGFloat = 103

    static func s(_ c: CGFloat) -> CGFloat { c / quad }                                    // world→points scale
    static func cameraDZ(_ c: CGFloat) -> CGFloat { 250 * zScreen * (c + infoSpace) / c }  // eye distance (world units)
    static func perspective(_ c: CGFloat) -> CGFloat { -m34Coeff / (c + infoSpace) }       // CATransform3D.m34 (≡ SL's 55.8° fovy)
    static let cellMarginWorld: CGFloat = cellMargin                                      // one cover step along the strip

    struct Placement { let position: CGPoint; let transform: CATransform3D; let zPosition: CGFloat }

    // a cover's slot in SL world units: x along the strip, z depth (0 front, −375 back), rotation in degrees
    struct Layout { var x: CGFloat; var z: CGFloat; var rot: CGFloat }

    // -[IKImageFlowView flowLayout:]: selected flat at index·90; sides pushed out by the gap, back 375, fanned ±60°
    static func slot(_ i: Int, selected sel: Int) -> Layout {
        let x = CGFloat(i) * cellMargin
        if i == sel { return Layout(x: x, z: 0, rot: 0) }
        return i > sel ? Layout(x: x + sideGapWorld, z: -sideDepthWorld, rot: -sideAngle)
                       : Layout(x: x - sideGapWorld, z: -sideDepthWorld, rot: sideAngle)
    }

    // project a world slot through SL's one camera (gluLookAt over the pane centre: vanishing point W/2, H/2) for
    // cover size `c`, scrolled to `offset`. position = the projected anchor; the transform re-centres the perspective
    // on the vanishing point, so side covers widen and rise toward the horizon as in SL.
    static func placement(_ l: Layout, offset: CGFloat, viewSize: CGSize, cover c: CGFloat) -> Placement {
        let s = s(c), d = cameraDZ(c) * s, zp = l.z * s           // eye distance + depth in points (d ≡ 1/|m34|)
        let vx = viewSize.width / 2, vy = viewSize.height / 2
        let ux = (l.x - offset) * s, uy = floorFromBottom - vy, k = d / (d - zp)
        let pos = CGPoint(x: vx + ux * k, y: vy + uy * k)
        var p = CATransform3DIdentity
        p.m34 = perspective(c)
        var t = CATransform3DConcat(p, CATransform3DMakeTranslation(vx - pos.x, vy - pos.y, 0))
        t = CATransform3DTranslate(t, ux, uy, zp)
        t = CATransform3DRotate(t, l.rot * .pi / 180, 0, 1, 0)
        t = CATransform3DScale(t, c / coverSize, c / coverSize, 1)
        // CA orders siblings by zPosition, not depth: nearer (larger z) first, then nearer the centre
        return Placement(position: pos, transform: t, zPosition: 1000 + l.z - abs(l.x - offset) / cellMargin)
    }

    // -[IKImageFlowView countOfVisibleCellsOnEachSide] @0xcb351: the raw count clamped to 8...200
    static func visiblePerSide(width: CGFloat, cover c: CGFloat) -> Int {
        min(200, max(8, Int(floor((250 * width / c - sideGapWorld) / cellMargin))))
    }

    // fogAtLocation: @0xcefab: t = world distance from the scroll offset over the visible half-strip, t² up to 1
    static func fog(_ dx: CGFloat, perSide n: Int) -> Float {
        let t = abs(dx) / ((CGFloat(n) + 0.5) * cellMargin + sideGapWorld)
        return Float(min(1, t * t))
    }
}

func tpsPasteboardItem(for url: URL) -> NSPasteboardItem {
    let item = NSPasteboardItem()
    let abs = url.absoluteString
    item.setString(abs, forType: .fileURL)
    item.setString(abs, forType: .URL)
    item.setString(abs, forType: NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"))
    item.setString(abs, forType: NSPasteboard.PasteboardType("com.apple.finder.node"))
    return item
}

// a row's icon, cached by path + date + size: a refresh only thumbnails new or changed files, and the same object
// lets the carousel keep that cover. Plain files start as their (shared, pre-rendered) type icon; the container
// makes the thumbnail in the background.
let tpsIconCache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 2000; c.totalCostLimit = 256 << 20; return c }()
private var tpsTypeIcons: [String: NSImage] = [:]
private func tpsTypeIcon(_ t: UTType) -> NSImage {
    if let i = tpsTypeIcons[t.identifier] { return i }
    var r = NSRect(x: 0, y: 0, width: 256, height: 256)
    let src = NSWorkspace.shared.icon(for: t)
    let i = src.cgImage(forProposedRect: &r, context: nil, hints: nil).map { NSImage(cgImage: $0, size: NSSize(width: 128, height: 128)) } ?? src
    tpsTypeIcons[t.identifier] = i
    return i
}
func tpsWorkspaceIcon(_ u: URL, size: CGFloat = 128) -> NSImage {
    let ic = NSWorkspace.shared.icon(forFile: u.path)
    ic.size = NSSize(width: size, height: size)
    return ic
}

// one row's item from the file itself (directory listings and Finder's virtual locations alike)
private let tpsItemKeys: [URLResourceKey] = [.contentModificationDateKey, .attributeModificationDateKey, .fileSizeKey, .localizedTypeDescriptionKey, .isDirectoryKey, .contentTypeKey, .localizedNameKey]
private let tpsDateFormat: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f }()
// Finder's own ladder (TDateFormatterController, relative, its list view's rungs), widest first; tpsfinder.m's dates hook gives SL's strings
private let tpsDateRungs = ["longDateTimeFormatter:", "mediumDateTimeFormatter:", "shortDateTimeFormatter:", "shortDateOnlyFormatter:"].map(NSSelectorFromString)
func tpsDateString(_ d: Date, fitting w: CGFloat, font: NSFont?) -> String {
    guard let ctl = (NSClassFromString("TDateFormatterController") as AnyObject?)?.perform(NSSelectorFromString("dateFormatterController"))?.takeUnretainedValue() as? NSObject
    else { return tpsDateFormat.string(from: d) }
    var s = tpsDateFormat.string(from: d)
    for sel in tpsDateRungs where ctl.responds(to: sel) {
        guard let f = unsafeBitCast(ctl.method(for: sel), to: (@convention(c) (AnyObject, Selector, Bool) -> DateFormatter?).self)(ctl, sel, true) else { continue }
        s = f.string(from: d)
        if (s as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 11)]).width <= w { break }
    }
    return s
}
func tpsItem(_ u: URL) -> TPSItem {
    let rv = try? u.resourceValues(forKeys: Set(tpsItemKeys))
    let isDir = rv?.isDirectory ?? false
    let key = "\(u.path)|\(rv?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)|\(rv?.fileSize ?? -1)" as NSString
    var icon = tpsIconCache.object(forKey: key), pending = false, placeholder: NSImage?
    if !isDir, let t = rv?.contentType, tpsThumbable(t) { placeholder = tpsTypeIcon(t) }
    if icon == nil {
        if let p = placeholder { icon = p; pending = true }
        else { let ic = tpsWorkspaceIcon(u); tpsIconCache.setObject(ic, forKey: key); icon = ic }
    }
    let it = TPSItem(icon: icon ?? NSImage(), name: rv?.localizedName ?? u.lastPathComponent,   // display name: Hide extension, localized names
                     modified: rv?.contentModificationDate.map { tpsDateFormat.string(from: $0) } ?? "",
                     size: isDir ? "--" : (rv?.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""),
                     kind: rv?.localizedTypeDescription ?? (isDir ? "Folder" : ""), url: u as NSURL, isDir: isDir,
                     modDate: rv?.contentModificationDate, sizeBytes: isDir ? -1 : Int64(rv?.fileSize ?? 0))
    it.iconKey = key; it.thumbPending = pending; it.placeholder = placeholder; it.stamp = tpsStamp(rv)
    return it
}
// what a refresh checks to keep an item (its date + size, folders -1; ctime catches Hide extension, renames of flags): ~25x cheaper than the item's kind/type lookups
struct TPSStamp: Equatable {
    var mtime = 0.0, ctime = 0.0, size: Int64 = -1
    static func == (a: Self, b: Self) -> Bool { a.size == b.size && abs(a.mtime - b.mtime) < 1e-6 && abs(a.ctime - b.ctime) < 1e-6 }
}
private let tpsStampKeys: Set<URLResourceKey> = [.contentModificationDateKey, .attributeModificationDateKey, .fileSizeKey, .isDirectoryKey]
func tpsStamp(_ rv: URLResourceValues?) -> TPSStamp {
    TPSStamp(mtime: rv?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0, ctime: rv?.attributeModificationDate?.timeIntervalSinceReferenceDate ?? 0,
             size: rv?.isDirectory == true ? -1 : Int64(rv?.fileSize ?? -1))
}
// Finder's items have no listing prefetch: a bare stat()
func tpsStatStamp(_ u: URL) -> TPSStamp {
    var st = stat()
    guard u.withUnsafeFileSystemRepresentation({ $0.map { stat($0, &st) == 0 } ?? false }) else { return TPSStamp() }
    return TPSStamp(mtime: Double(st.st_mtimespec.tv_sec) - 978_307_200 + Double(st.st_mtimespec.tv_nsec) * 1e-9,
                    ctime: Double(st.st_ctimespec.tv_sec) - 978_307_200 + Double(st.st_ctimespec.tv_nsec) * 1e-9,
                    size: st.st_mode & S_IFMT == S_IFDIR ? -1 : st.st_size)
}
func tpsReused(_ pool: [String: TPSItem], _ u: URL, listed: Bool) -> TPSItem? {
    guard let old = pool[u.path] else { return nil }
    return old.stamp == (listed ? tpsStamp(try? u.resourceValues(forKeys: tpsStampKeys)) : tpsStatStamp(u)) ? old : nil
}
func tpsItemsByPath(_ items: [TPSItem]) -> [String: TPSItem] {
    Dictionary(items.compactMap { $0.url == nil ? nil : ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
}
// a re-list prefetches only what the stamp reads: the enumerator looks kind/type up for every entry, kept ones too
func tpsListing(_ dir: URL, hidden: Bool, reuse: [String: TPSItem] = [:]) -> [TPSItem] {
    let kids = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: reuse.isEmpty ? tpsItemKeys : Array(tpsStampKeys),
                                                             options: hidden ? [] : [.skipsHiddenFiles])) ?? []
    return kids.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        .map { tpsReused(reuse, $0, listed: true) ?? tpsItem($0) }
}

// SL's Cover Flow asked Quick Look for every plain file; audio, archives, disk images, aliases and tools keep their icon
private func tpsThumbable(_ t: UTType) -> Bool {
    ![UTType.audio, .archive, .diskImage, .resolvable, .executable].contains { t.conforms(to: $0) }
}
// a cover's thumbnail by type, off the main thread; nil = the Finder icon
func tpsCoverThumb(_ url: URL, size: CGFloat) -> NSImage? {
    let t = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
    if t?.conforms(to: .movie) == true { return tpsMovieFrame(url, size: size) ?? tpsQLThumb(url, size: size) }
    if t?.conforms(to: .image) == true || t?.conforms(to: .pdf) == true { return tpsImageThumb(url, size: size) ?? tpsQLThumb(url, size: size) }
    return tpsQLThumb(url, size: size)
}
// SL's Movie.qlgenerator frame: the keyframe at or before 10 s (over 20 s long) or half the duration, the exact time
// when that keyframe is 0. Quick Look snaps to the nearest keyframe (frame 0 for short clips), so AVFoundation.
func tpsMovieFrame(_ url: URL, size: CGFloat) -> NSImage? {
    let a = AVURLAsset(url: url), g = AVAssetImageGenerator(asset: a)
    g.appliesPreferredTrackTransform = true
    g.maximumSize = CGSize(width: 512, height: 512)
    g.requestedTimeToleranceAfter = .zero
    let d = a.duration.seconds
    guard d.isFinite, d > 0 else { return nil }
    let t = CMTime(seconds: d > 20 ? 10 : d / 2, preferredTimescale: 600)
    func grab() -> (CGImage?, CMTime) {
        let done = DispatchSemaphore(value: 0)
        var r: (CGImage?, CMTime) = (nil, .zero)
        g.generateCGImageAsynchronously(for: t) { cg, at, _ in r = (cg, at); done.signal() }
        done.wait()
        return r
    }
    var (cg, at) = grab()
    if cg != nil, at.seconds == 0 { g.requestedTimeToleranceBefore = .zero; cg = grab().0 ?? cg }
    return cg.flatMap { tpsFit($0, size) }
}
// any other document: Quick Look's raw thumbnail (SL's Cover Flow passed no options: no icon mode, no decoration)
func tpsQLThumb(_ url: URL, size: CGFloat) -> NSImage? {
    let r = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 512, height: 512), scale: 1, representationTypes: .thumbnail)
    let done = DispatchSemaphore(value: 0)
    var out: CGImage?
    QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { rep, _ in out = rep?.cgImage; done.signal() }
    done.wait()
    return out.flatMap { tpsFit($0, size) }
}
private func tpsFit(_ cg: CGImage, _ size: CGFloat) -> NSImage? {
    guard cg.width > 0, cg.height > 0 else { return nil }
    let k = min(size / CGFloat(cg.width), size / CGFloat(cg.height))
    return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) * k, height: CGFloat(cg.height) * k))
}
// an image file's own thumbnail, or a PDF's first page on white (≤512 px; ImageIO / Core Graphics, thread-safe); nil otherwise
func tpsImageThumb(_ url: URL, size: CGFloat) -> NSImage? {
    let thumb: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                  kCGImageSourceThumbnailMaxPixelSize: 512]
    var out: CGImage?
    if let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(src) > 0 {
        out = CGImageSourceCreateThumbnailAtIndex(src, 0, thumb as CFDictionary)
    } else if let page = CGPDFDocument(url as CFURL)?.page(at: 1) {     // ImageIO doesn't read PDF
        let box = page.getBoxRect(.cropBox), k = 512 / max(box.width, box.height, 1)
        let w = max(1, Int(box.width * k)), h = max(1, Int(box.height * k))
        if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: w, height: h), rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(page)
            out = ctx.makeImage()
        }
    }
    return out.flatMap { tpsFit($0, size) }
}
// icon for ghosts: an image file is its own thumbnail, else the workspace icon (NSWorkspace's PNG glyph is blank on
// Sequoia; Finder's iconImageForNode: dies after a cancelled drag)
func tpsFileIcon(for url: URL, size: CGFloat) -> NSImage { tpsImageThumb(url, size: size) ?? tpsWorkspaceIcon(url, size: size) }

// SL's drag ghost: icon + name, ~45% opaque over transparency, not AppKit's opaque thumbnail chip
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

func tpsDraggedURLs(_ info: NSDraggingInfo) -> [URL] {
    let pb = info.draggingPasteboard
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
        return urls.filter { $0.isFileURL }
    }
    if let names = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
        return names.map { URL(fileURLWithPath: $0) }
    }
    return []
}

// Drag-out carries Finder's own TFENodePBWriterForDrag (imagekit.m provides it), so Finder's Desktop/windows take it
// as one of their own drags; the hand-written flavors are only the fallback.
var tpsFinderWriter: ((URL) -> NSPasteboardWriting?)?
var tpsLabelDrawer: ((NSView, NSRect, Int) -> Void)?    // tpsfinder.m's list-view label (CoreUI's StyledRects Label)
// SL's label: the newest colour tag, in Finder's numbers (1 gray … 7 orange) - the tags xattr's last "name\ncolour";
// no tags (absent or empty xattr) = the legacy FinderInfo label, as CoreServices' tag names report it
private let tpsTagsKey = "com.apple.metadata:_kMDItemUserTags"
private let tpsStockColour = ["gray": 1, "grey": 1, "green": 2, "purple": 3, "blue": 4, "yellow": 5, "red": 6, "orange": 7]
private func tpsTagColour(_ t: String) -> Int {
    if let i = t.lastIndex(of: "\n") { let c = Int(t[t.index(after: i)...]) ?? 0; return (1...7).contains(c) ? c : 0 }
    return tpsStockColour[t.lowercased()] ?? 0
}
private func tpsTags(_ p: String) -> [String]? {
    let n = getxattr(p, tpsTagsKey, nil, 0, 0, XATTR_NOFOLLOW)
    guard n >= 0 else { return nil }
    var d = Data(count: n)
    guard n == 0 || d.withUnsafeMutableBytes({ getxattr(p, tpsTagsKey, $0.baseAddress, n, 0, XATTR_NOFOLLOW) }) == n else { return nil }
    return (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String] ?? []
}
func tpsLabel(_ u: URL?) -> Int {
    guard let u, u.isFileURL else { return 0 }
    guard let tags = tpsTags(u.path), !tags.isEmpty else {
        var v = u; v.removeCachedResourceValue(forKey: .labelNumberKey)
        return (try? v.resourceValues(forKeys: [.labelNumberKey]))?.labelNumber ?? 0
    }
    return tags.reversed().lazy.map(tpsTagColour).first { $0 > 0 } ?? 0
}
// SL's single label as tags: every colour tag goes, `colour`'s (0 = none) is added under the user's name for it, colourless
// tags stay; the legacy FinderInfo label mirrors it, as DesktopServices' NodeSetTagsAndAttributes does
func tpsSetLabel(_ u: URL, _ colour: Int) -> Bool {
    var tags = (tpsTags(u.path) ?? []).filter { tpsTagColour($0) == 0 }
    if (1...7).contains(colour) {
        let stock = ["", "Gray", "Green", "Purple", "Blue", "Yellow", "Red", "Orange"][colour]
        let fav = UserDefaults.standard.stringArray(forKey: "FavoriteTagNames")?.first { tpsStockColour[$0.lowercased()] == colour }
        tags.append("\(fav ?? stock)\n\(colour)")
    }
    let ok: Bool
    if tags.isEmpty { ok = removexattr(u.path, tpsTagsKey, XATTR_NOFOLLOW) == 0 || errno == ENOATTR }
    else if let d = try? PropertyListSerialization.data(fromPropertyList: tags, format: .binary, options: 0) {
        ok = d.withUnsafeBytes { setxattr(u.path, tpsTagsKey, $0.baseAddress, d.count, 0, XATTR_NOFOLLOW) } == 0
    } else { ok = false }
    var v = u; v.removeCachedResourceValue(forKey: .labelNumberKey)
    if ok, ((try? v.resourceValues(forKeys: [.labelNumberKey]))?.labelNumber ?? 0) != colour { try? (u as NSURL).setResourceValue(colour, forKey: .labelNumberKey) }
    return ok
}
// Cover Flow's list draws SL's labels as list view does (SL TListView -drawRow:clipRect:): a capsule from 8.5 left of the triangle's
// centre to the last column's end, the row's height less 1; selected, a 17-pt disc there instead
final class TPSLabelRowView: NSTableRowView {
    private func label(disc: Bool) {
        guard let ov = superview as? NSOutlineView, let draw = tpsLabelDrawer else { return }
        let row = ov.row(for: self)
        guard row >= 0, let n = (ov.item(atRow: row) as? TPSNode)?.item.label, n > 0 else { return }
        let rr = ov.rect(ofRow: row), oc = ov.tableColumns.firstIndex { $0 === ov.outlineTableColumn } ?? 0
        let x = ov.frameOfCell(atColumn: oc, row: row).minX - 22    // centred on TPSOutline's triangle, 13.5 left of the name cell
        let last = ov.tableColumns.lastIndex { !$0.isHidden }, end = last.map { ov.rect(ofColumn: $0).maxX } ?? rr.maxX
        let h = rr.height - 1, d = min(h, 17)
        let r = disc ? NSRect(x: x, y: rr.minY + (h - d) / 2, width: d, height: d) : NSRect(x: x, y: rr.minY, width: end - x, height: h)
        draw(self, convert(r, from: ov), n)
    }
    override func drawBackground(in r: NSRect) { super.drawBackground(in: r); if !isSelected { label(disc: false) } }
    override func drawSelection(in r: NSRect) {     // list view's lv_band: 18 of the 19 pt, #3875d7 focused, #d4d4d4 otherwise
        let c: UInt32 = isEmphasized ? 0x3875d7 : 0xd4d4d4, h = min(18, bounds.height)
        NSColor(srgbRed: CGFloat(c >> 16) / 255, green: CGFloat(c >> 8 & 255) / 255, blue: CGFloat(c & 255) / 255, alpha: 1).setFill()
        NSRect(x: 0, y: isFlipped ? 0 : bounds.height - h, width: bounds.width, height: h).fill()
        label(disc: true)
    }
}
func tpsDragWriter(for url: URL) -> NSPasteboardWriting { tpsFinderWriter?(url) ?? tpsPasteboardItem(for: url) }

// Finder's drag-source masks (sub_10069ee8c): everything inside Finder (its destinations pick move/copy/alias from
// volume + modifiers), copy|link|generic|move|delete outside (delete = the Dock's Trash; the source then trashes)
func tpsDragMask(_ context: NSDraggingContext) -> NSDragOperation {
    context == .withinApplication ? .every : [.copy, .link, .generic, .move, .delete]
}

// Finder's per-node actions the overlay asks for (imagekit.m): open with double-click semantics (⌘/⌥ included),
// move to Trash (a drag dropped on the Dock's Trash), spring-load a folder while dragging
enum TPSNodeAction: Int { case open, trash, spring }

private func tpsSamePath(_ a: URL, _ b: URL) -> Bool { a.standardizedFileURL.path == b.standardizedFileURL.path }

// phases of Finder's drop lifecycle the list drives (imagekit.m maps them onto TDragAndDrop via the browser VC)
enum TPSDropPhase: Int { case enter, update, perform, exit, end }

// the 3-D cover carousel: per-cover layers (icon + reflection + fog) on black, plus the filename label
final class TPSCoverFlowView: NSView, NSDraggingSource {
    var images: [NSImage] = [] { didSet { if !reordering { rebuild() } } }
    @objc var names: [String] = []
    var urls: [URL?] = []
    @objc var selectedIndex = 0 { didSet { if oldValue != selectedIndex { selectionChanged(from: oldValue) } } }
    @objc private(set) var offset: CGFloat = 0                     // scroll position, world units (index·90)
    private var reordering = false
    private var layouts: [CoverFlowGeometry.Layout] = []           // each cover's current (animated) slot
    private var covers: [CALayer?] = []           // one slot per item; a layer only near the selection (thousands of items)
    private var nameLayer: CATextLayer?

    override init(frame: NSRect) { super.init(frame: frame); setup() }
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true                               // SL's GL viewport: the 8-per-side minimum runs past the pane
        layer?.backgroundColor = NSColor.black.cgColor     // SL clears to pure black (also its fog colour)
        let nl = CATextLayer()
        nl.alignmentMode = .center
        nl.foregroundColor = NSColor.white.cgColor
        nl.fontSize = 13
        nl.truncationMode = .middle
        nl.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        nl.zPosition = 2000
        layer?.addSublayer(nl); nameLayer = nl
        let gr = CALayer()                  // SL's grip (IKImageFlowView splitterFrame): ImageKit's own art, still shipped
        gr.name = "splitter"
        gr.contents = Bundle(path: "/System/Library/Frameworks/Quartz.framework/Frameworks/ImageKit.framework")?
            .image(forResource: "IKFlowViewSplitter")
        gr.magnificationFilter = .nearest
        gr.zPosition = 2000
        layer?.addSublayer(gr); grip = gr
    }
    private var grip: CALayer?

    override func layout() { super.layout(); positionAll() }

    // The item list changed in place (a re-sort, a folder disclosed or closed). SL reloads and animates to the new
    // selected index: the new list is laid out where the carousel stands, then the selection transition navigates
    // to the item's new place - next if it moved later, previous if earlier. Covers are reused by URL.
    // anchored (a refresh: the folder or Finder's query changed): the selected item stays where it stands, the rest re-slot.
    func update(images: [NSImage], names: [String], urls: [URL?], selecting new: Int, anchored: Bool = false) {
        let key = { (u: URL?) in u?.path ?? "" }
        var pool: [String: [(CALayer, NSImage?)]] = [:]
        for (i, u) in self.urls.enumerated() where i < covers.count {
            if let c = covers[i] { pool[key(u), default: []].append((c, i < self.images.count ? self.images[i] : nil)) }
        }
        covers = Array(repeating: nil, count: urls.count)
        if !pool.isEmpty {     // only slots near where it's drawn next can keep a cover (positionAll drops the rest)
            let r = keepRadius + 1, c = anchored ? new : Int(offset / CoverFlowGeometry.cellMarginWorld)
            for i in stride(from: max(0, c - r), through: min(urls.count - 1, c + r), by: 1) {
                if let (cv, img) = pool[key(urls[i])]?.first, img === images[i] { pool[key(urls[i])]?.removeFirst(); covers[i] = cv }
            }
        }
        pool.values.joined().forEach { $0.0.removeFromSuperlayer() }
        self.names = names; self.urls = urls
        reordering = true; self.images = images; reordering = false
        if anchored {
            let target = max(0, min(new, covers.count - 1)), s = snapNextSelection, moved = target != selectedIndex
            snapNextSelection = true; selectedIndex = target; snapNextSelection = s
            if !moved { snap() }
            return
        }
        let at = min(selectedIndex, max(0, covers.count - 1))
        flips.removeAll()
        layouts = covers.indices.map { CoverFlowGeometry.slot($0, selected: at) }
        positionAll()
        selectedIndex = max(0, min(new, covers.count - 1))
    }

    // a thumbnail landed: replace that cover where it stands
    func setImage(_ img: NSImage, at i: Int) {
        guard i < covers.count, i < images.count else { return }
        guard let old = covers[i] else { reordering = true; images[i] = img; reordering = false; return }   // made when it comes near
        let c = makeCover(img, side: CoverFlowGeometry.coverSize)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        c.position = old.position; c.transform = old.transform; c.zPosition = old.zPosition; c.isHidden = old.isHidden
        c.sublayers?.first { $0.name == "fog" }?.opacity = old.sublayers?.first { $0.name == "fog" }?.opacity ?? 0
        layer?.replaceSublayer(old, with: c)
        CATransaction.commit()
        covers[i] = c
        reordering = true; images[i] = img; reordering = false
    }

    private func rebuild() {
        covers.forEach { $0?.removeFromSuperlayer() }
        covers = Array(repeating: nil, count: images.count)
        snapNextSelection = true          // a new level's selection (set this same turn) lands without a transition
        DispatchQueue.main.async { [weak self] in self?.snapNextSelection = false }
        if selectedIndex >= images.count { selectedIndex = max(0, images.count - 1) }
        snap()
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
    private let trimmed = NSMapTable<NSImage, NSImage>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private func makeCover(_ raw: NSImage, side: CGFloat) -> CALayer {
        let img = trimmed.object(forKey: raw) ?? { let t = trimToOpaque(raw); trimmed.setObject(t, forKey: raw); return t }()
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
        let fade = CAGradientLayer()        // darken the mirror INTO the floor: SL reflection = 0.4·(1 − depth/cover)
        fade.frame = reflContainer.bounds
        fade.colors = [NSColor.black.withAlphaComponent(0.6).cgColor, NSColor.black.cgColor]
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

    // covers stay built this far from the centre (visible ones + 12); thumbnails are worth decoding in the same range
    var keepRadius: Int { CoverFlowGeometry.visiblePerSide(width: bounds.width, cover: CoverFlowGeometry.cover(forPane: bounds.height)) + 12 }
    var isMoving: Bool { motionTimer != nil }
    private(set) var lastScroll: CFTimeInterval = 0

    private func positionAll() {
        layer?.sublayerTransform = CATransform3DIdentity   // perspective is per-cover now
        let w = bounds.width
        let c = CoverFlowGeometry.cover(forPane: bounds.height)
        let visPerSide = CoverFlowGeometry.visiblePerSide(width: w, cover: c)
        // disable implicit CA animations: we drive position/transform every frame ourselves, so any CA ease on
        // top would smear the glide and override our timing (making every easing feel identical). Drive directly.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let mid = offset / CoverFlowGeometry.cellMarginWorld
        for i in covers.indices where covers[i] != nil {
            let d = abs(CGFloat(i) - mid)
            if d > CGFloat(visPerSide) + 12 { covers[i]?.removeFromSuperlayer(); covers[i] = nil }   // far away: drop it
            else if d > CGFloat(visPerSide) + 2 { covers[i]?.isHidden = true }    // kept but not placed below: no stale slot
        }
        let lo = max(0, Int(floor(mid)) - visPerSide - 2), hi = min(min(covers.count, layouts.count) - 1, Int(ceil(mid)) + visPerSide + 2)
        for i in stride(from: lo, through: hi, by: 1) {                          // empty when there's nothing to show
            let cover: CALayer
            if let c = covers[i] { cover = c } else {
                guard i < images.count else { continue }
                cover = makeCover(images[i], side: CoverFlowGeometry.coverSize); layer?.addSublayer(cover); covers[i] = cover
            }
            cover.isHidden = abs(CGFloat(i) - mid) > CGFloat(visPerSide) + 0.5
            let p = CoverFlowGeometry.placement(layouts[i], offset: offset, viewSize: bounds.size, cover: c)
            cover.position = p.position; cover.transform = p.transform; cover.zPosition = p.zPosition
            cover.sublayers?.first { $0.name == "fog" }?.opacity = CoverFlowGeometry.fog(layouts[i].x - offset, perSide: visPerSide)
        }
        if let g = grip, let img = g.contents as? NSImage {
            g.frame = CGRect(x: floor((w - img.size.width) * 0.5), y: 5, width: img.size.width, height: img.size.height)
        }
        if let nl = nameLayer {
            CATransaction.setDisableActions(true)
            nl.string = (selectedIndex >= 0 && selectedIndex < names.count) ? names[selectedIndex] : ""
            nl.frame = CGRect(x: 8, y: CoverFlowGeometry.floorFromBottom - 24, width: max(0, w - 16), height: 18)
        }
        CATransaction.commit()
    }

    var onSelect: ((Int) -> Void)?
    var onActivate: ((Int, NSEvent.ModifierFlags) -> Void)?   // double-click: index + the click's modifiers
    private var scrollAccum: CGFloat = 0

    // SL's selection transition: two animations ticked together at 60 Hz by IKAnimationManager's NSTimer (common modes,
    // no dt compensation - every constant is per tick). scroll = _scrollingAnimationCallback @0xdc818 moves the offset;
    // flip = IKImageFlowFlipAnimation animates each cover between the old and new selection into its new slot.
    private struct Flip { let from: CoverFlowGeometry.Layout; let to: CoverFlowGeometry.Layout; var start: CFTimeInterval? }
    private var flips: [Int: Flip] = [:]
    private var scrollTarget: CGFloat = 0, scrollSpeed: CGFloat = 0, scrollStart: CFTimeInterval = 0, scrollDist: CGFloat = 0
    private var motionTimer: Timer?
    private var snapNextSelection = false

    // IKTimingFunctionSolve = UnitBezier: Newton–Raphson on x(t) (≤8 steps), bisection fallback, then y(t)
    private static func unitBezier(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat) -> CGFloat {
        let cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx
        let cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by
        let sampleX = { (t: CGFloat) in ((ax * t + bx) * t + cx) * t }
        var t = x
        for _ in 0..<8 {
            let err = sampleX(t) - x
            if abs(err) < 1e-6 { return ((ay * t + by) * t + cy) * t }
            let slope = (3 * ax * t + 2 * bx) * t + cx
            if abs(slope) < 1e-6 { break }
            t -= err / slope
        }
        var lo: CGFloat = 0, hi: CGFloat = 1
        t = min(1, max(0, x))
        while hi - lo > 1e-7 {
            let v = sampleX(t)
            if abs(v - x) < 1e-6 { break }
            if x > v { lo = t } else { hi = t }
            t = (lo + hi) / 2
        }
        return ((ay * t + by) * t + cy) * t
    }

    // IKFlipRotationAnimationTab {a, b, p1, p2}: (t/a)^p1 up to b by time a, then a steep ^p2 ease-out to 1
    private static func flipRotation(_ t: CGFloat) -> CGFloat {
        let a: CGFloat = 0.057789, b: CGFloat = 0.48995, p1: CGFloat = 1.55779, p2: CGFloat = 20
        if t >= 1 { return 1 }
        if t < a { return b * pow(t / a, p1) }
        return b + (1 - b) * (1 - pow(1 - (t - a) / (1 - a), p2))
    }

    private func snap() {
        motionTimer?.invalidate(); motionTimer = nil
        flips.removeAll()
        layouts = (0..<covers.count).map { CoverFlowGeometry.slot($0, selected: selectedIndex) }
        offset = CGFloat(selectedIndex) * CoverFlowGeometry.cellMarginWorld
        scrollTarget = offset; scrollSpeed = 0
        positionAll()
    }

    // -[IKImageFlowView setSelectedIndex:] @0xd0366
    private func selectionChanged(from old: Int) {
        guard !snapNextSelection, !covers.isEmpty, layouts.count == covers.count else { snap(); return }
        let new = selectedIndex
        scrollTarget = CGFloat(new) * CoverFlowGeometry.cellMarginWorld   // scrollSpeed deliberately carries over
        scrollStart = CACurrentMediaTime()
        scrollDist = abs(scrollTarget - offset)
        let lo = min(old, new), hi = max(old, new), n = hi - lo + 1
        let first = max(0, lo), last = min(covers.count - 1, hi)
        if first <= last {
            for i in first...last {
                let to = CoverFlowGeometry.slot(i, selected: new)
                if n > 100 && i >= lo + 50 && i < hi - 49 { flips[i] = nil; layouts[i] = to; continue }   // SL flips 50 at each end
                flips[i] = Flip(from: layouts[i], to: to, start: nil)
            }
        }
        if motionTimer == nil {
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)                  // keeps ticking during tracking, as SL's does
            motionTimer = t
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let scrolling = stepScroll(now)
        for (i, f) in flips where i < layouts.count {
            if f.start == nil { flips[i]?.start = now }            // an IKAnimationGroup clocks from its first tick
            let t = min(1, CGFloat(now - (f.start ?? now)) / 1.0)  // IKAnimationDurationKey 1.0; velocity curve 1 = linear
            let p = Self.unitBezier(0.198492, 0.595477, 0, 0.997487, t)   // IKFlipPositionAnimationTab → x, z
            let r = Self.flipRotation(t)                                  // → rotation
            layouts[i] = .init(x: f.from.x + (f.to.x - f.from.x) * p, z: f.from.z + (f.to.z - f.from.z) * p,
                               rot: f.from.rot + (f.to.rot - f.from.rot) * r)
            if t >= 1 { flips[i] = nil }
        }
        positionAll()
        if !scrolling && flips.isEmpty { motionTimer?.invalidate(); motionTimer = nil }
    }

    // _scrollingAnimationCallback, constants verbatim (world units per tick)
    private func stepScroll(_ now: CFTimeInterval) -> Bool {
        if offset == scrollTarget { return false }               // → stopScrollingAnimation
        var diff = abs(offset - scrollTarget)
        if diff > 25000 {                                        // teleport to the edge of the 25000 zone
            offset = scrollTarget + (offset > scrollTarget ? 25000 : -25000)
            scrollDist = 25000; diff = 25000
        }
        scrollSpeed = min(scrollSpeed + 100, 750)
        if diff <= 6000 {
            let quad = min((diff / 6000) * (diff / 6000) * 750, diff)    // IKAccelerateTime(x) = x²
            scrollSpeed = max(min(100, diff * 0.1), min(scrollSpeed, quad))
        }
        let el = now - scrollStart
        if el > 0 {                                              // IKScrollAnimationCurve as a minimum-progress schedule
            let shave = el >= 2 ? 0 : (1 - Self.unitBezier(0.072864, 0.876884, 0, 0.997487, CGFloat(el) * 0.5)) * scrollDist
            if diff > shave { scrollSpeed = max(diff - shave, scrollSpeed) }
        }
        if scrollSpeed >= diff { offset = scrollTarget }         // lands exactly (speed never exceeds diff)
        else { offset += scrollTarget > offset ? scrollSpeed : -scrollSpeed }
        return true
    }

    override var acceptsFirstResponder: Bool { false }   // keep the list focused (blue selection)

    private func step(_ delta: Int) {
        guard !images.isEmpty else { return }
        let next = max(0, min(selectedIndex + delta, images.count - 1))
        if next != selectedIndex { selectedIndex = next; onSelect?(next) }
    }

    override func scrollWheel(with e: NSEvent) {
        lastScroll = CACurrentMediaTime()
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

    // SL picks through its GL camera: the topmost cover whose projected image+mirror quad holds the point, else the nearest column
    private func coverIndex(at e: NSEvent) -> Int {
        let p = convert(e.locationInWindow, from: nil)
        var best = selectedIndex, bestD = CGFloat.greatestFiniteMagnitude
        let shown = covers.indices.filter { covers[$0]?.isHidden == false }.sorted { covers[$0]!.zPosition > covers[$1]!.zPosition }
        for i in shown {
            let c = covers[i]!, q = projected(c, c.sublayers?.first { $0.name == "fog" }?.frame ?? c.bounds)
            let s = (0..<4).map { k -> CGFloat in let a = q[k], b = q[(k + 1) % 4]; return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) }
            if s.allSatisfy({ $0 >= 0 }) || s.allSatisfy({ $0 <= 0 }) { return i }
            let d = max(q.map(\.x).min()! - p.x, p.x - q.map(\.x).max()!, 0)
            if d < bestD { bestD = d; best = i }
        }
        return best
    }

    // r (in cover c) through c's 3-D transform: its four corners in this view
    private func projected(_ c: CALayer, _ r: CGRect) -> [CGPoint] {
        let t = c.transform, ax = c.anchorPoint.x * c.bounds.width, ay = c.anchorPoint.y * c.bounds.height
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { v -> CGPoint in
            let x = v.x - ax, y = v.y - ay, w = x * t.m14 + y * t.m24 + t.m44
            return CGPoint(x: c.position.x + (x * t.m11 + y * t.m21 + t.m41) / w, y: c.position.y + (x * t.m12 + y * t.m22 + t.m42) / w)
        }
    }

    private static var zoomMisses = 0
    private func zoomMiss(_ url: URL, _ why: String) -> (NSRect, NSImage)? {
        if TPSCoverFlowView.zoomMisses < 40 {
            TPSCoverFlowView.zoomMisses += 1
            let sel = selectedIndex < urls.count ? urls[selectedIndex]?.lastPathComponent ?? "nil" : "none"
            tpsLog("zoom: cover miss for \(url.path) (\(why); selected \(selectedIndex) \(sel), \(covers.count) covers)")
        }
        return nil
    }
    func zoomSource(for url: URL) -> (NSRect, NSImage)? {
        guard let win = window, !isHiddenOrHasHiddenAncestor else { return zoomMiss(url, "hidden") }
        let match: (URL?) -> Bool = { $0.map { tpsSamePath($0, url) } ?? false }
        guard let i = selectedIndex < urls.count && match(urls[selectedIndex]) ? selectedIndex : urls.firstIndex(where: match) else { return zoomMiss(url, "no cover") }
        guard i < covers.count, let c = covers[i], !c.isHidden else { return zoomMiss(url, "cover \(i) not built") }
        guard let il = c.sublayers?.first, let any = il.contents, CFGetTypeID(any as CFTypeRef) == CGImage.typeID else { return zoomMiss(url, "cover \(i) has no image") }
        let q = projected(c, il.frame), xs = q.map(\.x), ys = q.map(\.y)
        let r = NSRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        guard r.width > 0, r.height > 0, bounds.intersects(r) else { return zoomMiss(url, "cover \(i) off screen") }
        return (win.convertToScreen(convert(r, to: nil)), NSImage(cgImage: any as! CGImage, size: .zero))
    }

    override func mouseDown(with e: NSEvent) {
        guard !covers.isEmpty else { return }
        let best = coverIndex(at: e)
        if e.clickCount >= 2 { dragDown = nil; selectedIndex = best; onSelect?(best); onActivate?(best, e.modifierFlags); return }
        if best != selectedIndex { selectedIndex = best; onSelect?(best) }
        dragDown = e
    }

    // right-click selects the cover (SL 10.6 did), then shows Finder's own context menu; Bool = folder background
    var onContextMenu: ((NSEvent, Bool) -> NSMenu?)?
    override func menu(for e: NSEvent) -> NSMenu? {
        guard !covers.isEmpty else { return onContextMenu?(e, true) }
        let i = coverIndex(at: e)
        if i != selectedIndex { selectedIndex = i; onSelect?(i) }
        return onContextMenu?(e, false)
    }

    override func mouseDragged(with e: NSEvent) {
        guard let down = dragDown else { return }
        let p0 = convert(down.locationInWindow, from: nil), p = convert(e.locationInWindow, from: nil)
        guard hypot(p.x - p0.x, p.y - p0.y) >= 4 else { return }
        dragDown = nil
        let i = selectedIndex
        guard i >= 0, i < images.count, i < urls.count, let url = urls[i] else { return }
        draggedURL = url
        let item = NSDraggingItem(pasteboardWriter: tpsDragWriter(for: url))
        let ghost = tpsDragGhost(url: url, name: i < names.count ? names[i] : url.lastPathComponent, iconSize: 96)
        item.setDraggingFrame(NSRect(x: p.x - ghost.size.width / 2, y: p.y - ghost.size.height / 2,
                                     width: ghost.size.width, height: ghost.size.height), contents: ghost)
        beginDraggingSession(with: [item], event: e, source: self)
    }

    override func mouseUp(with e: NSEvent) { dragDown = nil }

    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        tpsDragMask(context)
    }
    // exactly .delete = dropped on the Dock's Trash, which leaves the trashing to the source (Finder does the same)
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation op: NSDragOperation) {
        if op == .delete, let u = draggedURL { onTrash?([u]) }
        draggedURL = nil
        onDraggedOut?()
    }
    var onDraggedOut: (() -> Void)?
    var onTrash: (([URL]) -> Void)?
    private var draggedURL: URL?
    var currentFolderURL: URL?

    // force click / three-finger tap ("Look up"): Quick Look the cover under the pointer, like Finder's icons
    var onQuickLook: (() -> Void)?
    override func quickLook(with e: NSEvent) {
        guard !covers.isEmpty else { return }
        let i = coverIndex(at: e)
        if i != selectedIndex { selectedIndex = i; onSelect?(i) }
        onQuickLook?()
    }

    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 123: step(-1)
        case 124: step(1)
        case 36, 76: onActivate?(selectedIndex, e.modifierFlags)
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

    @objc var value: CGFloat = 0 { didSet { value = min(1, max(0, value)); if value != oldValue { needsDisplay = true } } }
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
    var isTracking: Bool { clicked != 0 }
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
        if newWindow == nil { pauseRepeat(); clicked = 0; pushed = 0 }   // no mouse-up comes after a view switch mid-drag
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

// SL disclosure triangle: CoreUI's disclosuretriangle art (Get Info's set), #989898 in rows, white when selected.
// Pressed = SL's pressed art (black 75% / white 60%). Only a click animates: three pressed tween frames, the end state
// still pressed for two beats, then plain (VM recording 2026-12-09). ←/→ and expandItem: do NOT animate; setExpanded
// keeps the visual state in sync without animating (reloads, drops, arrow-key expansion in other views).
@objc(TPSDisclosureButton) public final class TPSDisclosureButton: NSButton {
    private static let beat = 0.035                  // Get Info's tween beat (tpsfinder.m kTween)
    private var isExpanded = false, animStart: CFTimeInterval?
    private var animTimer: Timer?
    var isPressed = false {   // SL: the triangle goes darker while the mouse is held on it
        didSet { if isPressed != oldValue { needsDisplay = true } }
    }

    // SL: the triangle darkens while the mouse is held on it (before the click's rotation)
    public override func mouseDown(with e: NSEvent) { isPressed = true; super.mouseDown(with: e); isPressed = false }   // NSButton tracks through the up
    public override func mouseUp(with e: NSEvent) { isPressed = false; super.mouseUp(with: e) }

    // SL: only a click animates. Called by the outline on a click-driven toggle.
    @objc public func animateToggle(to expanded: Bool) {
        isExpanded = expanded
        animStart = CACurrentMediaTime()
        animTimer?.invalidate()
        animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let s = self else { t.invalidate(); return }
            if CACurrentMediaTime() - (s.animStart ?? 0) >= 5 * Self.beat { t.invalidate(); s.animTimer = nil; s.animStart = nil }
            s.needsDisplay = true
        }
        needsDisplay = true
    }

    // no animation: used when the row's expansion state is read (arrow keys, reload, drops)
    func setExpanded(_ expanded: Bool, animate: Bool) {
        if animate { animateToggle(to: expanded); return }
        isExpanded = expanded; animTimer?.invalidate(); animTimer = nil; animStart = nil; needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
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
        var shape = expanded ? "open" : "close", pressed = isPressed
        if let start = animStart {
            let k = Int((CACurrentMediaTime() - start) / Self.beat)
            pressed = pressed || k < 5
            if k < 3 { shape = "tween\(expanded ? k + 1 : 3 - k)" }
        }
        let white = selected && emphasized, tween = shape.hasPrefix("tween")
        let name = "disclosure-" + (pressed && tween ? "pressed-" : "") + shape + (pressed && !tween ? "-pressed" : "") + (white ? "-white" : "")
        guard let img = TPSCarousel.pixelArt(name), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = NSRect(x: floor(bounds.midX - 6.5), y: floor(bounds.midY - 6.5), width: 13, height: 13)
        let tint = !white && !pressed                // rows draw the plain art in #989898, not its #868686
        if tint { ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                 hints: [.interpolation: NSImageInterpolation.none.rawValue])
        if tint { NSColor(srgbRed: 152/255.0, green: 152/255.0, blue: 152/255.0, alpha: 1).setFill(); r.fill(using: .sourceAtop); ctx.endTransparencyLayer() }
    }
}

// SL's list-header art: 10.6 CoreUI ArtFile.bin pieces in TenPointSix.bundle.
// Cells 29×17 Generic RGB: 1px left edge | 27 fill | 1px right edge. Arrows 19×17: black + alpha, right-aligned.
private let tpsBundle = Bundle(path: ProcessInfo.processInfo.environment["TPS_BUNDLE"] ?? "/private/var/ammonia/core/tweaks/TenPointSix.bundle")
private var tpsArtCache: [String: NSImage?] = [:]
// a piece of the bundle's art, optionally cropped (pixel rect, origin top-left), cached including misses
func tpsArt(_ name: String, _ crop: CGRect? = nil) -> NSImage? {
    let key = "\(name)@\(crop.map { "\($0)" } ?? "")"
    if let hit = tpsArtCache[key] { return hit }
    let data = tpsBundle?.url(forResource: name, withExtension: "png").flatMap { try? Data(contentsOf: $0) }
    let cg = data.flatMap { NSBitmapImageRep(data: $0)?.cgImage }
    let img = cg.flatMap { crop.map($0.cropping) ?? $0 }.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    tpsArtCache[key] = img
    return img
}
private func tpsHeaderArt(_ piece: String, x: Int, w: Int) -> NSImage? {
    tpsArt("listheader-\(piece)", CGRect(x: x, y: 0, width: w, height: 17))
}

// one SL header cell: the piece's fill, then its own right edge (SL draws no left edges). The sorted cell's arrow is
// composited over the drawn fill like CoreUI does (the ArtFile's pre-baked arrow cells come out lighter than SL).
private func tpsDrawHeaderCell(_ r: NSRect, _ piece: String, arrow: String? = nil) {
    NSGraphicsContext.current?.imageInterpolation = .none
    func blit(_ img: NSImage?, _ x: CGFloat, _ w: CGFloat) {
        img?.draw(in: NSRect(x: x, y: r.minY, width: w, height: 17), from: .zero, operation: .sourceOver, fraction: 1,
                  respectFlipped: true, hints: nil)
    }
    blit(tpsHeaderArt(piece, x: 14, w: 1), r.minX, r.width - 1)
    blit(tpsHeaderArt(piece, x: 28, w: 1), r.maxX - 1, 1)
    if let a = arrow { blit(tpsHeaderArt(a, x: 0, w: 18), r.maxX - 18, 18) }   // SL: ink centred 8 left of the edge pixel; column 18 is empty
}

// SL's column header: only the sorted column is blue (with its ▲/▼), the rest clear; a pressed column darkens.
// Click sorts by the column (again toggles direction); column edges still resize natively.
final class TPSHeaderView: NSTableHeaderView {
    var sortColumn = "name", sortAscending = true
    var onSort: ((String, Bool) -> Void)?
    // SL's header is 17 px (the art's height); AppKit sizes it to 28 through setFrameSize:, not the frame setter
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(NSSize(width: newSize.width, height: 17)) }
    // titles sit on their column's row text (SL): left inset, right inset for Size
    static let titleInset: [String: CGFloat] = ["name": 49, "mod": 13, "size": 11, "kind": 13]
    private var pressed = -1 { didSet { if pressed != oldValue { needsDisplay = true; displayIfNeeded() } } }

    override func draw(_ dirtyRect: NSRect) {
        guard let t = tableView, tpsHeaderArt("clear", x: 14, w: 1) != nil else { return super.draw(dirtyRect) }
        let font = NSFont.systemFont(ofSize: 11)
        var end: CGFloat = 0
        for (i, c) in t.tableColumns.enumerated() {
            let r = headerRect(ofColumn: i), id = c.identifier.rawValue, sorted = id == sortColumn
            let piece = (sorted ? "blue" : "clear") + (i == pressed ? "-pressed" : "")
            tpsDrawHeaderCell(r, piece, arrow: sorted ? "arrow-" + piece + (sortAscending ? "-selectup" : "-selectdown") : nil)
            let para = NSMutableParagraphStyle()
            para.alignment = id == "size" ? .right : .left
            para.lineBreakMode = .byTruncatingTail
            let inset = Self.titleInset[id] ?? 6, lead = id == "size" ? 2 : inset
            let tr = NSRect(x: r.minX + lead, y: 11.5 - font.ascender, width: r.width - inset - 2 - (sorted ? 14 : 0),
                            height: ceil(font.ascender - font.descender))
            (c.title as NSString).draw(in: tr, withAttributes: [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: para])
            end = r.maxX
        }
        if end < bounds.maxX {
            tpsDrawHeaderCell(NSRect(x: end, y: 0, width: bounds.maxX - end, height: bounds.height), "clear")
        }
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil), col = column(at: p)
        guard let t = tableView, col >= 0, abs(headerRect(ofColumn: col).maxX - p.x) > 3,
              col == 0 || abs(headerRect(ofColumn: col - 1).maxX - p.x) > 3 else { return super.mouseDown(with: e) }
        pressed = col
        while let ev = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            pressed = headerRect(ofColumn: col).contains(convert(ev.locationInWindow, from: nil)) ? col : -1
            if ev.type == .leftMouseUp { break }
        }
        guard pressed == col else { return }
        pressed = -1
        let id = t.tableColumns[col].identifier.rawValue
        if id == sortColumn { sortAscending.toggle() } else { sortColumn = id; sortAscending = true }
        needsDisplay = true
        onSort?(sortColumn, sortAscending)
    }
}

// the corner over the vertical scroller: a blank SL header cell
final class TPSHeaderCorner: NSView {
    override func draw(_ dirtyRect: NSRect) { tpsDrawHeaderCell(bounds, "clear") }
}

// SL's Aqua scroll bar: SL's own pixels (TenPointSix.bundle) on HITheme's legacy geometry, which Sequoia's
// HIThemeGetTrackPartBounds still returns: 15 thick, slot 4…L−30, thumb ≥ 26, both arrows at the end (decrement
// L−44…L−16/17, increment the rest). Overlay-incompatible, so the scroll view stays legacy whatever System Settings
// says. Regular size; the knob and page clicks are NSScroller's own, the arrows scroll the enclosing scroll view.
final class TPSLegacyScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { false }
    var gutterArt: String?                  // a browser column's slot when there's nothing to scroll (SL's divider gradient)
    @objc var step = 0                    // standalone (no scroll view): the arrow just held, -1 up / +1 down, while its action is sent
    @objc var dragged = false             // standalone: the action comes from a knob drag (doubleValue is the target)
    private var vertical: Bool { bounds.height > bounds.width }
    private var len: CGFloat { vertical ? bounds.height : bounds.width }
    private var incLen: CGFloat { vertical ? 16 : 17 }
    private var slot: (CGFloat, CGFloat) { (4, max(4, len - 30)) }
    private var hasKnob: Bool { isEnabled && knobProportion > 0 && knobProportion < 1 }
    private var knobSpan: (CGFloat, CGFloat) {
        let (a, b) = slot, s = b - a, k = min(s, max(26, (s * knobProportion).rounded(.up)))
        let p = (a + CGFloat(doubleValue) * (s - k)).rounded()
        return (p, p + k)
    }
    private func axis(_ a: CGFloat, _ b: CGFloat) -> NSRect {
        vertical ? NSRect(x: 0, y: a, width: bounds.width, height: b - a) : NSRect(x: a, y: 0, width: b - a, height: bounds.height)
    }
    override func rect(for part: NSScroller.Part) -> NSRect {
        let (a, b) = slot, (k0, k1) = knobSpan
        switch part {
        case .knob: return hasKnob ? axis(k0, k1) : .zero
        case .knobSlot: return axis(a, b)
        case .decrementPage: return hasKnob ? axis(a, k0) : .zero
        case .incrementPage: return hasKnob ? axis(k1, b) : .zero
        default: return .zero
        }
    }
    // the arrow buttons (AppKit dropped arrow parts): −1 decrement, +1 increment
    private func arrowRect(_ d: CGFloat) -> NSRect { d < 0 ? axis(len - 44, len - incLen) : axis(len - incLen, len) }
    private func arrow(at q: NSPoint) -> CGFloat? {
        if rect(for: .knob).contains(q) { return nil }
        return [-1, 1].first { arrowRect($0).contains(q) }
    }
    override func testPart(_ p: NSPoint) -> NSScroller.Part {
        let q = convert(p, from: nil)
        return arrow(at: q) == nil ? ([.knob, .decrementPage, .incrementPage].first { rect(for: $0).contains(q) } ?? .noPart) : .noPart
    }

    private func blit(_ name: String, _ a: CGFloat, _ b: CGFloat, _ crop: CGRect? = nil) {
        tpsArt(name, crop)?.draw(in: axis(a, b), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    private var pressed: CGFloat = 0 { didSet { if pressed != oldValue { needsDisplay = true } } }   // the held arrow
    // SL's pixels: track = start cap | body | arrow end (= HITheme's buttons),
    // blue stripes fixed to the track (period 16 from offset 2, so they stay put as the knob moves). The rest is SL's
    // -[NSScroller _old_drawKnob] on HIToolbox's pxm# art: both ends from variant k0 % 16, the clear knob's grain from k0+13
    override func draw(_ dirtyRect: NSRect) {
        let v = vertical ? "v" : "h", active = (window?.isKeyWindow ?? false) || (window?.isMainWindow ?? false)
        NSGraphicsContext.current?.imageInterpolation = .none
        if let g = gutterArt, !hasKnob { blit(g, 0, len); return }
        blit("scroller-\(v)-start", 0, 18)
        blit("scroller-\(v)-body", 18, len - 44)
        blit("scroller-\(v)-end\(active ? "" : "-inactive")", len - 44, len)
        if hasKnob, case let (k0, k1) = knobSpan {
            let c = active ? "" : "-clear"
            NSGraphicsContext.saveGraphicsState()
            axis(k0, k1).clip()                      // knobSpan can give k < 26; let the ends overlap
            if k1 - k0 > 26, let tile = tpsArt("scroller-\(v)-stripes\(c)") {
                let n = vertical ? tile.size.height : tile.size.width
                NSGraphicsContext.saveGraphicsState()
                axis(k0 + 13, k1 - 13).clip()
                var p = active ? 2 + 16 * floor((k0 + 3) / 16) : k0 + 13
                while p < k1 { tile.draw(in: axis(p, p + n), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil); p += n }
                NSGraphicsContext.restoreGraphicsState()
            }
            let i = active ? CGFloat(Int(k0) % 16) : 0
            func end(_ e: CGFloat) -> CGRect {      // e 0 = top/left, 1 = bottom/right half of variant i
                vertical ? CGRect(x: 0, y: 26 * i + 13 * e, width: 15, height: 13) : CGRect(x: 13 * e, y: 15 * i, width: 13, height: 15)
            }
            blit("scroller-\(v)-knob\(c)", k0, k0 + 13, end(0))
            blit("scroller-\(v)-knob\(c)", k1 - 13, k1, end(1))
            NSGraphicsContext.restoreGraphicsState()
        }
        if pressed != 0, let art = tpsArt("scroller-arrows-\(v)-pressed") {
            let split = len - 38 + 8 + (vertical ? 14 : 13)       // cap + decrement arrow | increment arrow
            NSGraphicsContext.saveGraphicsState()
            axis(pressed < 0 ? len - 38 : split, pressed < 0 ? split : len).clip()
            art.draw(in: axis(len - 38, len), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func lineStep(_ d: CGFloat) {
        guard let sv = superview as? NSScrollView ?? enclosingScrollView else { step = d < 0 ? -1 : 1; sendAction(action, to: target); step = 0; return }
        let cv = sv.contentView
        var o = cv.bounds.origin
        if vertical { o.y += d * sv.verticalLineScroll * (cv.isFlipped ? 1 : -1) } else { o.x += d * sv.horizontalLineScroll }
        cv.scroll(to: cv.constrainBoundsRect(NSRect(origin: o, size: cv.bounds.size)).origin)
        sv.reflectScrolledClipView(cv)
    }
    private func scroll(toValue v: CGFloat) {
        guard let sv = superview as? NSScrollView ?? enclosingScrollView, let doc = sv.documentView else {
            doubleValue = Double(v); dragged = true; sendAction(action, to: target); dragged = false; return
        }
        let cv = sv.contentView, i = cv.contentInsets, b = cv.bounds
        var o = b.origin
        if vertical {
            let span = doc.frame.height - b.height + i.top + i.bottom
            o.y = cv.isFlipped ? -i.top + v * span : doc.frame.height - b.height + i.top - v * span
        } else {
            o.x = -i.left + v * (doc.frame.width - b.width + i.left + i.right)
        }
        cv.scroll(to: cv.constrainBoundsRect(NSRect(origin: o, size: b.size)).origin)
        sv.reflectScrolledClipView(cv)
    }
    private func dragKnob(_ e: NSEvent) {
        func at(_ ev: NSEvent) -> CGFloat { let p = convert(ev.locationInWindow, from: nil); return vertical ? p.y : p.x }
        let grab = at(e) - knobSpan.0
        while let ev = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let (a, b) = slot, (k0, k1) = knobSpan, room = b - a - (k1 - k0)
            if room > 0 { scroll(toValue: min(1, max(0, (at(ev) - grab - a) / room))) }
            if ev.type == .leftMouseUp { return }
            displayIfNeeded()
        }
    }
    override func mouseDown(with e: NSEvent) {
        let q = convert(e.locationInWindow, from: nil)
        if hasKnob, rect(for: .knob).contains(q) { return dragKnob(e) }
        guard let d = arrow(at: q) else { return super.mouseDown(with: e) }
        let r = arrowRect(d)
        pressed = d; lineStep(d); displayIfNeeded()
        NSEvent.startPeriodicEvents(afterDelay: 0.35, withPeriod: 0.05)
        defer { NSEvent.stopPeriodicEvents(); pressed = 0 }
        var inside = true
        while let ev = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged, .periodic]) {
            if ev.type == .leftMouseUp { return }
            if ev.type == .leftMouseDragged { inside = r.contains(convert(ev.locationInWindow, from: nil)); pressed = inside ? d : 0 }
            else if inside { lineStep(d) }
            displayIfNeeded()
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let names = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification]
        names.forEach { NotificationCenter.default.removeObserver(self, name: $0, object: nil) }
        if let w = window { names.forEach { NotificationCenter.default.addObserver(self, selector: #selector(windowStateChanged), name: $0, object: w) } }
        TPSCarousel.letClicksThrough(self)
    }
    @objc private func windowStateChanged() { needsDisplay = true }
}

private var tpsExemptionKey = 0
// a recognizer's delegate that declines events landing on SL's scroller and hands everything else to the original one
private final class TPSScrollerExemption: NSObject, NSGestureRecognizerDelegate {
    weak var original: NSGestureRecognizerDelegate?
    init(_ o: NSGestureRecognizerDelegate?) { original = o }
    func gestureRecognizer(_ g: NSGestureRecognizer, shouldAttemptToRecognizeWith e: NSEvent) -> Bool {
        var hit = g.view?.window?.contentView?.superview?.hitTest(e.locationInWindow)
        while let h = hit { if h is TPSLegacyScroller || h.className == "TPSHUDButton" { return false }; hit = h.superview }
        return original?.gestureRecognizer?(g, shouldAttemptToRecognizeWith: e) ?? true
    }
    override func responds(to s: Selector!) -> Bool { super.responds(to: s) || (original?.responds(to: s) ?? false) }
    override func forwardingTarget(for s: Selector!) -> Any? { original?.responds(to: s) == true ? original : nil }
}

final class TPSOutline: NSOutlineView {
    var onToggleHidden: (() -> Void)?        // ⇧⌘.

    // SL's ⌘4 Cover Flow: ←/→ navigate the carousel, they do NOT expand/collapse disclosure triangles (only a
    // click expands, with the little rotation). The outline is the focused view, so forward ←/→ to the carousel's
    // step instead of letting them disclose; everything else goes through.
    var onArrowKey: ((Int) -> Void)?
    var onTab: ((Int) -> Void)?              // Finder: Tab / ⇧Tab = next / previous item alphabetically
    // Finder's view keys that aren't menu equivalents, sent as Finder's own commands (the container hands them on)
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        func finder(_ sel: String) { NSApp.sendAction(Selector((sel)), to: nil, from: self) }
        switch event.keyCode {
        case 123: onArrowKey?(-1)
        case 124: onArrowKey?(1)
        case 49 where mods.isEmpty: finder("cmdQuickLook:")
        case 49 where mods == .option: finder("cmdSlideshow:")       // full-screen Quick Look
        case 36 where mods.isEmpty, 76 where mods.isEmpty: finder("cmdRename:")
        case 48 where mods.isEmpty: onTab?(1)
        case 48 where mods == .shift: onTab?(-1)
        default: super.keyDown(with: event)
        }
    }
    // ⌥⌘A clears the list; Finder's own would clear its hidden gallery, which then mirrors back as "select first"
    @objc func cmdDeselectAll(_ sender: Any?) { deselectAll(sender) }

    // right-click selects the row (SL 10.6 did; no Lion-style focus ring), empty space = the folder; Finder's menu
    var onContextMenu: ((NSEvent, Bool) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if r < 0 { deselectAll(nil) }
        else if !selectedRowIndexes.contains(r) { selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false) }
        return onContextMenu?(event, r < 0)
    }

    // where a row's name text sits (Finder: clicking / force clicking the NAME edits it, the icon doesn't)
    func nameTextRect(row r: Int) -> NSRect {
        let col = column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        guard r >= 0, col >= 0, let tf = (view(atColumn: col, row: r, makeIfNecessary: false) as? NSTableCellView)?.textField
        else { return .zero }
        var f = tf.convert(tf.bounds, to: self)
        f.size.width = min(f.width, tf.attributedStringValue.size().width + 6)
        return f
    }

    // Finder's slow click: click the name of the already-selected item, pause → rename. A second click, a drag or a
    // selection change cancels it.
    private var renameTimer: Timer?
    func cancelPendingRename() { renameTimer?.invalidate(); renameTimer = nil }
    override func mouseDown(with e: NSEvent) {
        cancelPendingRename()
        let p = convert(e.locationInWindow, from: nil), r = row(at: p)
        let slow = r >= 0 && e.clickCount == 1 && selectedRowIndexes == IndexSet(integer: r)
            && e.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty && nameTextRect(row: r).contains(p)
        super.mouseDown(with: e)                 // tracks the click through mouse-up (or into a drag)
        guard slow else { return }
        renameTimer = Timer.scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
            guard let self, NSEvent.pressedMouseButtons == 0, self.selectedRowIndexes == IndexSet(integer: r),
                  self.window?.firstResponder === self else { return }
            NSApp.sendAction(Selector(("cmdRename:")), to: nil, from: self)
        }
    }

    // force click / three-finger tap ("Look up"): the name → rename it, the rest of the row → Quick Look (Finder)
    override func quickLook(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil), r = row(at: p)
        guard r >= 0 else { return }
        cancelPendingRename()
        let onName = nameTextRect(row: r).contains(p)
        if onName || !selectedRowIndexes.contains(r) { selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false) }
        NSApp.sendAction(Selector((onName ? "cmdRename:" : "cmdQuickLook:")), to: nil, from: self)
    }

    var onSpring: ((URL) -> Void)?           // spring-loading: hovering (or force clicking) a folder row mid-drag

    // Finder's drop lifecycle (TDragAndDrop) rides AppKit's: begin on enter, end on exit/end; validate/accept in the list
    var onDrop: ((TPSDropPhase, NSDraggingInfo, URL?) -> UInt)?
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        _ = onDrop?(.enter, s, nil)          // before super: super validates, which needs the drop begun
        return super.draggingEntered(s)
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
    override func draggingExited(_ s: NSDraggingInfo?) {
        dropRow = -1; super.draggingExited(s)
        if let s { _ = onDrop?(.exit, s, nil) }
    }
    // no super: NSOutlineView doesn't implement draggingEnded: (calling it threw mid-drag)
    override func draggingEnded(_ s: NSDraggingInfo) { dropRow = -1; _ = onDrop?(.end, s, nil) }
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

    // Shift the triangle toward the icon (SL: 4.5 right of NSOutlineView's spot, sl-vm-label-cf-sel) without changing the 21px indent.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        var f = super.frameOfOutlineCell(atRow: row)
        if f.width > 0 { f.origin.x += 4.5; f.origin.y -= 0.5 }   // y: SL centres it on the 18-pt band (and the label disc), not the 19-pt row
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

// Spring-loaded folders: AppKit times the hover (the user's spring-loading delay; force click springs at once), Finder
// springs the folder its own way (springNode: - this window navigates in, ⌘ spawns a window, springs back on exit).
extension TPSOutline: NSSpringLoadingDestination {
    private func springFolder(_ info: NSDraggingInfo) -> URL? {
        let r = row(at: convert(info.draggingLocation, from: nil))
        guard r >= 0, let n = item(atRow: r) as? TPSNode, n.isFolder else { return nil }
        return n.url
    }
    func springLoadingEntered(_ info: NSDraggingInfo) -> NSSpringLoadingOptions { springFolder(info) != nil ? .enabled : .disabled }
    func springLoadingUpdated(_ info: NSDraggingInfo) -> NSSpringLoadingOptions { springFolder(info) != nil ? .enabled : .disabled }
    func springLoadingActivated(_ activated: Bool, draggingInfo info: NSDraggingInfo) {
        if activated, let u = springFolder(info) { onSpring?(u) }
    }
    func springLoadingHighlightChanged(_ info: NSDraggingInfo) {}
}

// SL's list-view rename field: a white box with a thin black frame hugging the name, growing as you type, basename
// pre-selected. Only the field is ours; Finder performs the rename (imagekit.m → titleOfNode:didChangeTo:renameOp:).
final class TPSRenameField: NSTextField, NSTextFieldDelegate {
    var onEnd: ((String?, Bool) -> Void)?    // (name, or nil = cancelled (Esc); ended by a key, not by clicking away)
    var maxWidth: CGFloat = 400
    private var ended = false

    init(text: String, font: NSFont) {
        super.init(frame: .zero)
        stringValue = text; self.font = font; textColor = .black
        isBordered = false; isBezeled = false; drawsBackground = true; backgroundColor = .white
        focusRingType = .none; usesSingleLineMode = true; cell?.isScrollable = true; cell?.wraps = false
        wantsLayer = true; layer?.borderWidth = 1; layer?.borderColor = NSColor.black.cgColor
        delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func fitWidth() {
        let w = ((stringValue as NSString).size(withAttributes: [.font: font ?? .systemFont(ofSize: 11)]).width + 9).rounded(.up)
        frame.size.width = min(maxWidth, max(24, w))
    }
    func controlTextDidChange(_ n: Notification) { fitWidth() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(cancelOperation(_:)): end(nil, byKey: true); return true
        case #selector(insertNewline(_:)), #selector(insertTab(_:)), #selector(insertBacktab(_:)):
            end(stringValue, byKey: true); return true
        default: return false
        }
    }
    func controlTextDidEndEditing(_ n: Notification) { end(stringValue, byKey: false) }   // focus lost commits, like Finder
    private func end(_ s: String?, byKey: Bool) { guard !ended else { return }; ended = true; onEnd?(s, byKey) }
}

// the expandable outline file list below the carousel (lazy-loads a folder's children on first expand)
// SL's opened folder (CoreTypes' OpenFolderIcon): the disclosed rows of Cover Flow's list wear it, as list view's do.
// Special folders (Applications, Music, Public…), packages and volumes keep their own art.
let tpsOpenFolderArt: NSImage? = tpsBundle?.url(forResource: "doc-CoreTypes-OpenFolderIcon", withExtension: "icns").flatMap { NSImage(contentsOf: $0) }
func tpsPlainFolder(_ u: URL) -> Bool {
    guard let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isVolumeKey]),
          rv.isDirectory == true, rv.isPackage != true, rv.isVolume != true else { return false }
    let p = u.standardizedFileURL.path, h = NSHomeDirectory()
    let absolute: Set<String> = ["/Applications", "/Applications/Utilities", "/Library", "/System", "/System/Library",
                                 "/System/Applications", "/Users", "/Users/Shared", "/Network", "/Developer"]
    if absolute.contains(p) || p == h { return false }
    let inHome: Set<String> = ["Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music",
                               "Pictures", "Public", "Sites", "Public/Drop Box"]
    return !(p.hasPrefix(h + "/") && inHome.contains(String(p.dropFirst(h.count + 1))))
}
func tpsRowIcon(_ node: TPSNode, _ outline: NSOutlineView) -> NSImage? {
    guard node.isFolder, outline.isItemExpanded(node), let u = node.url, tpsPlainFolder(u) else { return node.item.icon }
    return tpsOpenFolderArt ?? node.item.icon
}

final class TPSListView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private(set) var roots: [TPSNode] = [] { didSet { selectionGeneration += 1 } }
    var showHidden = false
    var onSelectionChanged: (() -> Void)?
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
    var onContextMenu: ((NSEvent, Bool) -> NSMenu?)? {
        get { outline.onContextMenu } set { outline.onContextMenu = newValue }
    }
    var onDrop: ((TPSDropPhase, NSDraggingInfo, URL?) -> UInt)? {
        get { outline.onDrop } set { outline.onDrop = newValue }
    }
    var onSpring: ((URL) -> Void)? {
        get { outline.onSpring } set { outline.onSpring = newValue }
    }

    // What Finder reads as "the selection" (imagekit.m hooks the gallery's selection getters): every selected row,
    // nested ones too. The generation lets imagekit.m cache the Finder nodes until the selection changes.
    private(set) var selectionGeneration = 0
    func selectedURLs() -> [URL] { outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? TPSNode)?.url } }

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
        scroll.verticalScroller = TPSLegacyScroller()
        scroll.horizontalScroller = TPSLegacyScroller()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true          // SL: a scroll bar shows only when there's something to scroll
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
        outline.onTab = { [weak self] d in self?.selectAlphabetical(d) }
        outline.setDraggingSourceOperationMask(tpsDragMask(.withinApplication), forLocal: true)    // Finder's masks
        outline.setDraggingSourceOperationMask(tpsDragMask(.outsideApplication), forLocal: false)
        outline.registerForDraggedTypes([.fileURL, .URL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])
        let name = col("name", "Name", 260)
        outline.addTableColumn(name)
        outline.addTableColumn(col("mod", "Date Modified", 170))
        outline.addTableColumn(col("size", "Size", 80))
        outline.addTableColumn(col("kind", "Kind", 120))
        outline.outlineTableColumn = name
        let header = TPSHeaderView()
        header.sortColumn = "name"; header.sortAscending = true
        header.onSort = { [weak self] col, asc in self?.sortBy(col, ascending: asc) }
        outline.headerView = header
        outline.cornerView = TPSHeaderCorner(frame: NSRect(x: 0, y: 0, width: 15, height: 17))
        scroll.documentView = outline
        addSubview(scroll)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipScrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }
    var onScrolled: (() -> Void)?            // rows on screen changed: their thumbnails become wanted
    @objc private func clipScrolled(_ n: Notification) { onScrolled?() }
    func visibleRowNodes() -> [TPSNode] {
        let r = outline.rows(in: outline.visibleRect)
        return (r.location..<(r.location + r.length)).compactMap { outline.item(atRow: $0) as? TPSNode }
    }

    // Sort state: which column + direction the list is ordered by. SL Finder sorts folders inline by the column too
    // (Cover Flow doesn't group folders-first for these columns).
    private var sortColumn = "name"
    private var sortAscending = true

    // comparator for one column, SL's per-column ordering (folders sort with files, by the raw value)
    private func itemComparator(_ col: String, _ asc: Bool) -> (TPSItem, TPSItem) -> Bool {
        return { a, b in
            let r: ComparisonResult
            switch col {
            case "mod":  r = (a.modDate ?? .distantPast).compare(b.modDate ?? .distantPast)
            case "size": r = a.sizeBytes < b.sizeBytes ? .orderedAscending : (a.sizeBytes > b.sizeBytes ? .orderedDescending : .orderedSame)
            case "kind": r = a.kind.localizedStandardCompare(b.kind)
            default:     r = a.name.localizedStandardCompare(b.name)      // "name"
            }
            if r == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }   // stable tiebreak by name
            return asc ? (r == .orderedAscending) : (r == .orderedDescending)
        }
    }

    private func sorted(_ items: [TPSItem]) -> [TPSItem] { items.sorted(by: itemComparator(sortColumn, sortAscending)) }

    // re-sort roots (and any already-loaded nested children) by the column. The same items stay selected and the
    // list keeps its scroll position (SL); the container then re-orders the carousel + scrubber (onSorted).
    var onSorted: (() -> Void)?
    func sortBy(_ col: String, ascending: Bool) {
        sortColumn = col; sortAscending = ascending
        let picked = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? TPSNode }, caret = caretNode()
        suppress = true
        if arrangeBy != "none" { rebuildArranged() } else {
            let cmp = itemComparator(col, ascending)
            func resort(_ nodes: [TPSNode]) -> [TPSNode] {
                nodes.sorted { cmp($0.item, $1.item) }.map { n in n.children = n.children.map(resort); return n }
            }
            roots = resort(roots)
            outline.reloadData()
        }
        // reselect by item (reloadData kept the old row numbers); the caret goes last so it stays selectedRow
        let rows = IndexSet(picked.filter { $0 !== caret }.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        if let c = caret, case let r = outline.row(forItem: c), r >= 0 {
            outline.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: true)
        }
        suppress = false
        onSorted?()
    }

    // Arrange By state: "none" = flat sorted list; otherwise group the roots into labelled section-header rows.
    // SL's View → Arrange By options in Cover Flow: None, Name, Date Modified, Date Created, Size, Kind, Label.
    private(set) var arrangeBy = "none"
    private var flatItems: [TPSItem] = []      // the ungrouped listing (kept so re-arranging doesn't re-stat)

    func setRoots(_ items: [TPSItem]) {
        flatItems = items
        rebuildArranged()
    }

    // group `items` into section nodes by the arrange key, each section headed by a bold labelled row.
    private func rebuildArranged() {
        if arrangeBy == "none" {
            roots = sorted(flatItems).map { TPSNode($0, parent: nil) }
        } else {
            let groups = groupItems(flatItems, by: arrangeBy)
            var out: [TPSNode] = []
            for g in groups {
                let header = TPSNode(TPSItem(icon: NSImage(), name: g.title, modified: "", size: "", kind: "", url: nil, isDir: false), parent: nil)
                header.isSection = true
                out.append(header)
                out.append(contentsOf: g.nodes)
            }
            roots = out
        }
        outline.reloadData()
    }

    func setArrangeBy(_ key: String) {
        arrangeBy = key
        rebuildArranged()
    }

    // one arrange group: a title + its member nodes (ordered within by the current sort)
    private func groupItems(_ items: [TPSItem], by key: String) -> [(title: String, nodes: [TPSNode])] {
        let cmp = itemComparator(sortColumn, sortAscending)
        func section(_ title: String, _ members: [TPSItem]) -> (String, [TPSNode]) {
            let sorted = members.sorted { cmp($0, $1) }
            return (title, sorted.map { TPSNode($0, parent: nil) })
        }
        switch key {
        case "kind":
            // SL groups by broad Kind buckets: Folders, then per-type (Documents, Images, Aliases, ...)
            var folders: [TPSItem] = [], byKind: [String: [TPSItem]] = [:], order: [String] = []
            for it in items {
                if it.isDir { folders.append(it) }
                else {
                    let k = it.kind.isEmpty ? "Other" : it.kind
                    if byKind[k] == nil { byKind[k] = []; order.append(k) }
                    byKind[k]!.append(it)
                }
            }
            var out: [(String, [TPSNode])] = []
            if !folders.isEmpty { out.append(section("Folders", folders)) }
            for k in order.sorted() { out.append(section(k, byKind[k]!)) }
            return out
        case "size":
            // buckets: folders first, then by size descending ranges (SL: just sorts by size within one list, but
            // arrange-by-size groups - use simple buckets)
            var folders: [TPSItem] = [], files: [TPSItem] = []
            for it in items { if it.isDir { folders.append(it) } else { files.append(it) } }
            var out: [(String, [TPSNode])] = []
            if !folders.isEmpty { out.append(section("Folders", folders)) }
            if !files.isEmpty { out.append(section("Files", files)) }
            return out
        case "mod":
            // date buckets: Today / Yesterday / Previous 7 Days / Previous 30 Days / Older (SL's date grouping)
            let cal = Calendar.current, now = Date()
            func bucket(_ d: Date?) -> Int {
                guard let d = d else { return 4 }
                if cal.isDateInToday(d) { return 0 }
                if cal.isDateInYesterday(d) { return 1 }
                if let w = cal.dateInterval(of: .weekOfYear, for: now), w.contains(d) { return 2 }
                if let m = cal.date(byAdding: .day, value: -30, to: now), d >= m { return 3 }
                return 4
            }
            let titles = ["Today", "Yesterday", "Previous 7 Days", "Previous 30 Days", "Earlier"]
            var buckets: [[TPSItem]] = [[], [], [], [], []]
            for it in items { buckets[bucket(it.modDate)].append(it) }
            var out: [(String, [TPSNode])] = []
            for (i, b) in buckets.enumerated() where !b.isEmpty { out.append(section(titles[i], b)) }
            return out
        default:   // "name": A–Z letter sections
            var letters: [String: [TPSItem]] = [:], order: [String] = []
            for it in items {
                let first = String(it.name.prefix(1)).uppercased()
                let L = first.range(of: "[A-Z]", options: .regularExpression) != nil ? first : "#"
                if letters[L] == nil { letters[L] = []; order.append(L) }
                letters[L]!.append(it)
            }
            return order.sorted().map { section($0, letters[$0]!) }
        }
    }

    // Rebuild the roots from the current ⌘4 folder's directory listing (same enumeration as nested children).
    // The container calls this on a drop-in / drag-out / layout, then re-drives the carousel from it - so both
    // always reflect the folder without depending on Finder's own item set. Returns the items for the carousel.
    func refreshRootsFromFolder(reusing: Bool = false) -> [TPSItem] {
        let items = currentFolderURL.map { tpsListing($0, hidden: showHidden, reuse: reusing ? itemPool() : [:]) } ?? []
        setRoots(items)                 // keeps flatItems + applies the current Arrange By grouping
        return items
    }
    func itemPool() -> [String: TPSItem] { tpsItemsByPath(flatItems) }

    private func loadChildren(_ node: TPSNode) -> [TPSNode] {
        if let c = node.children { return c }
        var out = node.isFolder ? node.url.map { tpsListing($0, hidden: showHidden).map { TPSNode($0, parent: node) } } ?? [] : []
        let cmp = itemComparator(sortColumn, sortAscending)
        out.sort { cmp($0.item, $1.item) }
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
        let n = item as? TPSNode
        return (n?.isFolder ?? false) && !(n?.isSection ?? false)   // section headers never expand
    }
    // section headers are group labels, not selectable files
    func outlineView(_ ov: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let n = item as? TPSNode else { return true }
        return !n.isSection
    }
    // section headers span the row as a group header (SL's bold section label)
    func outlineView(_ ov: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? TPSNode)?.isSection ?? false
    }

    // Finder's own drop: Finder's TDragAndDrop picks copy/move/none (and the badge) and performs it, with its
    // progress, Replace? and undo. Ours stay the SL looks: the deep-blue folder row (else the whole list) and the
    // see-through ghost. Target = the folder row, a file's folder, or the ⌘4 folder.
    func outlineView(_ ov: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        let urls = tpsDraggedURLs(info)
        guard !urls.isEmpty, let cur = currentFolderURL else { outline.dropRow = -1; return [] }
        info.enumerateDraggingItems(options: [], for: ov, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, idx, _ in
            let u = (item.item as? NSPasteboardItem).flatMap { ($0.string(forType: .fileURL) ?? $0.string(forType: NSPasteboard.PasteboardType("com.apple.finder.node"))).flatMap(URL.init(string:)) }
            if let u {
                let ghost = tpsDragGhost(url: u, name: u.lastPathComponent, iconSize: 64)
                var f = item.draggingFrame; f.size = ghost.size
                item.setDraggingFrame(f, contents: ghost)
            }
        }
        var target = item as? TPSNode                    // onto `item`, or between its children: into it
        if let n = target, !n.isFolder { target = n.parent }
        let dir = target?.url ?? cur
        ov.setDropItem(target, dropChildIndex: NSOutlineViewDropOnItemIndex)
        // already in that folder, or a folder onto itself: no target (SL shows none)
        if urls.allSatisfy({ tpsSamePath($0.deletingLastPathComponent(), dir) }) || urls.contains(where: { tpsSamePath($0, dir) }) {
            outline.dropRow = -1; return []
        }
        let op = NSDragOperation(rawValue: onDrop?(.update, info, tpsSamePath(dir, cur) ? nil : dir) ?? 0)
        outline.dropRow = (target != nil && !op.isEmpty) ? ov.row(forItem: target) : -1
        return op
    }

    var currentFolderURL: URL?     // the ⌘4 folder, set by imagekit.m via the container
    var onDroppedIntoFolder: (() -> Void)?    // the container refreshes from the folder
    var onDraggedOut: (() -> Void)?           // an item left the ⌘4 folder (drag-out) - rebuild from the listing
    func outlineView(_ ov: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        outline.dropRow = -1
        guard onDrop?(.perform, info, nil) == 1 else { return false }   // Finder's own sound is SL's (task sound 1)
        if let n = item as? TPSNode, n.isFolder { refreshChildren(of: n) }
        onDroppedIntoFolder?()
        return true
    }

    // Finder copies in the background: re-list an expanded target folder as it catches up
    private func refreshChildren(of n: TPSNode) {
        for delay in [0.5, 2.0, 6.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let s = self, n.children != nil, s.outline.row(forItem: n) >= 0 else { return }
                n.children = nil
                s.outline.reloadItem(n, reloadChildren: true)
            }
        }
    }

    func outlineView(_ ov: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        (item as? TPSNode)?.url.map(tpsDragWriter)
    }
    func outlineView(_ ov: NSOutlineView, typeSelectStringFor col: NSTableColumn?, item: Any) -> String? {
        col?.identifier.rawValue == "name" ? (item as? TPSNode)?.item.name : nil
    }
    // SL's drag ghost: the item's own icon (64px for a row) + name, ~45% opaque, not AppKit's opaque thumbnail
    func outlineView(_ ov: NSOutlineView, draggingSession s: NSDraggingSession, willBeginAt p: NSPoint, forItems items: [Any]) {
        outline.cancelPendingRename()
        draggedURLs = items.compactMap { ($0 as? TPSNode)?.url }
        s.enumerateDraggingItems(options: [], for: ov, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, idx, _ in
            guard idx < items.count, let node = items[idx] as? TPSNode else { return }
            let ghost = tpsDragGhost(url: node.url ?? URL(fileURLWithPath: "/"), name: node.item.name, iconSize: 64)
            var f = item.draggingFrame; f.size = ghost.size
            item.setDraggingFrame(f, contents: ghost)
        }
    }
    // exactly .delete = dropped on the Dock's Trash: the source trashes (Finder does too). Then rebuild from the listing.
    private var draggedURLs: [URL] = []
    var onTrash: (([URL]) -> Void)?
    func outlineView(_ ov: NSOutlineView, draggingSession s: NSDraggingSession, endedAt p: NSPoint, operation op: NSDragOperation) {
        if op == .delete, !draggedURLs.isEmpty { onTrash?(draggedURLs) }
        draggedURLs = []
        onDraggedOut?()
    }

    func outlineView(_ ov: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { TPSLabelRowView() }
    func outlineView(_ ov: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
        rowView.backgroundColor = .clear   // stripes come from drawBackground
    }

    func outlineViewColumnDidResize(_ n: Notification) {            // the date column takes the rung that fits again
        guard let ov = n.object as? NSOutlineView else { return }
        let i = ov.column(withIdentifier: NSUserInterfaceItemIdentifier("mod"))
        if i >= 0 { ov.reloadData(forRowIndexes: IndexSet(integersIn: 0..<ov.numberOfRows), columnIndexes: [i]) }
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
                if column.identifier.rawValue == "size" { tf.alignment = .right }   // SL right-aligns sizes
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 4),
                    tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                    tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                ])
            }
            return c
        }()
        switch column.identifier.rawValue {
        case "name":
            cell.textField?.stringValue = it.name
            if let node = item as? TPSNode { cell.imageView?.image = tpsRowIcon(node, ov) } else { cell.imageView?.image = it.icon }
        case "mod":  cell.textField?.stringValue = it.modDate.map { tpsDateString($0, fitting: column.width - 10, font: cell.textField?.font) } ?? it.modified
        case "size": cell.textField?.stringValue = it.size
        case "kind": cell.textField?.stringValue = it.kind
        default: break
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ note: Notification) {
        selectionGeneration += 1
        if suppress { return }
        onSelectionChanged?()
    }

    // Finder opens what's selected, with its double-click modifiers (⌘ new window/tab, ⌥ also closes this one)
    var onOpen: ((NSEvent.ModifierFlags) -> Void)?
    @objc private func doubleClicked() {
        guard outline.clickedRow >= 0 else { return }
        onOpen?(NSApp.currentEvent?.modifierFlags ?? [])
    }

    // Tab / ⇧Tab: next / previous name alphabetically within the caret's level, wrapping (Finder)
    private func selectAlphabetical(_ d: Int) {
        let level = caretNode().map { $0.parent?.children ?? roots } ?? roots
        let sorted = level.sorted { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
        guard !sorted.isEmpty else { return }
        let i = caretNode().flatMap { c in sorted.firstIndex { $0 === c } }
        let next = sorted[i.map { ($0 + d + sorted.count) % sorted.count } ?? (d > 0 ? 0 : sorted.count - 1)]
        let r = outline.row(forItem: next)
        guard r >= 0 else { return }
        outline.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
        outline.scrollRowToVisible(r)
    }

    // the row for a file URL (roots + any expanded level)
    private func node(for url: URL) -> TPSNode? {
        func find(_ ns: [TPSNode]) -> TPSNode? {
            for n in ns {
                if let u = n.url, tpsSamePath(u, url) { return n }
                if let kids = n.children, let hit = find(kids) { return hit }
            }
            return nil
        }
        return find(roots)
    }

    // Finder asked to edit a name (Return, Rename, New Folder…): select the row and put SL's field over its name.
    // The field shows Finder's display name (extension hidden or not, as Finder shows it) and hands back the edit.
    private(set) var renameField: TPSRenameField?
    func beginRename(url: URL, end: @escaping (String?) -> Void) -> Bool {
        guard renameField == nil else { return false }
        if node(for: url) == nil, let p = node(for: url.deletingLastPathComponent()), p.children != nil {
            p.children = nil; outline.reloadItem(p, reloadChildren: true)   // just created in an expanded folder
        }
        let col = outline.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        guard col >= 0, let node = node(for: url) else { return false }
        let r = outline.row(forItem: node)
        guard r >= 0 else { return false }
        outline.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
        outline.scrollRowToVisible(r)
        guard let cell = outline.view(atColumn: col, row: r, makeIfNecessary: true) as? NSTableCellView,
              let tf = cell.textField else { return false }
        let name = FileManager.default.displayName(atPath: url.path)
        let f = TPSRenameField(text: name, font: tf.font ?? .systemFont(ofSize: 11))
        let t = tf.convert(tf.bounds, to: outline)
        f.frame = NSRect(x: t.minX, y: t.midY - 8, width: 0, height: 16)   // same text inset: the name doesn't shift
        f.maxWidth = max(40, outline.rect(ofColumn: col).maxX - f.frame.minX - 2)
        f.fitWidth()
        f.onEnd = { [weak self, weak f] s, byKey in
            self?.renameField = nil
            DispatchQueue.main.async {          // not inside AppKit's first-responder change that ended it
                f?.removeFromSuperview()
                if byKey, let o = self?.outline { o.window?.makeFirstResponder(o) }
            }
            end(s)
        }
        outline.addSubview(f)
        renameField = f
        window?.makeFirstResponder(f)
        let base = node.isFolder ? name : (name as NSString).deletingPathExtension   // Finder pre-selects the basename
        f.currentEditor()?.selectedRange = NSRange(location: 0, length: (base.isEmpty ? name : base).utf16.count)
        return true
    }

    func caretNode() -> TPSNode? { outline.item(atRow: outline.selectedRow) as? TPSNode }
    // what the carousel shows: every visible row in order, disclosed folders' items inline after their folder (SL)
    func visibleNodes() -> [TPSNode] {
        (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? TPSNode }.filter { !$0.isSection }
    }
    var onRowsChanged: (() -> Void)?
    var restoring = false
    func outlineViewItemDidExpand(_ n: Notification) { refreshRowIcon(n); if !restoring { onRowsChanged?() } }
    private func refreshRowIcon(_ n: Notification) {                       // SL's opened folder, the moment it opens or shuts
        guard let node = n.userInfo?["NSObject"] as? TPSNode, let ov = n.object as? NSOutlineView else { return }
        let row = ov.row(forItem: node)
        guard row >= 0, let cell = ov.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView else { return }
        cell.imageView?.image = tpsRowIcon(node, ov)
    }
    func expandedPaths() -> Set<String> {
        Set((0..<outline.numberOfRows).compactMap { r in
            (outline.item(atRow: r) as? TPSNode).flatMap { outline.isItemExpanded($0) ? $0.url?.standardizedFileURL.path : nil }
        })
    }
    // re-open folders by path, parents first (rows grow as they open); fresh nodes re-read their children
    func expand(paths: Set<String>) {
        guard !paths.isEmpty else { return }
        var r = 0
        while r < outline.numberOfRows {
            if let n = outline.item(atRow: r) as? TPSNode, n.isFolder, let p = n.url?.standardizedFileURL.path, paths.contains(p) {
                outline.expandItem(n)
            }
            r += 1
        }
    }
    // reselect by path (suppressed), one pass; false if the caret's item is gone. Plain paths: both sides come from the
    // same listing, and standardizing every row of a 20k list costs ~0.2 s
    func select(paths: Set<String>, caret: String?) -> Bool {
        var rows = IndexSet(), c: Int?
        for r in 0..<outline.numberOfRows {
            guard let it = (outline.item(atRow: r) as? TPSNode)?.item, it.url != nil else { continue }
            let p = it.path
            if paths.contains(p) { rows.insert(r) }
            if p == caret { c = r }
        }
        suppress = true
        outline.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
        if let c { outline.selectRowIndexes(IndexSet(integer: c), byExtendingSelection: true) }
        suppress = false
        return c != nil || caret == nil
    }
    func selectRow(_ r: Int) {
        guard outline.numberOfRows > 0 else { return }
        outline.selectRowIndexes(IndexSet(integer: max(0, min(r, outline.numberOfRows - 1))), byExtendingSelection: false)
    }
    var caretRow: Int { outline.selectedRow }
    func reloadIcon(of node: TPSNode) {
        let r = outline.row(forItem: node), c = outline.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        if r >= 0, c >= 0 { outline.reloadData(forRowIndexes: IndexSet(integer: r), columnIndexes: IndexSet(integer: c)) }
    }
    // closing a folder that holds the caret selects the folder (Finder), instead of leaving nothing selected
    private var caretInClosing = false
    func outlineViewItemWillCollapse(_ n: Notification) {
        let folder = n.userInfo?["NSObject"] as? TPSNode
        var p = caretNode()?.parent
        while let q = p, q !== folder { p = q.parent }
        caretInClosing = folder != nil && p === folder
    }
    func outlineViewItemDidCollapse(_ n: Notification) {
        refreshRowIcon(n)
        if caretInClosing, let folder = n.userInfo?["NSObject"] as? TPSNode, case let r = outline.row(forItem: folder), r >= 0 {
            outline.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
        }
        caretInClosing = false
        onRowsChanged?()
    }

    // top-level selected rows' URLs: Finder's gallery holds only the ⌘4 folder's own items (nested rows excluded)
    func selectedTopLevelURLs() -> [URL] {
        outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? TPSNode).flatMap { $0.parent == nil ? $0.url : nil } }
    }

    func selectNode(_ node: TPSNode) {   // suppressed; caller does the follow-up
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        suppress = true
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        suppress = false
    }

    func selectRootURLs(_ urls: [URL], active: URL?) {   // Finder -> carousel, by URL; suppressed; caret = active
        let want = Set(urls.map { $0.path } + [active?.path].compactMap { $0 })
        var at: [String: Int] = [:]                       // one pass over the roots, not one per URL
        for n in roots where n.item.url != nil { let p = n.item.path; if want.contains(p), at[p] == nil { at[p] = outline.row(forItem: n) } }
        func row(_ u: URL) -> Int { at[u.path] ?? -1 }
        suppress = true
        outline.selectRowIndexes(IndexSet(urls.map(row).filter { $0 >= 0 }), byExtendingSelection: false)
        if let a = active, case let r = row(a), r >= 0 {
            outline.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: true)
            outline.scrollRowToVisible(r)
        }
        suppress = false
    }
}

// ─── Container: carousel (top) + scrubber + list (bottom), three-way synced ───
final class TPSContainer: NSView {
    let flow = TPSCoverFlowView(frame: .zero)
    let scrubber = TPSScrubberView(frame: .zero)
    let list = TPSListView(frame: .zero)
    var onUserSelectNodes: (([URL]) -> Void)?      // TOP-LEVEL selection -> imagekit.m writes it to Finder
    var onToggleHidden: (() -> Void)?              // ⇧⌘. -> imagekit.m toggles Finder's show-all-files + rebuilds
    weak var finderController: NSResponder?        // Finder's TBrowserViewController for this window (imagekit.m)
    var onContextMenu: ((NSEvent, [URL], Bool) -> NSMenu?)?                 // imagekit.m: Finder's TContextMenu
    var onDrop: ((TPSDropPhase, NSDraggingInfo, URL?) -> UInt)? { didSet { list.onDrop = onDrop } }   // TDragAndDrop
    var onNodeAction: ((TPSNodeAction, [URL], NSEvent.ModifierFlags) -> Void)?   // imagekit.m: open / trash / spring

    // Every Finder command (menus, key equivalents, the outline's Return/Space/Tab) goes to Finder's browser VC, which
    // validates and runs it natively on what the overlay shows selected (imagekit.m feeds its selection getters).
    // While a name is being edited Finder's file commands stay off (Finder disables them during its own editing too).
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if list.renameField == nil, let vc = finderController, vc.responds(to: action) { return vc }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
    private func contextMenu(_ e: NSEvent, background: Bool) -> NSMenu? {
        onContextMenu?(e, background ? [] : list.selectedURLs(), background)
    }
    private func openSelection(_ mods: NSEvent.ModifierFlags) { onNodeAction?(.open, list.selectedURLs(), mods) }

    // Finder started editing a name (imagekit.m): SL's field goes over the row; folder rebuilds wait until it's done
    private var refreshPending = false
    func beginRename(url: URL, end: @escaping (String?) -> Void) -> Bool {
        let done: (String?) -> Void = { [weak self] s in
            end(s)
            if let self, self.refreshPending { self.refreshPending = false; self.refreshFromFolder() }
        }
        if list.beginRename(url: url, end: done) { return true }
        refreshFromFolder(force: true)       // a brand-new folder's row, even if a click held its refresh back
        return list.beginRename(url: url, end: done)
    }
    var topInset: CGFloat = 0            // Finder content insets: toolbar (top) + path/status bars (bottom)
    var bottomInset: CGFloat = 0
    private var flowNodes: [TPSNode] = [] {       // the carousel = the list's visible rows (disclosed items inline)
        didSet { flowIndex = Dictionary(flowNodes.enumerated().map { (ObjectIdentifier($1.item), $0) }, uniquingKeysWith: { a, _ in a }) }
    }
    private var flowIndex: [ObjectIdentifier: Int] = [:]   // item → its cover
    private var flowHeight = CoverFlowGeometry.flowPaneHeight   // set by the grip; kept across window resizes
    // the ⌘4 folder, for drops on the list background; the Cover Flow area is NOT a drop target (SL parity)
    var currentFolderURL: URL? {
        didSet {
            list.currentFolderURL = currentFolderURL
            if currentFolderURL != oldValue { watchFolder() }
        }
    }
    // Finder entered a folder (or toggled hidden files): read it fresh, caret on the first item
    func loadFolder(_ url: URL?, showHidden: Bool) {
        list.showHidden = showHidden
        currentFolderURL = url
        if list.renameField != nil { refreshPending = true; return }
        _ = list.refreshRootsFromFolder()
        setFlow(list.visibleNodes())
        flow.selectedIndex = 0
        syncScrubber()
        shownSig = listingSig()
    }
    var onDraggedOut: (() -> Void)? { didSet { list.onDraggedOut = onDraggedOut } }

    // The directory is the one source for both halves: FSEvents on the ⌘4 folder (subtree) refreshes on any change to
    // it or a disclosed folder - Finder's own moves, drops, drag-outs, other apps - without waiting on Finder's
    // gallery model, which lags the disk.
    private var stream: FSEventStreamRef?
    private var refreshQueued = false
    private func watchFolder() {
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil }
        guard let url = currentFolderURL else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, n, paths, flags, _ in
            guard let info else { return }
            let dirs = Array((unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []).prefix(n))
            let rootMoved = (0..<n).contains { flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0 }
            Unmanaged<TPSContainer>.fromOpaque(info).takeUnretainedValue().folderChanged(dirs, rootMoved: rootMoved)
        }
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                          0.05, FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }
    // only the ⌘4 folder's and disclosed folders' own listings matter (the stream is recursive: on / it sees the whole disk)
    private func folderChanged(_ dirs: [String], rootMoved: Bool) {
        func real(_ p: String) -> String { guard let r = realpath(p, nil) else { return p }; defer { free(r) }; return String(cString: r) }
        guard let cur = currentFolderURL?.standardizedFileURL.path else { return }
        let watched = Set(list.expandedPaths().map(real)).union([real(cur)])
        let hit = rootMoved || dirs.contains { d in watched.contains(d.count > 1 && d.hasSuffix("/") ? String(d.dropLast()) : d) }
        guard hit, !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.async { [weak self] in self?.refreshQueued = false; self?.refreshFromFolder() }
    }
    // names + dates + sizes of the folder and every disclosed folder: what the rows show
    private var shownSig = ""
    private func listingSig() -> String {
        guard let cur = currentFolderURL else { return "" }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .attributeModificationDateKey]   // ctime: a tag (label) change
        let opts: FileManager.DirectoryEnumerationOptions = list.showHidden ? [] : [.skipsHiddenFiles]
        return ([cur.standardizedFileURL.path] + list.expandedPaths().sorted()).map { d in
            let kids = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: d), includingPropertiesForKeys: keys, options: opts)) ?? []
            return d + "\u{2}" + kids.map { u -> String in
                let v = try? u.resourceValues(forKeys: Set(keys))
                return "\(u.lastPathComponent)\u{1}\(v?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)\u{1}\(v?.fileSize ?? -1)\u{1}\(v?.attributeModificationDate?.timeIntervalSinceReferenceDate ?? 0)"
            }.sorted().joined(separator: "\u{3}")
        }.joined(separator: "\u{4}")
    }
    deinit { if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) } }

    private func setFlow(_ nodes: [TPSNode]) {   // names/urls first: setting images rebuilds + relabels
        flowNodes = nodes
        flow.names = nodes.map { $0.item.name }
        flow.urls = nodes.map { $0.url }
        flow.images = nodes.map { $0.item.icon }
        thumbed = nodes.compactMap { !$0.item.thumbPending && $0.item.placeholder != nil ? $0.item : nil }   // cached ones count too
        dropFarThumbs()
        requestThumbs()
    }

    // plain files show their type icon until their thumbnail lands: 4 in flight, only for what can be
    // seen (the carousel's built range around the selection, centre out, then the list's rows on screen), re-picked as
    // the selection or the list moves. Each lands in its own cover and row; far ones go back to their type icon.
    private var thumbQueue: [TPSItem] = []          // farthest-first, popLast = nearest
    private var thumbsInFlight = Set<ObjectIdentifier>()
    private var thumbWindowKey: [Int] = []
    private var thumbed: [TPSItem] = []             // holding a landed thumbnail, oldest first
    var thumbsPending: Int { thumbQueue.count + thumbsInFlight.count }
    private func requestThumbs() { thumbWindowKey = []; pumpThumbs() }
    private func thumbWindow() -> (indices: [Int], key: [Int]) {
        let n = flowNodes.count
        guard n > 0 else { return ([], [0]) }
        let sel = max(0, min(flow.selectedIndex, n - 1)), r = flow.keepRadius
        var out = [sel]
        for d in stride(from: 1, through: r, by: 1) { if sel - d >= 0 { out.append(sel - d) }; if sel + d < n { out.append(sel + d) } }
        let rows = list.visibleRowNodes().compactMap { flowIndex[ObjectIdentifier($0.item)] }
        out += rows.filter { abs($0 - sel) > r }
        return (out, [n, sel, r, rows.first ?? -1, rows.last ?? -1])
    }
    private func pumpThumbs() {
        let w = thumbWindow()
        if w.key != thumbWindowKey {
            thumbWindowKey = w.key
            thumbQueue = w.indices.reversed().map { flowNodes[$0].item }.filter { $0.thumbPending && !thumbsInFlight.contains(ObjectIdentifier($0)) }
        }
        while thumbsInFlight.count < 4, let it = thumbQueue.popLast() {
            guard it.thumbPending, let url = it.url as URL? else { continue }
            if let k = it.iconKey, let hit = tpsIconCache.object(forKey: k) { landThumb(it, hit, cost: nil); continue }
            let id = ObjectIdentifier(it)
            thumbsInFlight.insert(id)
            DispatchQueue.global(qos: .userInitiated).async {
                let img = tpsCoverThumb(url, size: 128)
                let cost = img?.cgImage(forProposedRect: nil, context: nil, hints: nil).map { $0.bytesPerRow * $0.height } ?? 0
                DispatchQueue.main.async { [weak self] in
                    guard let s = self else { return }
                    s.thumbsInFlight.remove(id)
                    s.landThumb(it, img ?? tpsWorkspaceIcon(url), cost: cost)
                    s.pumpThumbs()
                }
            }
        }
    }
    private func landThumb(_ it: TPSItem, _ img: NSImage, cost: Int?) {   // cost nil: it came from tpsIconCache
        it.icon = img; it.thumbPending = false
        if let k = it.iconKey, let cost { tpsIconCache.setObject(img, forKey: k, cost: cost) }
        guard let i = flowIndex[ObjectIdentifier(it)], flowNodes[i].item === it else { return }
        flow.setImage(img, at: i); list.reloadIcon(of: flowNodes[i])
        thumbed.append(it)
        dropFarThumbs()
    }
    // over twice what can be seen: thumbnails outside the window go back to their type icon (still in tpsIconCache)
    private func dropFarThumbs() {
        let w = thumbWindow().indices
        guard thumbed.count > 2 * w.count, !flow.isMoving else { return }
        let keep = Set(w)
        thumbed = thumbed.filter { it in
            if let i = flowIndex[ObjectIdentifier(it)], flowNodes[i].item === it, keep.contains(i) { return true }
            guard !it.thumbPending, let ph = it.placeholder else { return false }
            it.icon = ph; it.thumbPending = true
            if let i = flowIndex[ObjectIdentifier(it)], flowNodes[i].item === it { flow.setImage(ph, at: i); list.reloadIcon(of: flowNodes[i]) }
            return false
        }
    }
    private func syncScrubber() {
        let n = flowNodes.count
        scrubber.itemCount = n
        scrubber.value = n > 1 ? CGFloat(flow.selectedIndex) / CGFloat(n - 1) : 0; scrubber.needsDisplay = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor
        addSubview(flow); addSubview(list); addSubview(scrubber)
        flow.onSelect = { [weak self] i in self?.selectInFlow(i) }
        list.onSelectionChanged = { [weak self] in self?.handleListSelection() }
        list.onSorted = { [weak self] in self?.flowFollowsRows() }
        list.onRowsChanged = { [weak self] in self?.flowFollowsRows() }
        scrubber.onScrub = { [weak self] v in
            guard let s = self else { return }
            let n = s.flowNodes.count
            s.selectInFlow(n > 1 ? Int((v * CGFloat(n - 1)).rounded(.toNearestOrEven)) : 0)   // SL rintf
        }
        scrubber.onStep = { [weak self] d in guard let s = self else { return }; s.selectInFlow(s.flow.selectedIndex + d) }
        flow.onActivate = { [weak self] _, mods in self?.openSelection(mods) }   // double-click a cover: Finder opens it
        flow.onDraggedOut = { [weak self] in self?.refreshFromFolder() }    // a cover left the ⌘4 folder
        flow.onContextMenu = { [weak self] e, bg in self?.contextMenu(e, background: bg) }
        list.onContextMenu = { [weak self] e, bg in self?.contextMenu(e, background: bg) }
        list.onOpen = { [weak self] mods in self?.openSelection(mods) }
        flow.onTrash = { [weak self] urls in self?.onNodeAction?(.trash, urls, []) }
        list.onTrash = { [weak self] urls in self?.onNodeAction?(.trash, urls, []) }
        list.onSpring = { [weak self] url in self?.onNodeAction?(.spring, [url], []) }
        flow.onQuickLook = { [weak self] in   // a cover's force click → Finder's Quick Look of the selection
            if let vc = self?.finderController { NSApp.sendAction(Selector(("cmdQuickLook:")), to: vc, from: self) }
        }
        list.onArrowKey = { [weak self] d in self?.selectInFlow((self?.flow.selectedIndex ?? 0) + d) }
        list.onToggleHidden = { [weak self] in self?.onToggleHidden?() }    // ⇧⌘. from the outline
        list.onDroppedIntoFolder = { [weak self] in self?.refreshFromFolder() }   // a drop landed in the ⌘4 folder
        list.onDraggedOut = { [weak self] in self?.refreshFromFolder() }          // an item left the ⌘4 folder
        list.onScrolled = { [weak self] in self?.pumpThumbs() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func setRoots(_ items: [TPSItem]) {
        if list.renameField != nil { refreshPending = true; return }
        list.showHidden = items.contains { $0.name.hasPrefix(".") }
        list.setRoots(items)
        setFlow(list.visibleNodes())
        flow.selectedIndex = 0
        syncScrubber()
    }

    // Rebuild list + carousel from the ⌘4 folder's directory listing (item added by a drop-in, removed by a
    // drag-out, or changed externally). Both derive from the one listing, so they stay in lockstep.
    private func refreshFromFolder(force: Bool = false) {
        guard list.currentFolderURL != nil else { return }
        if list.renameField != nil { refreshPending = true; return }
        if !force, isBusy {
            if !idleRetry { idleRetry = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.idleRetry = false; self?.refreshFromFolder() } }
            return
        }
        let sig = listingSig()
        guard sig != shownSig else { return }
        relist { _ = list.refreshRootsFromFolder(reusing: true) }
        shownSig = sig
    }
    private var idleRetry = false

    // a drag (scrubber, list, covers), a fling or the glide after it is never cut into by a re-list: it waits for rest
    var isBusy: Bool {
        scrubber.isTracking || flow.isMoving || CACurrentMediaTime() - flow.lastScroll < 0.35
            || (NSEvent.pressedMouseButtons & 1 != 0 && window?.isKeyWindow == true)
    }

    // re-list in place: the same items stay selected (by path), else the caret's row; the carousel keeps its item
    // where it stands. Unchanged files keep their items (thumbnail, cover), so this costs the new ones only.
    private func relist(_ load: () -> Void) {
        let open = list.expandedPaths(), row = list.caretRow
        let sel = Set(list.selectedURLs().map { $0.path }), caret = list.caretNode()?.url?.path
        list.restoring = true
        load()
        list.expand(paths: open)
        let kept = list.select(paths: sel, caret: caret)
        list.restoring = false
        flowFollowsRows(anchored: true)
        if !kept { list.selectRow(row) }
    }

    // Finder's items (a search, Recents, a smart folder; no folder to watch). Mostly the same files as shown = a
    // live update of the same query: re-list in place (true). Otherwise a new list, caret on top, Finder's
    // selection decides (false).
    func loadItems(_ urls: [URL]) -> Bool {
        if list.renameField != nil { refreshPending = true; return true }
        let pool = list.itemPool()
        var hits = [TPSItem?](repeating: nil, count: urls.count)
        hits.withUnsafeMutableBufferPointer { h in      // a stat per row is most of a 20k refresh: spread over the cores
            DispatchQueue.concurrentPerform(iterations: urls.count) { h[$0] = tpsReused(pool, urls[$0], listed: false) }
        }
        var kept = 0
        let items = urls.indices.map { i -> TPSItem in
            if let it = hits[i] { kept += 1; return it }
            return tpsItem(urls[i])
        }
        guard kept * 2 >= pool.count, kept * 2 >= items.count else { setRoots(items); return false }
        let atTop = list.caretRow <= 0                // a search still gathering: the caret stays on whatever is on top
        relist {
            list.showHidden = items.contains { $0.name.hasPrefix(".") }
            list.setRoots(items)
        }
        if atTop { list.selectRow(0) }
        let top = list.selectedTopLevelURLs()     // Finder's hidden gallery follows ours, whatever its query did to its own
        if !top.isEmpty { onUserSelectNodes?(top) }
        return true
    }

    var onSelectionMoved: (() -> Void)?
    private func handleListSelection() {
        guard let caret = list.caretNode() else { return }
        flowFollowsCaret(caret)
        let top = list.selectedTopLevelURLs()
        if !top.isEmpty { onUserSelectNodes?(top) }
        onSelectionMoved?()
    }

    private func selectInFlow(_ i: Int) {
        let n = flowNodes.count
        guard n > 0 else { return }
        let node = flowNodes[max(0, min(i, n - 1))]
        list.selectNode(node)
        flowFollowsCaret(node)
        let top = list.selectedTopLevelURLs()
        if !top.isEmpty { onUserSelectNodes?(top) }
        onSelectionMoved?()
    }

    // the visible rows changed (re-sort, a folder disclosed or closed): the carousel takes the new list and navigates
    // to the caret's new place with the selection transition; the scrubber follows. anchored: a re-list (relist)
    private func flowFollowsRows(anchored: Bool = false) {
        let nodes = list.visibleNodes()
        flowNodes = nodes
        let idx = list.caretNode().flatMap { c in flowIndex[ObjectIdentifier(c.item)].flatMap { nodes[$0] === c ? $0 : nil } } ?? flow.selectedIndex
        flow.update(images: nodes.map { $0.item.icon }, names: nodes.map { $0.item.name }, urls: nodes.map { $0.url },
                    selecting: idx, anchored: anchored)
        syncScrubber()
        requestThumbs()
        if !anchored { shownSig = listingSig() }     // a re-list has just read it
    }

    private func flowFollowsCaret(_ caret: TPSNode) {
        func index() -> Int? { flowIndex[ObjectIdentifier(caret.item)].flatMap { flowNodes[$0] === caret ? $0 : nil } }
        if index() == nil { setFlow(list.visibleNodes()) }
        flow.selectedIndex = max(0, min(index() ?? 0, max(0, flowNodes.count - 1)))
        syncScrubber()
        pumpThumbs()
    }

    // Finder -> carousel (always top-level), by URL: once sorted, Finder's gallery order isn't the list's. The same
    // top-level set is Finder echoing ours back: keep the caret and nested rows. Nothing selected in Finder (the
    // item went, or Finder couldn't place our selection in its query) keeps ours; with nothing of ours, the top item.
    func selectExternally(_ urls: [URL], active: URL?) {
        guard !list.roots.isEmpty else { return }
        let key = { (us: [URL]) in Set(us.map { $0.standardizedFileURL.path }) }
        if urls.isEmpty, list.caretNode() != nil { return }
        if !urls.isEmpty, key(urls) == key(list.selectedTopLevelURLs()) { return }
        let pick = urls.isEmpty ? list.roots.prefix(1).compactMap { $0.url } : urls
        list.selectRootURLs(pick, active: active ?? pick.first)
        if let c = list.caretNode() { flowFollowsCaret(c) }
    }

    // leaving with the focus (a switch to another view): Finder only refocuses its own views, so hand it to the new one
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, let old = window, let fr = old.firstResponder as? NSView, fr.isDescendant(of: self) else { return }
        DispatchQueue.main.async { [weak old] in
            guard let old, old.firstResponder === old || old.firstResponder == nil,
                  let wc = old.windowController, wc.responds(to: NSSelectorFromString("activeBrowserViewController")),
                  let vc = wc.perform(NSSelectorFromString("activeBrowserViewController"))?.takeUnretainedValue() as? NSObject else { return }
            let sel = NSSelectorFromString("makeBrowserViewFirstResponder")
            guard vc.responds(to: sel) else { return }
            _ = unsafeBitCast(vc.method(for: sel), to: (@convention(c) (AnyObject, Selector) -> Bool).self)(vc, sel)
        }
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
        let usableH = max(0, h - top - bottom)
        // -[TFlowSplitView adjustSubviews]: the pane keeps its height, the list takes the rest down to 128, then the pane gives -
        // down to its 180 (SL's smallest window: pane 179, list 109), after that the list does
        let flowH = min(flowHeight, max(usableH - CoverFlowGeometry.listMinHeight, min(CoverFlowGeometry.flowMinHeight, usableH)))
        let listH = usableH - flowH
        list.frame = NSRect(x: 0, y: bottom, width: w, height: listH)
        flow.frame = NSRect(x: 0, y: bottom + listH, width: w, height: flowH)
        scrubber.frame = TPSScrubberView.slFrame(in: flow.frame)   // overlays the reflections, like SL's GL overlay
        scrubber.visiblePerSide = CoverFlowGeometry.visiblePerSide(width: w, cover: CoverFlowGeometry.cover(forPane: flowH))
        window?.invalidateCursorRects(for: self)
    }

    // SL's grip: TFlowViewController's split-view delegate turns the pane's bottom 10 pt (+2 into the list) into the
    // 0-thick divider; open hand over it, closed hand while dragging; drags borrow from the list only (180 … − 128)
    private var gripBand: NSRect { NSRect(x: 0, y: flow.frame.minY - 2, width: bounds.width, height: 12) }
    override func resetCursorRects() { addCursorRect(gripBand, cursor: .openHand) }
    override func hitTest(_ p: NSPoint) -> NSView? {
        gripBand.contains(convert(p, from: superview)) ? self : super.hitTest(p)
    }
    override func mouseDown(with e: NSEvent) {
        let y0 = convert(e.locationInWindow, from: nil).y, h0 = flow.frame.height
        guard gripBand.contains(NSPoint(x: bounds.midX, y: y0)) else { return super.mouseDown(with: e) }
        NSCursor.closedHand.push()
        while let ev = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let room = flow.frame.height + list.frame.height - CoverFlowGeometry.listMinHeight
            flowHeight = max(CoverFlowGeometry.flowMinHeight, min(h0 + y0 - convert(ev.locationInWindow, from: nil).y, room))
            needsLayout = true
            layoutSubtreeIfNeeded()
            if ev.type == .leftMouseUp { break }
        }
        NSCursor.pop()
    }
}

// Obj-C entry the Finder hook (imagekit.m) calls.
@objc public final class TPSCarousel: NSObject {
    @objc public static func makeView() -> NSView {
        return TPSContainer(frame: NSRect(x: 0, y: 0, width: 640, height: 520))
    }
    private static func c(_ v: NSView) -> TPSContainer? { v as? TPSContainer }
    @objc public static func adoptLegacyScrollers(_ sv: NSScrollView) {
        guard !(sv.verticalScroller is TPSLegacyScroller) else { return }
        sv.verticalScroller = TPSLegacyScroller()
        sv.horizontalScroller = TPSLegacyScroller()
        sv.scrollerStyle = .legacy
        sv.autohidesScrollers = true
    }

    @objc public static func update(_ container: NSView, items: [TPSItem]) {
        c(container)?.setRoots(items)
    }
    @objc public static func imageCount(_ container: NSView) -> Int { c(container)?.flow.images.count ?? 0 }
    @objc public static func thumbsPending(_ container: NSView) -> Int { c(container)?.thumbsPending ?? 0 }
    @objc public static func art(_ name: String) -> NSImage? { tpsArt(name) }
    // one SL list-header cell (Finder's list view draws its header with it): fill + right edge, the sorted cell's arrow
    @objc public static func drawHeaderCell(_ r: NSRect, piece: String, arrow: String?) { tpsDrawHeaderCell(r, piece, arrow: arrow) }
    // SL pixel art for views that draw it themselves (NSImageView): adds a nearest-neighbour @2x rep so Retina
    // doesn't smooth it
    private static var pixelArtCache: [String: NSImage] = [:]
    @objc public static func letClicksThrough(_ view: NSView) {   // recognizers above that hold clicks back (Quick Look's pan, Get Info's double-click) let this view's through
        var v = view.superview
        while let cur = v {
            for g in cur.gestureRecognizers where g.delaysPrimaryMouseButtonEvents && !(g.delegate is TPSScrollerExemption) {
                let ex = TPSScrollerExemption(g.delegate)
                objc_setAssociatedObject(g, &tpsExemptionKey, ex, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                g.delegate = ex
            }
            v = cur.superview
        }
    }
    @objc public static func pixelArt(_ name: String) -> NSImage? {
        if let i = pixelArtCache[name] { return i }
        guard let src = tpsArt(name), let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let r2 = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: cg.width * 2, pixelsHigh: cg.height * 2, bitsPerSample: 8,
                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)?
                .retagging(with: .sRGB) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r2)
        NSGraphicsContext.current?.imageInterpolation = .none
        NSGraphicsContext.current?.cgContext.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width * 2, height: cg.height * 2))
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: NSSize(width: cg.width, height: cg.height))
        img.addRepresentation(NSBitmapImageRep(cgImage: cg)); r2.size = img.size; img.addRepresentation(r2)
        pixelArtCache[name] = img
        return img
    }
    // an SL vector glyph (SArtFile PDF) from the bundle
    @objc public static func vector(_ name: String) -> NSImage? {
        tpsBundle?.url(forResource: name, withExtension: "pdf").flatMap { NSImage(contentsOf: $0) }
    }
    // an SL icon at its own 1x rep plus its own 2x rep (name.png + name@2x.png), sized in points
    private static var iconCache: [String: NSImage] = [:]
    @objc public static func icon(_ name: String) -> NSImage? {
        if let i = iconCache[name] { return i }
        let rep = { (n: String) in tpsBundle?.url(forResource: n, withExtension: "png").flatMap { try? Data(contentsOf: $0) }.flatMap { NSBitmapImageRep(data: $0) } }
        guard let r1 = rep(name) else { return nil }
        let img = NSImage(size: NSSize(width: r1.pixelsWide, height: r1.pixelsHigh))
        r1.size = img.size; img.addRepresentation(r1)
        if let r2 = rep(name + "@2x") { r2.size = img.size; img.addRepresentation(r2) }
        iconCache[name] = img
        return img
    }
    // a browser column (⌘3): SL's scroller, slot always reserved, the gutter gradient while there's nothing to scroll
    @objc public static func adoptBrowserColumnScroller(_ sv: NSScrollView) {
        adoptLegacyScrollers(sv)
        sv.autohidesScrollers = false
        (sv.verticalScroller as? TPSLegacyScroller)?.gutterArt = "column-gutter"
        sv.tile()                               // the column's resize corner is placed off the scroller's frame
    }
    @objc public static func rootCount(_ container: NSView) -> Int { c(container)?.list.roots.count ?? 0 }
    @objc public static func setContentInsetsTop(_ top: CGFloat, bottom: CGFloat, container: NSView) {
        guard let t = c(container), (t.topInset != top || t.bottomInset != bottom) else { return }
        t.topInset = top; t.bottomInset = bottom; t.needsLayout = true
    }
    @objc public static func setSelectedURLs(_ container: NSView, urls: [URL], active: URL?) {
        c(container)?.selectExternally(urls, active: active)
    }
    @objc public static func grabFocus(_ container: NSView) { c(container)?.grabFocusIfNeeded() }
    @objc public static func setHiddenToggleHandler(_ container: NSView, handler: @escaping @convention(block) () -> Void) {
        c(container)?.onToggleHidden = { handler() }
    }
    @objc public static func loadFolder(_ container: NSView, url: NSURL?, showHidden: Bool) {
        c(container)?.loadFolder(url as URL?, showHidden: showHidden)
    }
    // a virtual location (Trash without a resolvable folder, Recents, search results): Finder's own items, no folder
    // watch. YES = a live update of what's shown, re-listed in place with the selection kept (Finder's isn't pushed).
    @objc public static func loadItems(_ container: NSView, urls: [URL]) -> Bool {
        guard let t = c(container) else { return false }
        t.currentFolderURL = nil
        return t.loadItems(urls)
    }
    // a drag, fling or glide is under way: Finder's live updates wait for it
    @objc public static func isBusy(_ container: NSView) -> Bool { c(container)?.isBusy ?? false }
    @objc public static func setSelectionHandler(_ container: NSView, handler: @escaping @convention(block) ([URL]) -> Void) {
        c(container)?.onUserSelectNodes = { handler($0) }
    }
    @objc public static func setSelectionMovedHandler(_ container: NSView, handler: @escaping @convention(block) () -> Void) {
        c(container)?.onSelectionMoved = { handler() }
    }
    @objc public static func setFinderController(_ container: NSView, controller: NSResponder?) {
        c(container)?.finderController = controller
    }
    // what Finder sees selected: every selected row (nested too); the generation changes whenever it may have
    @objc public static func selectedURLs(_ container: NSView) -> [NSURL] {
        c(container)?.list.selectedURLs().map { $0 as NSURL } ?? []
    }
    @objc public static func selectionGeneration(_ container: NSView) -> Int { c(container)?.list.selectionGeneration ?? 0 }
    // Finder's context menu for the items (no items + background = the folder itself)
    @objc public static func setContextMenuHandler(_ container: NSView,
                                                   handler: @escaping @convention(block) (NSEvent, [NSURL], Bool) -> NSMenu?) {
        c(container)?.onContextMenu = { e, urls, bg in handler(e, urls.map { $0 as NSURL }, bg) }
    }
    // Finder's drop lifecycle: TPSDropPhase raw value, the drag, the target folder (nil = the ⌘4 folder);
    // returns the NSDragOperation for enter/update, 1/0 for perform
    @objc public static func setDropHandler(_ container: NSView,
                                            handler: @escaping @convention(block) (Int, NSDraggingInfo, NSURL?) -> UInt) {
        c(container)?.onDrop = { p, info, url in handler(p.rawValue, info, url as NSURL?) }
    }
    // Finder's TFENodePBWriterForDrag for a file, so drag-out is one of Finder's own drags
    @objc public static func label(for u: NSURL) -> Int { tpsLabel(u as URL) }
    @objc public static func setLabel(_ colour: Int, for u: NSURL) -> Bool { tpsSetLabel(u as URL, colour) }
    @objc public static func setLabelDrawer(_ d: @escaping @convention(block) (NSView, NSRect, Int) -> Void) { tpsLabelDrawer = d }
    @objc public static func setFinderPasteboardWriterProvider(_ p: @escaping @convention(block) (NSURL) -> NSPasteboardWriting?) {
        tpsFinderWriter = { p($0 as NSURL) }
    }
    // Finder's node actions: TPSNodeAction raw value (open / trash / spring), the items, NSEvent modifier flags
    @objc public static func setNodeActionHandler(_ container: NSView,
                                                  handler: @escaping @convention(block) (Int, [NSURL], UInt) -> Void) {
        c(container)?.onNodeAction = { a, urls, mods in handler(a.rawValue, urls.map { $0 as NSURL }, mods.rawValue) }
    }
    // Quick Look's zoom: the selected cover's screen rect (zero) and picture (nil) when it's url's
    @objc public static func coverZoomRect(_ container: NSView, url: NSURL) -> NSRect { c(container)?.flow.zoomSource(for: url as URL)?.0 ?? .zero }
    @objc public static func coverZoomImage(_ container: NSView, url: NSURL) -> NSImage? { c(container)?.flow.zoomSource(for: url as URL)?.1 }
    // Finder wants to edit this item's name: show SL's field; end(name) / end(nil) when done or cancelled
    @objc public static func beginRename(_ container: NSView, url: NSURL,
                                         end: @escaping @convention(block) (String?) -> Void) -> Bool {
        c(container)?.beginRename(url: url as URL, end: end) ?? false
    }
}
