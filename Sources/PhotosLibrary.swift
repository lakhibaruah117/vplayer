import Foundation
import UIKit
import Photos
import AVFoundation
import Combine

/// Photos assets are addressed as `vpphoto://asset/<original file name>?id=<PHAsset localIdentifier>`.
/// The id is the stable identifier; the path only carries a display name/extension so existing
/// URL-based code (titles, badges, playlists, history) keeps working.
enum PhotoURL {
    static let scheme = "vpphoto"
    static func make(id: String, name: String) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "asset"
        let clean = name.replacingOccurrences(of: "/", with: "_")
        c.path = "/" + (clean.isEmpty ? "Video.mov" : clean)
        c.queryItems = [URLQueryItem(name: "id", value: id)]
        return c.url ?? URL(string: "\(scheme)://asset/Video.mov")!
    }
    static func id(of url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
    }
}

extension URL {
    var isPhotoAsset: Bool { scheme == PhotoURL.scheme }
    /// On-device media (a file or a Photos asset), as opposed to a web stream.
    var isLocalMedia: Bool { isFileURL || isPhotoAsset }
}

/// Reads videos straight from the Photos library with PhotoKit — nothing is copied into the app.
final class PhotosLibrary: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    static let shared = PhotosLibrary()

    @Published private(set) var status: PHAuthorizationStatus
    @Published private(set) var items: [MediaItem] = []
    @Published private(set) var loading = false

    let imageManager = PHCachingImageManager()
    private let queue = DispatchQueue(label: "photos.scan", qos: .userInitiated)
    private var registered = false
    private var meta: [String: (name: String, size: Int64)] = [:] // only touched on `queue`
    private var reloadPending = false

    var canRead: Bool { status == .authorized || status == .limited }
    var isLimited: Bool { status == .limited }
    var isDenied: Bool { status == .denied || status == .restricted }
    var notAsked: Bool { status == .notDetermined }

    private override init() {
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        super.init()
        if canRead { startObserving(); reload() }
    }

    func refreshStatus() {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if s != status {
            status = s
            if canRead { startObserving(); reload() } else { items = [] }
        }
    }

    func requestAccess(_ done: (() -> Void)? = nil) {
        UserDefaults.standard.set(true, forKey: "vp.photosAsked")
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { s in
            DispatchQueue.main.async {
                self.status = s
                if self.canRead { self.startObserving(); self.reload() }
                done?()
            }
        }
    }

    /// For limited access: lets the user add more videos to what VPlayer can see.
    func presentLimitedPicker() {
        guard let vc = UIApplication.topViewController() else { return }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: vc) { _ in
            DispatchQueue.main.async { self.reload() }
        }
    }

    private func startObserving() {
        guard !registered else { return }
        registered = true
        PHPhotoLibrary.shared().register(self)
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        DispatchQueue.main.async {
            guard !self.reloadPending else { return }
            self.reloadPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.reloadPending = false; self.reload() }
        }
    }

    func reload() {
        guard canRead else { items = []; return }
        loading = true
        queue.async {
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
            let result = PHAsset.fetchAssets(with: .video, options: opts)
            var out: [MediaItem] = []
            out.reserveCapacity(result.count)
            var durations: [(URL, Double)] = []
            result.enumerateObjects { a, _, _ in
                let key = a.localIdentifier + "|" + String(a.modificationDate?.timeIntervalSince1970 ?? 0)
                let m: (name: String, size: Int64)
                if let cached = self.meta[key] { m = cached } else { m = Self.resourceInfo(a); self.meta[key] = m }
                let url = PhotoURL.make(id: a.localIdentifier, name: m.name)
                let created = a.creationDate ?? a.modificationDate ?? .distantPast
                out.append(MediaItem(url: url, size: m.size, date: created, dateAdded: created, duration: a.duration, source: .photos))
                durations.append((url, a.duration))
            }
            DispatchQueue.main.async {
                PlaybackStore.shared.setDurations(durations)
                self.items = out; self.loading = false
            }
        }
    }

    private static func resourceInfo(_ a: PHAsset) -> (name: String, size: Int64) {
        let res = PHAssetResource.assetResources(for: a)
        let original = res.first { $0.type == .video } ?? res.first
        let current = res.first { $0.type == .fullSizeVideo } ?? original
        let name = original?.originalFilename ?? "Video.mov"
        var size: Int64 = 0
        // "fileSize" is a long-standing (undocumented) KVC key; guarded so a missing key can't crash.
        if let r = current, r.responds(to: NSSelectorFromString("fileSize")), let n = r.value(forKey: "fileSize") as? NSNumber { size = n.int64Value }
        return (name, size)
    }

    /// Removes deleted assets from the list right away (the change observer reloads shortly after).
    func drop(_ urls: Set<URL>) {
        let ids = Set(urls.compactMap(PhotoURL.id(of:)))
        guard !ids.isEmpty else { return }
        items.removeAll { PhotoURL.id(of: $0.url).map(ids.contains) ?? false }
    }

    /// Permanently deletes Photos videos in one change block, so iOS asks once (and keeps them in Recently Deleted).
    /// Asks for read/write access first if needed. Completion on main: (deleted URLs, error message).
    func deleteAssets(_ urls: [URL], completion: @escaping ([URL], String?) -> Void) {
        let run = {
            let ids = urls.compactMap(PhotoURL.id(of:))
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            guard assets.count > 0 else { completion([], "These videos are no longer in your Photos library."); return }
            var found = Set<String>()
            assets.enumerateObjects { a, _, _ in found.insert(a.localIdentifier) }
            PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.deleteAssets(assets) }) { ok, err in
                DispatchQueue.main.async {
                    if ok {
                        let done = urls.filter { PhotoURL.id(of: $0).map(found.contains) ?? false }
                        completion(done, nil)
                    } else {
                        let ns = err as NSError?
                        // The user tapped "Don't Allow" on the system prompt: not an error worth shouting about.
                        if ns?.domain == "PHPhotosErrorDomain" && ns?.code == 3072 { completion([], nil) }
                        else { completion([], err?.localizedDescription ?? "Photos didn't delete the video.") }
                    }
                }
            }
        }
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if s == .authorized || s == .limited { run(); return }
        if s == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { ns in
                DispatchQueue.main.async {
                    self.status = ns
                    if ns == .authorized || ns == .limited { run() }
                    else { completion([], "VPlayer needs Photos access to delete videos. Turn it on in Settings › VPlayer › Photos.") }
                }
            }
            return
        }
        completion([], "VPlayer needs full Photos access to delete videos. Turn it on in Settings › VPlayer › Photos (Full Access).")
    }

    func asset(for url: URL) -> PHAsset? {
        guard let id = PhotoURL.id(of: url) else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    /// Thumbnail (may call back twice: a quick degraded image, then the final one). Main thread.
    func thumbnail(for url: URL, size: CGSize = CGSize(width: 480, height: 270), completion: @escaping (UIImage?, Bool) -> Void) {
        guard canRead, let a = asset(for: url) else { completion(nil, true); return }
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic
        o.resizeMode = .fast
        o.isNetworkAccessAllowed = true
        imageManager.requestImage(for: a, targetSize: size, contentMode: .aspectFill, options: o) { img, info in
            let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            DispatchQueue.main.async { completion(img, !degraded) }
        }
    }

    /// Loads a playable AVAsset; iCloud-only videos are fetched/streamed with progress (0…1, any thread).
    @discardableResult
    func requestAVAsset(for url: URL, progress: @escaping (Double) -> Void, completion: @escaping (AVAsset?, String?) -> Void) -> PHImageRequestID? {
        guard canRead else { completion(nil, "VPlayer doesn't have access to Photos. Allow it in Settings › VPlayer › Photos."); return nil }
        guard let a = asset(for: url) else { completion(nil, "This video is no longer in your Photos library."); return nil }
        let o = PHVideoRequestOptions()
        o.isNetworkAccessAllowed = true
        // Full-quality original (iCloud originals are downloaded), never the degraded fast/medium format.
        o.deliveryMode = .highQualityFormat
        o.version = .current
        o.progressHandler = { p, _, _, _ in progress(p) }
        return PHImageManager.default().requestAVAsset(forVideo: a, options: o) { asset, _, info in
            var msg: String?
            if asset == nil {
                if let e = info?[PHImageErrorKey] as? Error { msg = e.localizedDescription }
                else if (info?[PHImageCancelledKey] as? Bool) == true { msg = nil }
                else { msg = "Couldn't load this video from Photos." }
            }
            completion(asset, msg)
        }
    }

    func cancel(_ id: PHImageRequestID) { PHImageManager.default().cancelImageRequest(id) }
}

extension UIApplication {
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var vc = scene?.windows.first { $0.isKeyWindow }?.rootViewController ?? scene?.windows.first?.rootViewController
        while let p = vc?.presentedViewController { vc = p }
        return vc
    }
}
