import Foundation
import UIKit
import AVFoundation
import CoreMedia
import CoreVideo
import MobileVLCKit

// MARK: - VLC → AVSampleBufferDisplayLayer bridge (Picture in Picture for MKV & co.)
//
// MobileVLCKit 3.x has no Picture in Picture. iOS can only float a video that lives in an AVPlayerLayer or an
// AVSampleBufferDisplayLayer, so VLC is told to hand every decoded frame to us (libvlc "vmem" video callbacks,
// NV12) instead of drawing into its own view. Each frame lands in an IOSurface-backed CVPixelBuffer from a pool,
// is wrapped in a CMSampleBuffer marked "display immediately" (VLC already paces frames on its own clock) and is
// enqueued on an AVSampleBufferDisplayLayer. That same layer is shown inline and is the PiP content source, so
// auto-PiP works when the app goes to the home screen.
//
// The libvlc C functions are exported by MobileVLCKit.framework but are not part of its Swift module, so they are
// looked up at runtime with dlsym. If anything is missing the player falls back to VLC's normal view (no PiP).

typealias VmemLockCB = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> UnsafeMutableRawPointer?
typealias VmemUnlockCB = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafePointer<UnsafeMutableRawPointer?>?) -> Void
typealias VmemDisplayCB = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
typealias VmemFormatCB = @convention(c) (UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafeMutablePointer<CChar>?,
                                        UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?,
                                        UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?) -> UInt32
typealias VmemCleanupCB = @convention(c) (UnsafeMutableRawPointer?) -> Void
private typealias SetCallbacksFn = @convention(c) (UnsafeMutableRawPointer?, VmemLockCB?, VmemUnlockCB?, VmemDisplayCB?, UnsafeMutableRawPointer?) -> Void
private typealias SetFormatCallbacksFn = @convention(c) (UnsafeMutableRawPointer?, VmemFormatCB?, VmemCleanupCB?) -> Void

enum VLCVideoCallbacks {
    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    private static let setCallbacks: SetCallbacksFn? = {
        guard let s = dlsym(rtldDefault, "libvlc_video_set_callbacks") else { return nil }
        return unsafeBitCast(s, to: SetCallbacksFn.self)
    }()
    private static let setFormatCallbacks: SetFormatCallbacksFn? = {
        guard let s = dlsym(rtldDefault, "libvlc_video_set_format_callbacks") else { return nil }
        return unsafeBitCast(s, to: SetFormatCallbacksFn.self)
    }()

    /// True when this MobileVLCKit build exposes the callbacks we need.
    static var available: Bool { setCallbacks != nil && setFormatCallbacks != nil }

    /// The libvlc_media_player_t behind a VLCMediaPlayer (VLCKit's `-libVLCMediaPlayer`, a private bridging method).
    static func libvlcPlayer(_ p: VLCMediaPlayer) -> UnsafeMutableRawPointer? {
        let sel = NSSelectorFromString("libVLCMediaPlayer")
        guard p.responds(to: sel), let m = class_getInstanceMethod(type(of: p), sel) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UnsafeMutableRawPointer?
        let f = unsafeBitCast(method_getImplementation(m), to: Getter.self)
        return f(p, sel)
    }

    /// Routes the player's video into `sink`. Must be called before the player starts. Returns false if unsupported.
    @discardableResult
    static func attach(_ p: VLCMediaPlayer, to sink: VLCFrameSink) -> Bool {
        guard let setCallbacks, let setFormatCallbacks, let mp = libvlcPlayer(p) else { return false }
        let opaque = sink.opaquePointer
        setFormatCallbacks(mp, vmemFormat, vmemCleanup)
        setCallbacks(mp, vmemLock, vmemUnlock, vmemDisplay, opaque)
        return true
    }
}

private func sinkFrom(_ p: UnsafeMutableRawPointer?) -> VLCFrameSink? {
    guard let p else { return nil }
    return Unmanaged<VLCFrameSink>.fromOpaque(p).takeUnretainedValue()
}
private let vmemFormat: VmemFormatCB = { opaque, chroma, width, height, pitches, lines in
    guard let opaque, let sink = sinkFrom(opaque.pointee), let chroma, let width, let height, let pitches, let lines else { return 0 }
    return sink.setup(chroma: chroma, width: width, height: height, pitches: pitches, lines: lines)
}
private let vmemCleanup: VmemCleanupCB = { opaque in sinkFrom(opaque)?.cleanup() }
private let vmemLock: VmemLockCB = { opaque, planes in
    guard let sink = sinkFrom(opaque), let planes else { return nil }
    return sink.lock(planes)
}
private let vmemUnlock: VmemUnlockCB = { opaque, picture, _ in sinkFrom(opaque)?.unlock(picture) }
private let vmemDisplay: VmemDisplayCB = { opaque, picture in sinkFrom(opaque)?.display(picture) }

/// Receives VLC's decoded frames (on VLC's video output thread) and feeds the sample-buffer layer.
/// One sink per player screen. It is intentionally never deallocated (it is retained once for libvlc) because a
/// VLC video output can outlive the Swift player object for a moment while it shuts down; `shutdown()` drops the
/// heavy resources.
final class VLCFrameSink {
    private let lockObj = NSLock()
    private weak var layer: AVSampleBufferDisplayLayer?
    private let renderer: AVSampleBufferVideoRenderer
    private var pool: CVPixelBufferPool?
    private var width = 0, height = 0
    private var planeCount = 2
    private var pitch = [Int](repeating: 0, count: 2)
    private var planeLines = [Int](repeating: 0, count: 2)
    private var scratch: [UnsafeMutableRawPointer] = []
    /// Buffers handed to VLC by lock(), addressed by a small slot number (the "picture" VLC gives back to display()).
    private var slots = [CVPixelBuffer?](repeating: nil, count: 8)
    private var nextSlot = 0
    private var dead = false
    private(set) var latest: CVPixelBuffer?
    private var _frames = 0
    /// Frames enqueued on the layer since creation (used by the watchdog and the UI-test diagnostics).
    var framesDisplayed: Int { lockObj.lock(); defer { lockObj.unlock() }; return _frames }
    /// When false, frames are decoded but not enqueued (app in background without PiP).
    var enqueueEnabled = true
    /// Called on the main thread with the picture size when VLC (re)configures its video output.
    var onFormat: ((CGSize) -> Void)?

    private(set) lazy var opaquePointer: UnsafeMutableRawPointer = Unmanaged.passRetained(self).toOpaque()

    init(layer: AVSampleBufferDisplayLayer) {
        self.layer = layer
        self.renderer = layer.sampleBufferRenderer
    }

    func shutdown() {
        lockObj.lock()
        dead = true
        latest = nil
        slots = [CVPixelBuffer?](repeating: nil, count: slots.count)
        lockObj.unlock()
    }

    /// Clears the picture (new file) or recovers a renderer that iOS interrupted in the background.
    func flush(removeImage: Bool) {
        if removeImage { renderer.flush(removingDisplayedImage: true, completionHandler: nil) } else { renderer.flush() }
    }
    func recoverIfNeeded() {
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
    }

    // MARK: vmem callbacks (VLC video output thread)
    fileprivate func setup(chroma: UnsafeMutablePointer<CChar>, width w: UnsafeMutablePointer<UInt32>, height h: UnsafeMutablePointer<UInt32>,
                           pitches: UnsafeMutablePointer<UInt32>, lines: UnsafeMutablePointer<UInt32>) -> UInt32 {
        let W = Int(w.pointee), H = Int(h.pointee)
        guard W > 0, H > 0 else { return 0 }
        // NV12: what VideoToolbox decodes to, and what AVSampleBufferDisplayLayer shows natively ('420v').
        let fourcc: [CChar] = [0x4E, 0x56, 0x31, 0x32] // "NV12"
        for i in 0..<4 { chroma[i] = fourcc[i] }
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: W,
            kCVPixelBufferHeightKey as String: H,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var newPool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey as String: 4] as CFDictionary, attrs as CFDictionary, &newPool)
        var p0 = W, p1 = W, l0 = H, l1 = (H + 1) / 2
        if let newPool {
            var probe: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, newPool, &probe)
            if let probe, CVPixelBufferGetPlaneCount(probe) == 2 {
                p0 = CVPixelBufferGetBytesPerRowOfPlane(probe, 0); l0 = CVPixelBufferGetHeightOfPlane(probe, 0)
                p1 = CVPixelBufferGetBytesPerRowOfPlane(probe, 1); l1 = CVPixelBufferGetHeightOfPlane(probe, 1)
            }
        }
        pitches[0] = UInt32(p0); lines[0] = UInt32(l0)
        pitches[1] = UInt32(p1); lines[1] = UInt32(l1)
        lockObj.lock()
        freeScratch()
        // Fallback memory VLC can always write into (used only if a pool buffer can't be had).
        scratch = [malloc(p0 * l0)!, malloc(p1 * l1)!]
        pool = newPool
        width = W; height = H
        pitch = [p0, p1]; planeLines = [l0, l1]
        slots = [CVPixelBuffer?](repeating: nil, count: slots.count)
        lockObj.unlock()
        let size = CGSize(width: W, height: H)
        DispatchQueue.main.async { [weak self] in self?.onFormat?(size) }
        return 4
    }

    fileprivate func cleanup() {
        lockObj.lock()
        freeScratch()
        pool = nil
        slots = [CVPixelBuffer?](repeating: nil, count: slots.count)
        lockObj.unlock()
    }

    private func freeScratch() { scratch.forEach { free($0) }; scratch = [] }

    fileprivate func lock(_ planes: UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> UnsafeMutableRawPointer? {
        lockObj.lock(); defer { lockObj.unlock() }
        var pb: CVPixelBuffer?
        if !dead, let pool { CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb) }
        if let pb, CVPixelBufferGetPlaneCount(pb) == 2,
           CVPixelBufferGetBytesPerRowOfPlane(pb, 0) == pitch[0], CVPixelBufferGetBytesPerRowOfPlane(pb, 1) == pitch[1],
           CVPixelBufferLockBaseAddress(pb, []) == kCVReturnSuccess,
           let b0 = CVPixelBufferGetBaseAddressOfPlane(pb, 0), let b1 = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
            planes[0] = b0; planes[1] = b1
            let slot = nextSlot
            nextSlot = (nextSlot + 1) % slots.count
            slots[slot] = pb
            return UnsafeMutableRawPointer(bitPattern: slot + 1)
        }
        if scratch.count == 2 { planes[0] = scratch[0]; planes[1] = scratch[1] }
        return nil
    }

    fileprivate func unlock(_ picture: UnsafeMutableRawPointer?) {
        guard let picture else { return }
        let slot = Int(bitPattern: picture) - 1
        lockObj.lock()
        let pb = slots.indices.contains(slot) ? slots[slot] : nil
        lockObj.unlock()
        if let pb { CVPixelBufferUnlockBaseAddress(pb, []) }
    }

    fileprivate func display(_ picture: UnsafeMutableRawPointer?) {
        guard let picture else { return }
        let slot = Int(bitPattern: picture) - 1
        lockObj.lock()
        guard slots.indices.contains(slot), let pb = slots[slot], !dead else { lockObj.unlock(); return }
        slots[slot] = nil
        latest = pb
        let h = height
        lockObj.unlock()
        guard enqueueEnabled else { return }
        tagColor(pb, height: h)
        guard let sb = Self.sampleBuffer(pb) else { return }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        guard renderer.isReadyForMoreMediaData else { return }
        renderer.enqueue(sb)
        lockObj.lock(); _frames += 1; lockObj.unlock()
    }

    private func tagColor(_ pb: CVPixelBuffer, height: Int) {
        let hd = height >= 720
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, hd ? kCVImageBufferYCbCrMatrix_ITU_R_709_2 : kCVImageBufferYCbCrMatrix_ITU_R_601_4, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, hd ? kCVImageBufferColorPrimaries_ITU_R_709_2 : kCVImageBufferColorPrimaries_SMPTE_C, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    }

    static func sampleBuffer(_ pb: CVPixelBuffer) -> CMSampleBuffer? {
        var fmt: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &fmt) == noErr, let fmt else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescription: fmt, sampleTiming: &timing, sampleBufferOut: &sb) == noErr,
              let sb else { return nil }
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(atts) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }

    /// The last frame shown, as an image (screenshots).
    func snapshot() -> UIImage? {
        lockObj.lock(); let pb = latest; lockObj.unlock()
        guard let pb else { return nil }
        let ci = CIImage(cvPixelBuffer: pb)
        guard let cg = CIContext().createCGImage(ci, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
