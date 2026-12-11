import AVFoundation
import AppKit
import ImageIO
import Observation
import UniformTypeIdentifiers

struct ClipItem: Identifiable, Hashable {
    enum Kind { case video, image }
    let url: URL
    let kind: Kind
    let date: Date
    let size: Int64
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }

    init(url: URL) {
        self.url = url
        let ext = url.pathExtension.lowercased()
        kind = ["png", "jpg", "jpeg", "heic", "tiff", "gif"].contains(ext) ? .image : .video
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
        date = v?.creationDate ?? .distantPast
        size = Int64(v?.fileSize ?? 0)
    }
}

/// Files under ~/Movies/DevBoard. Thumbnails are small, generated on demand and kept in a bounded cache.
/// Saved videos are shrunk in the background (see `ClipCompactor`); pins live in UserDefaults.
@MainActor @Observable
final class ClipLibrary {
    let root: URL
    let clipsDir: URL
    let shotsDir: URL
    private(set) var items: [ClipItem] = []
    private(set) var pinned: Set<String>
    /// The clip being shrunk right now.
    private(set) var compacting: URL?
    /// Whether saved clips should be shrunk (a setting).
    @ObservationIgnored var autoCompact: () -> Bool = { true }

    @ObservationIgnored private let thumbs = NSCache<NSURL, NSImage>()
    @ObservationIgnored private var durations: [URL: Double] = [:]
    @ObservationIgnored private var compactQueue: [URL] = []
    @ObservationIgnored private var compactTask: Task<Void, Never>?
    @ObservationIgnored private var compactChecked: Set<URL> = []
    private static let pinsKey = "pinnedClips"

    init() {
        let fm = FileManager.default
        root = fm.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("DevBoard")
        clipsDir = root.appendingPathComponent("Clips")
        shotsDir = root.appendingPathComponent("Screenshots")
        pinned = Set(UserDefaults.standard.stringArray(forKey: Self.pinsKey) ?? [])
        for dir in [clipsDir, shotsDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // Leftovers from a compaction cut short by quitting.
        for f in (try? fm.contentsOfDirectory(at: clipsDir, includingPropertiesForKeys: nil)) ?? []
        where f.lastPathComponent.hasPrefix(ClipCompactor.tempPrefix) {
            try? fm.removeItem(at: f)
        }
        thumbs.countLimit = 150
        thumbs.totalCostLimit = 24 * 1024 * 1024
    }

    func reload() {
        let fm = FileManager.default
        var found: [ClipItem] = []
        for dir in [clipsDir, shotsDir] {
            let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
                                                     options: [.skipsHiddenFiles])) ?? []
            found += urls.filter { ["mp4", "mov", "m4v", "png", "jpg", "jpeg", "heic", "gif"].contains($0.pathExtension.lowercased()) }
                .map(ClipItem.init(url:))
        }
        items = sorted(found)
        for item in found where item.kind == .video && !compactChecked.contains(item.url) && compacting != item.url {
            compactLater(item.url)
        }
    }

    func add(_ url: URL) {
        let item = ClipItem(url: url)
        items = sorted(items.filter { $0.url != url } + [item])
        if item.kind == .video {
            compactChecked.remove(url)
            compactLater(url)
        }
    }

    func trash(_ item: ClipItem) {
        try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
        items.removeAll { $0.url == item.url }
        thumbs.removeObject(forKey: item.url as NSURL)
        compactQueue.removeAll { $0 == item.url }
        if pinned.remove(pinKey(item.url)) != nil { savePins() }
    }

    // MARK: Pins

    func isPinned(_ item: ClipItem) -> Bool { pinned.contains(pinKey(item.url)) }

    func togglePin(_ item: ClipItem) {
        let key = pinKey(item.url)
        if pinned.remove(key) == nil { pinned.insert(key) }
        savePins()
        items = sorted(items)
    }

    private func pinKey(_ url: URL) -> String { url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent }
    private func savePins() { UserDefaults.standard.set(pinned.sorted(), forKey: Self.pinsKey) }

    /// Pinned first, then newest first.
    private func sorted(_ list: [ClipItem]) -> [ClipItem] {
        list.sorted { a, b in
            let pa = isPinned(a), pb = isPinned(b)
            return pa != pb ? pa : a.date > b.date
        }
    }

    // MARK: Rename

    /// Renames the file in place (extension kept) and returns the renamed item.
    func rename(_ item: ClipItem, to name: String) throws -> ClipItem {
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.hasPrefix("."), clean != item.name else { return item }
        guard compacting != item.url else {
            throw NSError(domain: "DevBoard", code: 20, userInfo: [NSLocalizedDescriptionKey: "Still shrinking this clip, try again in a moment"])
        }
        let dest = item.url.deletingLastPathComponent().appendingPathComponent(clean).appendingPathExtension(item.url.pathExtension)
        let caseOnly = dest.path.lowercased() == item.url.path.lowercased()
        if !caseOnly, FileManager.default.fileExists(atPath: dest.path) {
            throw NSError(domain: "DevBoard", code: 21, userInfo: [NSLocalizedDescriptionKey: "There's already a file called \(clean)"])
        }
        try FileManager.default.moveItem(at: item.url, to: dest)

        if pinned.remove(pinKey(item.url)) != nil {
            pinned.insert(pinKey(dest))
            savePins()
        }
        if let t = thumbs.object(forKey: item.url as NSURL) {
            thumbs.removeObject(forKey: item.url as NSURL)
            thumbs.setObject(t, forKey: dest as NSURL)
        }
        durations[dest] = durations.removeValue(forKey: item.url)
        compactQueue = compactQueue.map { $0 == item.url ? dest : $0 }
        if compactChecked.remove(item.url) != nil { compactChecked.insert(dest) }
        let renamed = ClipItem(url: dest)
        items = sorted(items.filter { $0.url != item.url } + [renamed])
        return renamed
    }

    // MARK: Compact storage

    /// Re-checks every video, e.g. after compaction is switched on.
    func compactExisting() {
        compactChecked.removeAll()
        for item in items where item.kind == .video && compacting != item.url { compactLater(item.url) }
    }

    /// One clip at a time, in the background, at utility priority.
    private func compactLater(_ url: URL) {
        guard autoCompact(), !compactQueue.contains(url) else { return }
        compactQueue.append(url)
        guard compactTask == nil else { return }
        compactTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))   // let launch or the save that queued it settle
            while let self, let url = self.nextCompaction() {
                self.compacting = url
                let shrunk = await ClipCompactor.compact(url)
                self.compacting = nil
                self.compactChecked.insert(url)
                if shrunk, let i = self.items.firstIndex(where: { $0.url == url }) {
                    self.items[i] = ClipItem(url: url)
                }
            }
            self?.compactTask = nil
        }
    }

    private func nextCompaction() -> URL? {
        guard autoCompact() else {
            compactQueue.removeAll()
            return nil
        }
        return compactQueue.isEmpty ? nil : compactQueue.removeFirst()
    }

    /// A free name in ~/Downloads.
    func downloadURL(for item: ClipItem, ext: String) -> URL {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var url = dir.appendingPathComponent(item.name).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(item.name) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    func newURL(prefix: String, ext: String, screenshot: Bool = false) -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "\(prefix) \(f.string(from: .now))"
        let dir = screenshot ? shotsDir : clipsDir
        var url = dir.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    func cachedThumbnail(_ item: ClipItem) -> NSImage? { thumbs.object(forKey: item.url as NSURL) }
    func duration(_ item: ClipItem) -> Double? { durations[item.url] }

    func thumbnail(_ item: ClipItem, maxPixel: CGFloat = 480) async -> NSImage? {
        if let t = thumbs.object(forKey: item.url as NSURL) { return t }
        let url = item.url
        let result: (CGImage, Double?)?
        switch item.kind {
        case .image:
            result = await Task.detached(priority: .utility) {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                      ] as CFDictionary) else { return nil }
                return (img, nil)
            }.value
        case .video:
            let asset = AVURLAsset(url: url)
            let dur = try? await asset.load(.duration).seconds
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
            let at = CMTime(seconds: min(0.5, (dur ?? 1) / 2), preferredTimescale: 600)
            if let img = try? await gen.image(at: at).image { result = (img, dur) } else { result = nil }
        }
        guard let (cg, dur) = result else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbs.setObject(image, forKey: url as NSURL, cost: cg.width * cg.height * 4)
        if let dur { durations[url] = dur }
        return image
    }

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }

    /// File URL plus, for images, the raw bytes (no decoded copy is made).
    static func copyToPasteboard(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            item.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
        }
        pb.writeObjects([item])
    }

    /// Decodes an image no larger than `maxPixel` on its long edge.
    nonisolated static func downsampled(_ url: URL, maxPixel: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
