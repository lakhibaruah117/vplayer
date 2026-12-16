import UIKit
import AVFoundation
import CryptoKit
import MobileVLCKit

final class Thumbnails: NSObject {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "thumbs", qos: .utility, attributes: .concurrent)
    private var vlcQueue: [(URL, (UIImage?) -> Void)] = []
    private var vlcBusy = false
    private var activeThumbnailer: VLCMediaThumbnailer?
    private var activeURL: URL?
    private var activeCompletion: ((UIImage?) -> Void)?
    private var pending: [String: [(UIImage?) -> Void]] = [:]
    private let lock = NSLock()

    private func file(for url: URL) -> URL {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
        let digest = SHA256.hash(data: Data((url.path + "\(mtime)").utf8)).map { String(format: "%02x", $0) }.joined()
        return Paths.caches.appendingPathComponent(String(digest.prefix(32)) + ".jpg")
    }

    private func cacheKey(_ url: URL) -> String { url.isPhotoAsset ? url.absoluteString : url.path }
    func forget(_ url: URL) { cache.removeObject(forKey: cacheKey(url) as NSString) }
    /// Memory + disk thumbnail of a video that is about to be deleted (call before the file goes: the disk key uses its date).
    func purge(_ url: URL) {
        forget(url)
        if url.isFileURL { try? FileManager.default.removeItem(at: file(for: url)) }
    }
    func clearAll() {
        cache.removeAllObjects()
        try? FileManager.default.removeItem(at: Paths.caches)
    }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: cacheKey(url) as NSString) }

    func thumbnail(for url: URL, completion: @escaping (UIImage?) -> Void) {
        if url.isPhotoAsset {
            // Straight from Photos (PHCachingImageManager); may deliver a quick low-res image first.
            if let c = cached(url) { completion(c); return }
            let k = cacheKey(url)
            PhotosLibrary.shared.thumbnail(for: url) { img, isFinal in
                if isFinal, let img { self.cache.setObject(img, forKey: k as NSString) }
                if img != nil || isFinal { completion(img) }
            }
            return
        }
        guard url.isFileURL else { completion(nil); return }
        if let c = cached(url) { completion(c); return }
        let key = url.path
        lock.lock()
        if pending[key] != nil { pending[key]!.append(completion); lock.unlock(); return }
        pending[key] = [completion]
        lock.unlock()
        let finish: (UIImage?) -> Void = { img in
            if let img { self.cache.setObject(img, forKey: key as NSString) }
            self.lock.lock(); let cbs = self.pending.removeValue(forKey: key) ?? []; self.lock.unlock()
            DispatchQueue.main.async { cbs.forEach { $0(img) } }
        }
        queue.async {
            let f = self.file(for: url)
            if let d = try? Data(contentsOf: f), let img = UIImage(data: d) { finish(img); return }
            let ext = url.pathExtension.lowercased()
            if MediaFormats.isAudio(url) {
                // embedded album art (ID3 / iTunes metadata), else the styled audio tile
                let img = Self.audioArtwork(url)
                if let img { try? img.jpegData(compressionQuality: 0.8)?.write(to: f) }
                finish(img); return
            }
            if MediaFormats.avNative.contains(ext), let img = self.avThumb(url) {
                try? img.jpegData(compressionQuality: 0.75)?.write(to: f)
                finish(img); return
            }
            DispatchQueue.main.async {
                self.enqueueVLC(url) { img in
                    if let img { try? img.jpegData(compressionQuality: 0.75)?.write(to: f) }
                    finish(img)
                }
            }
        }
    }

    static func audioArtwork(_ url: URL) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let dur = CMTimeGetSeconds(asset.duration)
        if dur.isFinite && dur > 0 { PlaybackStore.shared.setDuration(dur, for: url) }
        for item in asset.commonMetadata where item.commonKey == .commonKeyArtwork {
            if let d = item.dataValue, let img = UIImage(data: d) { return img }
        }
        return nil
    }

    private func avThumb(_ url: URL) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let dur = CMTimeGetSeconds(asset.duration)
        if dur.isFinite && dur > 0 { PlaybackStore.shared.setDuration(dur, for: url) }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 480)
        let t = CMTime(seconds: dur.isFinite && dur > 4 ? min(dur * 0.2, 60) : 0, preferredTimescale: 600)
        guard let cg = try? gen.copyCGImage(at: t, actualTime: nil) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: VLC thumbnailer (MKV/AVI/etc.), serialized
    private func enqueueVLC(_ url: URL, _ cb: @escaping (UIImage?) -> Void) {
        vlcQueue.append((url, cb))
        pumpVLC()
    }
    private func pumpVLC() {
        guard !vlcBusy, !vlcQueue.isEmpty else { return }
        vlcBusy = true
        let (url, cb) = vlcQueue.removeFirst()
        activeURL = url; activeCompletion = cb
        let media = VLCMedia(url: url)
        let t = VLCMediaThumbnailer(media: media, andDelegate: self)
        t.snapshotPosition = 0.2
        t.thumbnailWidth = 480
        t.thumbnailHeight = 270
        activeThumbnailer = t
        t.fetchThumbnail()
        // Safety timeout
        let current = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.activeThumbnailer === current else { return }
            self.completeVLC(nil)
        }
    }
    private func completeVLC(_ img: UIImage?) {
        if let t = activeThumbnailer, let url = activeURL {
            let ms = Double(t.media.length.intValue)
            if ms > 0 { PlaybackStore.shared.setDuration(ms / 1000, for: url) }
        }
        let cb = activeCompletion
        activeThumbnailer = nil; activeURL = nil; activeCompletion = nil
        vlcBusy = false
        cb?(img)
        pumpVLC()
    }
}

extension Thumbnails: VLCMediaThumbnailerDelegate {
    func mediaThumbnailerDidTimeOut(_ mediaThumbnailer: VLCMediaThumbnailer) {
        guard mediaThumbnailer === activeThumbnailer else { return }
        completeVLC(nil)
    }
    func mediaThumbnailer(_ mediaThumbnailer: VLCMediaThumbnailer, didFinishThumbnail thumbnail: CGImage) {
        guard mediaThumbnailer === activeThumbnailer else { return }
        completeVLC(UIImage(cgImage: thumbnail))
    }
}
