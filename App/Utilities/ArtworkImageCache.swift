import CryptoKit
import SwiftUI
import UIKit

/// Two-tier (RAM `NSCache` + persistent `Caches/PlyxArtwork` disk) image cache with
/// in-flight request deduplication so game posters, heroes, logos, and screenshots
/// render instantly across view transitions and app relaunches.
final class ArtworkImageCache: @unchecked Sendable {
    static let shared = ArtworkImageCache()

    private let memoryCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 120 * 1024 * 1024 // ~120 MB decoded bitmap budget
        return cache
    }()

    private let diskDirectory: URL
    private let fileManager = FileManager.default
    private let session: URLSession
    private let lock = NSLock()
    private var inFlightTasks: [URL: Task<UIImage?, Never>] = [:]

    init() {
        let cachesBase = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        self.diskDirectory = cachesBase.appendingPathComponent("PlyxArtwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 256 * 1024 * 1024,
            diskPath: "PlyxArtworkURLCache"
        )
        config.timeoutIntervalForRequest = 20
        self.session = URLSession(configuration: config)
    }

    /// Synchronous L1 RAM lookup so SwiftUI renders already-cached images on frame 0 with zero flicker.
    func memoryImage(for url: URL) -> UIImage? {
        memoryCache.object(forKey: url as NSURL)
    }

    /// Loads an image from L1 RAM -> L2 Disk -> Network, deduplicating concurrent requests for the same URL.
    func image(for url: URL) async -> UIImage? {
        if let cached = memoryImage(for: url) {
            return cached
        }

        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inFlightTasks[url] {
                return existing
            }
            let created = Task<UIImage?, Never>(priority: .userInitiated) { [weak self] in
                guard let self else { return nil }
                defer {
                    self.lock.withLock {
                        self.inFlightTasks.removeValue(forKey: url)
                    }
                }
                return await self.loadFromDiskOrNetwork(url: url)
            }
            inFlightTasks[url] = created
            return created
        }

        return await task.value
    }

    /// Warms up the cache in the background for a batch of artwork URLs.
    func prefetch(_ urls: [URL]) {
        let unique = Array(Set(urls))
        guard !unique.isEmpty else { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                for url in unique {
                    if self.memoryImage(for: url) != nil { continue }
                    group.addTask {
                        _ = await self.image(for: url)
                    }
                }
            }
        }
    }

    /// Clears both RAM and disk artwork caches (e.g., when user forces a full artwork refresh).
    func clearAll() {
        memoryCache.removeAllObjects()
        lock.withLock {
            for task in inFlightTasks.values {
                task.cancel()
            }
            inFlightTasks.removeAll()
        }
        try? fileManager.removeItem(at: diskDirectory)
        try? fileManager.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Internal Helpers

    private func loadFromDiskOrNetwork(url: URL) async -> UIImage? {
        let diskURL = diskFileURL(for: url)

        // L2: Persistent disk cache
        if let diskData = try? Data(contentsOf: diskURL),
           let decoded = decodeImage(from: diskData) {
            storeInMemory(decoded, for: url)
            return decoded
        }

        // Network fetch
        do {
            let (data, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            guard let decoded = decodeImage(from: data) else {
                return nil
            }
            try? fileManager.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
            try? data.write(to: diskURL, options: .atomic)
            storeInMemory(decoded, for: url)
            return decoded
        } catch {
            return nil
        }
    }

    private func decodeImage(from data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    private func storeInMemory(_ image: UIImage, for url: URL) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        memoryCache.setObject(image, forKey: url as NSURL, cost: max(1, cost))
    }

    private func diskFileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent("\(hex).img", isDirectory: false)
    }
}

/// Drop-in cached replacement for SwiftUI `AsyncImage` backed by `ArtworkImageCache`.
/// Renders synchronously on frame 0 when the image is already in RAM, and falls back to
/// persistent disk cache before hitting the network.
struct CachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var loadedImage: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        let displayImage: UIImage? = {
            guard let url else { return nil }
            if loadedURL == url, let loadedImage {
                return loadedImage
            }
            return ArtworkImageCache.shared.memoryImage(for: url)
        }()

        Group {
            if let displayImage {
                content(Image(uiImage: displayImage))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else {
                loadedImage = nil
                loadedURL = nil
                return
            }
            if let cached = ArtworkImageCache.shared.memoryImage(for: url) {
                loadedImage = cached
                loadedURL = url
                return
            }
            let fetched = await ArtworkImageCache.shared.image(for: url)
            guard !Task.isCancelled else { return }
            loadedImage = fetched
            loadedURL = url
        }
    }
}
