// BruAppIconView.swift
//
// BrewStore — real app icons (v1.0.2).
//
// v1.0.0's BruAppIconView only ever drew a gradient + first letter:
// no view loaded the icon BruIpaInfo already extracted, and remote
// source icons (BruApp.iconURL) were never fetched at all. This
// file is the fix:
//   - BruIconCache: memory (NSCache) + disk (Cache/Icons/) cache.
//     Remote icons download once and are reused across launches;
//     local icon files (extracted at import, or picked in Edit)
//     are read off-main.
//   - BruIconLoader: one @MainActor loader per icon view; the
//     letter tile shows instantly as the placeholder, the real
//     image swaps in when it lands — no reload, no tap delay.
//   - BruAppIconView: same letter-tile fallback, now with image /
//     local-file / remote-URL inits. Every app row must pass the
//     real icon; the plain (name:size:) init stays for tweaks and
//     anything with no icon at all.
//
// Icons that live only in Assets.car have no PNG to extract —
// those apps keep the letter tile (documented in BUILD-NOTES.md).

import Foundation
import SwiftUI

// MARK: - Icon source

enum BruIconSource {
    case letter
    case image(UIImage)
    case localFile(URL)
    case remote(URL)

    /// Identity for `.task(id:)`: the loader must re-run when the
    /// icon source changes — e.g. reconcile backfills an icon
    /// (letter → local file) or Edit replaces one (new file name).
    /// v1.0.3: the old plain `.task` ran once per row, so a
    /// backfilled/replaced icon only appeared after the row was
    /// rebuilt (scroll away, tab switch, restart).
    var taskID: String {
        switch self {
        case .letter: return "letter"
        case .image: return "image"
        case .localFile(let url): return "file:" + url.path
        case .remote(let url): return "remote:" + url.absoluteString
        }
    }
}

// MARK: - Cache

/// Memory + disk cache for icons. Pure file/URL work, no SwiftUI.
/// Disk file for a remote URL is stable (FNV-1a of the URL +
/// its extension), so a relaunch reuses it without re-downloading.
enum BruIconCache {
    private static let memory = NSCache<NSString, UIImage>()

    static var iconsDir: URL { BruPaths.iconsURL }

    static func fileName(forRemoteURL url: URL) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let ext = url.pathExtension.lowercased()
        let suffix = (ext == "png" || ext == "jpg" || ext == "jpeg") ? ext : "png"
        return "remote-\(String(hash, radix: 16)).\(suffix)"
    }

    static func cachedLocalURL(forRemoteURL url: URL) -> URL? {
        let dest = iconsDir.appendingPathComponent(fileName(forRemoteURL: url))
        return FileManager.default.fileExists(atPath: dest.path) ? dest : nil
    }

    static func loadLocal(url: URL) -> UIImage? {
        let key = url.path as NSString
        if let cached = memory.object(forKey: key) { return cached }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        memory.setObject(image, forKey: key)
        return image
    }

    /// Remote icon: memory cache, then disk cache, then download
    /// once and store on disk. Never throws — nil on any failure.
    static func loadRemote(url: URL) async -> UIImage? {
        if let cached = cachedLocalURL(forRemoteURL: url) {
            return loadLocal(url: cached)
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: url.absoluteString as NSString)
        let dest = iconsDir.appendingPathComponent(fileName(forRemoteURL: url))
        try? FileManager.default.createDirectory(at: iconsDir, withIntermediateDirectories: true)
        try? data.write(to: dest)
        return image
    }
}

// MARK: - Loader (one per icon view)

@MainActor
final class BruIconLoader: ObservableObject {
    @Published var image: UIImage?
    private var loadedFor: String?

    /// v1.0.11: `loadedFor` is set ONLY when the load succeeds.
    /// The old code set it before the await, so a failed fetch
    /// (offline, bad URL) marked the icon done and the letter
    /// tile stuck until the row was rebuilt with a new taskID —
    /// a failed load that never retries, same class as the v1.0.3
    /// "failed fetch stays failed" bug. With the mark on success
    /// only, a later `.task` re-run (scroll away and back, tab
    /// switch) retries the fetch.
    func load(source: BruIconSource) async {
        switch source {
        case .letter, .image:
            return
        case .localFile(let url):
            let key = "file:" + url.path
            guard loadedFor != key else { return }
            let loaded = await Task.detached { BruIconCache.loadLocal(url: url) }.value
            guard loaded != nil else { return }
            loadedFor = key
            image = loaded
        case .remote(let url):
            let key = "remote:" + url.absoluteString
            guard loadedFor != key else { return }
            let loaded = await BruIconCache.loadRemote(url: url)
            guard loaded != nil else { return }
            loadedFor = key
            image = loaded
        }
    }
}

// MARK: - Icon view

struct BruAppIconView: View {
    let name: String
    let size: CGFloat
    let source: BruIconSource

    @StateObject private var loader = BruIconLoader()

    /// Letter tile only (tweaks, anything with no icon).
    init(name: String, size: CGFloat) {
        self.name = name
        self.size = size
        self.source = .letter
    }

    /// Already-loaded image (e.g. the signing sheet's BruIpaInfo).
    init(image: UIImage?, name: String, size: CGFloat) {
        self.name = name
        self.size = size
        self.source = image.map { .image($0) } ?? .letter
    }

    /// Icon PNG saved on disk (library rows: Cache/Icons or Apps/).
    init(localIconURL: URL?, name: String, size: CGFloat) {
        self.name = name
        self.size = size
        self.source = localIconURL.map { .localFile($0) } ?? .letter
    }

    /// Remote icon URL (source apps): cached, downloaded once.
    init(remoteIconURL: URL?, name: String, size: CGFloat) {
        self.name = name
        self.size = size
        self.source = remoteIconURL.map { .remote($0) } ?? .letter
    }

    var body: some View {
        Group {
            if let image = resolvedImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.22)
                        .fill(BrewStore.gradient)
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.42, weight: .bold))
                        .foregroundColor(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .task(id: source.taskID) { await loader.load(source: source) }
    }

    private var resolvedImage: UIImage? {
        switch source {
        case .letter:
            return nil
        case .image(let image):
            return image
        case .localFile, .remote:
            return loader.image
        }
    }
}
