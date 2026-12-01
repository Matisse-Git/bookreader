import CryptoKit
import SwiftUI
import UIKit

/// Loads covers from disk or the network, with a memory cache and a disk cache for remote images.
actor ImageStore {
    static let shared = ImageStore()

    private let memory: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 80 << 20
        return c
    }()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    func image(for url: URL, maxPixel: CGFloat) async -> UIImage? {
        let key = "\(url.absoluteString)#\(Int(maxPixel))" as NSString
        if let cached = memory.object(forKey: key) { return cached }
        if let task = inFlight[key as String] { return await task.value }
        let task = Task<UIImage?, Never> {
            if url.isFileURL {
                return await Task.detached(priority: .userInitiated) { ImageDecoding.image(url: url, maxPixel: maxPixel) }.value
            }
            let file = AppPaths.remoteImages.appendingPathComponent(Self.hash(Self.diskKey(url)))
            if FileManager.default.fileExists(atPath: file.path) {
                return await Task.detached(priority: .userInitiated) { ImageDecoding.image(url: file, maxPixel: maxPixel) }.value
            }
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
            try? data.write(to: file)
            return ImageDecoding.image(data: data, maxPixel: maxPixel)
        }
        inFlight[key as String] = task
        let image = await task.value
        inFlight[key as String] = nil
        if let image {
            memory.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
        }
        return image
    }

    func clearMemory() { memory.removeAllObjects() }

    /// Home Server covers are kept whichever address (home Wi-Fi or Tailscale) they came from.
    nonisolated static func diskKey(_ url: URL) -> String {
        guard url.path.hasPrefix("/api/v1/"), var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.queryItems = c.queryItems?.filter { $0.name != "key" }
        return "bookreader-server:" + c.path + "?" + (c.query ?? "")
    }

    nonisolated static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// An image from a list of URLs: the first one that loads wins (MangaDex cover, then the first page).
struct CachedImage<Placeholder: View>: View {
    var urls: [URL]
    var maxPixel: CGFloat = 500
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder()
            }
        }
        .task(id: urls) {
            for url in urls {
                if let loaded = await ImageStore.shared.image(for: url, maxPixel: maxPixel) {
                    image = loaded
                    return
                }
            }
            image = nil
        }
    }
}
