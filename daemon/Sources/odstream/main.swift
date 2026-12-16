import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import VideoToolbox

// odstream: streaming session shell sketch. ScreenCaptureKit capture, hardware
// H.264 with zero B frames, frame fence, model cadence gating, and the text
// command syntax in Commands.swift. Dry run only: commands are parsed and
// fence-checked, never injected. No network transport yet.
//
//   odstream capture [--seconds 5] [--fps 30] [--scale 0.5] [--model-fps 4]
//                    [--out frames.h264] [--commands file] [--synthetic 1512x982]
//   odstream parse [--picture 1512x982]      parse stdin lines, print verdicts

setvbuf(stdout, nil, _IOLBF, 0)
var args = Array(CommandLine.arguments.dropFirst())

func option(_ name: String, _ def: String) -> String {
    if let i = args.firstIndex(of: name), i + 1 < args.count {
        let v = args[i + 1]; args.removeSubrange(i...i + 1); return v
    }
    return def
}

func die(_ msg: String) -> Never { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!); exit(1) }

private var timebase: mach_timebase_info_data_t = { var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return t }()
func machToNs(_ t: UInt64) -> UInt64 { t * UInt64(timebase.numer) / UInt64(timebase.denom) }
func nowNs() -> UInt64 { machToNs(mach_absolute_time()) }

func percentile(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return .nan }
    let s = xs.sorted()
    return s[min(s.count - 1, Int(Double(s.count - 1) * p + 0.5))]
}

func stat(_ xs: [Double]) -> String {
    String(format: "p50 %.2fms p95 %.2fms max %.2fms", percentile(xs, 0.5), percentile(xs, 0.95), xs.max() ?? .nan)
}

// MARK: Encoder

final class Encoder {
    private var session: VTCompressionSession?
    private let lock = NSLock()
    private var out: FileHandle?
    private(set) var encodeMs: [Double] = [], displayToEncodedMs: [Double] = []
    private(set) var bytes = 0, frames = 0, keyframes = 0, reordered = 0, dropped = 0
    private(set) var settings: [String] = []

    init(width: Int, height: Int, fps: Int, bitrate: Int, outPath: String?) {
        let spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
        ]
        let st = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard st == noErr, let s = session else { die("odstream: VTCompressionSessionCreate failed \(st)") }
        let props: [(CFString, CFTypeRef, String)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue, "RealTime"),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse, "AllowFrameReordering=false (zero B frames)"),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_ConstrainedHigh_AutoLevel, "ConstrainedHigh"),
            (kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber, "ExpectedFrameRate=\(fps)"),
            (kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber, "AverageBitRate=\(bitrate)"),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, (fps * 4) as CFNumber, "MaxKeyFrameInterval=\(fps * 4)"),
        ]
        for (k, v, name) in props {
            let r = VTSessionSetProperty(s, key: k, value: v)
            settings.append(r == noErr ? name : "\(name) FAILED \(r)")
        }
        settings.append("LowLatencyRateControl, hardware required")
        VTCompressionSessionPrepareToEncodeFrames(s)
        if let outPath {
            FileManager.default.createFile(atPath: outPath, contents: nil)
            out = FileHandle(forWritingAtPath: outPath)
        }
    }

    func encode(_ pb: CVPixelBuffer, pts: CMTime, displayNs: UInt64?) {
        guard let s = session else { return }
        let t0 = nowNs()
        VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: pts, duration: .invalid,
                                        frameProperties: nil, infoFlagsOut: nil) { [weak self] status, _, sb in
            self?.encoded(status: status, sb: sb, t0: t0, displayNs: displayNs)
        }
    }

    private func encoded(status: OSStatus, sb: CMSampleBuffer?, t0: UInt64, displayNs: UInt64?) {
        let t1 = nowNs()
        lock.lock(); defer { lock.unlock() }
        guard status == noErr, let sb, CMSampleBufferDataIsReady(sb) else { dropped += 1; return }
        frames += 1
        encodeMs.append(Double(t1 - t0) / 1e6)
        if let d = displayNs, t1 > d { displayToEncodedMs.append(Double(t1 - d) / 1e6) }
        bytes += CMSampleBufferGetTotalSampleSize(sb)
        let dts = CMSampleBufferGetDecodeTimeStamp(sb), pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if dts.isValid && dts != pts { reordered += 1 }
        let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]]
        let key = !((atts?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        if key { keyframes += 1 }
        if let out { out.write(annexB(sb, keyframe: key)) }
    }

    /// AVCC length-prefixed NAL units to Annex B, SPS and PPS before keyframes.
    private func annexB(_ sb: CMSampleBuffer, keyframe: Bool) -> Data {
        let start = Data([0, 0, 0, 1])
        var data = Data()
        if keyframe, let fmt = CMSampleBufferGetFormatDescription(sb) {
            for i in 0..<2 {
                var p: UnsafePointer<UInt8>?, n = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &n, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p {
                    data += start; data += Data(bytes: p, count: n)
                }
            }
        }
        guard let bb = CMSampleBufferGetDataBuffer(sb) else { return data }
        var len = 0
        var ptr: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) == noErr, let ptr else { return data }
        let raw = UnsafeRawPointer(ptr)
        var off = 0
        while off + 4 <= len {
            let n = Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
            data += start; data += Data(bytes: raw + off + 4, count: min(n, len - off - 4))
            off += 4 + n
        }
        return data
    }

    func finish() {
        if let s = session { VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid) }
        try? out?.close()
    }
}

// MARK: Capture

final class Shell: NSObject, SCStreamOutput, SCStreamDelegate {
    let encoder: Encoder
    let fence = FrameFence()
    let lock = NSLock()
    let modelIntervalNs: UInt64
    var lastModelFrame: UInt64 = 0
    var delivered = 0, idle = 0, modelFrames = 0
    var captureMs: [Double] = [], dirtyFraction: [Double] = []

    init(encoder: Encoder, modelFps: Double) {
        self.encoder = encoder
        modelIntervalNs = UInt64(1e9 / modelFps)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let a = atts.first, let raw = a[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
        // Change gating: ScreenCaptureKit marks unchanged frames idle and sends no pixels.
        guard status == .complete, let pb = CMSampleBufferGetImageBuffer(sb) else { idle += 1; return }
        var dirty: Double?
        if let rects = a[.dirtyRects] as? [NSDictionary] {
            let area = rects.compactMap { CGRect(dictionaryRepresentation: $0) }.reduce(0.0) { $0 + $1.width * $1.height }
            let scale = (a[.scaleFactor] as? Double) ?? 1
            let contentArea = Double(CVPixelBufferGetWidth(pb) * CVPixelBufferGetHeight(pb)) / max(scale * scale, 1)
            dirty = min(1, area / max(contentArea, 1))
        }
        ingest(pb, pts: CMSampleBufferGetPresentationTimeStamp(sb), displayNs: (a[.displayTime] as? UInt64).map(machToNs), dirty: dirty)
    }

    /// One changed frame from any source: fence it, apply model cadence, encode.
    func ingest(_ pb: CVPixelBuffer, pts: CMTime, displayNs: UInt64?, dirty: Double?) {
        let now = nowNs()
        delivered += 1
        if let d = displayNs, now > d { captureMs.append(Double(now - d) / 1e6) }
        if let dirty { dirtyFraction.append(dirty) }
        lock.lock()
        _ = fence.emit(at: now, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        // Model cadence: the transport carries every changed frame, the model samples the newest at its budget.
        if now - lastModelFrame >= modelIntervalNs { lastModelFrame = now; modelFrames += 1 }
        lock.unlock()
        encoder.encode(pb, pts: pts, displayNs: displayNs)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { print("stream stopped: \(error)") }

    /// Replays a command file against the live fence, so stale and fresh cases can be shown.
    /// Nothing is injected.
    func replay(_ lines: [String], scale: Double) {
        for raw in lines where !raw.hasPrefix("#") && !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            lock.lock()
            let line = expandLatest(raw, generation: fence.generation)
            let t0 = nowNs()
            let verdict: String
            do {
                let p = try parseCommand(line)
                switch fence.check(p, now: nowNs()) {
                case let .accept(age):
                    let pts = p.command.points.filter { !$0.relative }.map { "\(Int($0.x / scale)),\(Int($0.y / scale))" }
                    verdict = "accept" + (age.map { String(format: " age %.0fms", $0) } ?? "") + (pts.isEmpty ? "" : " screen \(pts.joined(separator: " "))") + " (dry run)"
                case let .reject(why): verdict = "reject: \(why)"
                }
            } catch { verdict = "parse error: \(error)" }
            let us = Double(nowNs() - t0) / 1000
            lock.unlock()
            print(String(format: "  %-34@ %@ [%.0fus]", line as NSString, verdict as NSString, us))
            Thread.sleep(forTimeInterval: 0.15)
        }
    }
}

@MainActor
func capture() async {
    let seconds = Double(option("--seconds", "5")) ?? 5
    let fps = Int(option("--fps", "30")) ?? 30
    let scale = Double(option("--scale", "0.5")) ?? 0.5
    let modelFps = Double(option("--model-fps", "4")) ?? 4
    let outPath = args.contains("--out") ? option("--out", "") : nil
    let commands = args.contains("--commands") ? option("--commands", "") : nil

    let synthetic = args.contains("--synthetic") ? option("--synthetic", "1512x982").split(separator: "x").compactMap { Int($0) } : nil

    let w: Int, h: Int, pointsWide: Int
    var stream: SCStream?
    var timer: DispatchSourceTimer?
    let enc: Encoder, shell: Shell
    if let synthetic, synthetic.count == 2 {
        // Synthetic source for hosts without Screen Recording: a gray desktop with one
        // moving 120x40 block, so each frame changes a small region like a UI update.
        (w, h, pointsWide) = (synthetic[0] & ~1, synthetic[1] & ~1, Int(Double(synthetic[0]) / (2 * scale)))
        enc = Encoder(width: w, height: h, fps: fps, bitrate: w * h * fps / 10, outPath: outPath)
        shell = Shell(encoder: enc, modelFps: modelFps)
        var pool: CVPixelBufferPool?
        let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                      kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        var n: Int64 = 0
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "odstream.synthetic"))
        t.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / fps))
        t.setEventHandler {
            var pb: CVPixelBuffer?
            guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let pb else { return }
            let born = nowNs()
            CVPixelBufferLockBaseAddress(pb, [])
            let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            memset(y, 110, yStride * h)
            memset(CVPixelBufferGetBaseAddressOfPlane(pb, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * h / 2)
            let bx = Int(n * 8) % (w - 120), by = h / 3
            for row in by..<(by + 40) { memset(y + row * yStride + bx, 235, 120) }
            CVPixelBufferUnlockBaseAddress(pb, [])
            shell.ingest(pb, pts: CMTime(value: n, timescale: CMTimeScale(fps)), displayNs: born, dirty: Double(120 * 40 * 2) / Double(w * h))
            n += 1
        }
        t.resume()
        timer = t
        print("synthetic source, picture \(w)x\(h), \(fps) fps, model cadence \(modelFps) fps")
    } else {
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) } catch {
            die("odstream: no Screen Recording permission or no displays: \(error)\nrun from a host that has the grant, or use --synthetic WxH to exercise the encoder")
        }
        guard let display = content.displays.first else { die("odstream: no display") }
        (w, h, pointsWide) = (Int(Double(display.width) * 2 * scale) & ~1, Int(Double(display.height) * 2 * scale) & ~1, display.width)
        let cfg = SCStreamConfiguration()
        cfg.width = w; cfg.height = h
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.queueDepth = 4
        cfg.showsCursor = true
        enc = Encoder(width: w, height: h, fps: fps, bitrate: w * h * fps / 10, outPath: outPath)
        shell = Shell(encoder: enc, modelFps: modelFps)
        let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg, delegate: shell)
        do {
            try s.addStreamOutput(shell, type: .screen, sampleHandlerQueue: DispatchQueue(label: "odstream.capture"))
            try await s.startCapture()
        } catch { die("odstream: capture failed: \(error)") }
        stream = s
        print("display \(display.width)x\(display.height) pt, picture \(w)x\(h), \(fps) fps cap, model cadence \(modelFps) fps")
    }
    print("encoder: " + enc.settings.joined(separator: ", "))
    let t0 = Date()
    if let commands, let text = try? String(contentsOfFile: commands, encoding: .utf8) {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        print("command replay against live fence:")
        shell.replay(text.components(separatedBy: "\n"), scale: Double(w) / Double(pointsWide))
    }
    let left = seconds - Date().timeIntervalSince(t0)
    if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
    if let stream { try? await stream.stopCapture() }
    timer?.cancel()
    enc.finish()
    let el = Date().timeIntervalSince(t0)

    print(String(format: "ran %.1fs: changed frames %d (%.1f fps), idle frames skipped %d, model frames %d", el, shell.delivered, Double(shell.delivered) / el, shell.idle, shell.modelFrames))
    print("display to delivery: " + stat(shell.captureMs))
    print("encode, submit to encoded: " + stat(enc.encodeMs))
    print("display to encoded: " + stat(enc.displayToEncodedMs))
    print(String(format: "encoded %d frames, %d keyframes, %d reordered (B frames), %d dropped, avg %.1f KB/frame, %.0f kbit/s", enc.frames, enc.keyframes, enc.reordered, enc.dropped, Double(enc.bytes) / Double(max(enc.frames, 1)) / 1024, Double(enc.bytes) * 8 / el / 1000))
    if !shell.dirtyFraction.isEmpty { print(String(format: "dirty area per changed frame: p50 %.1f%% p95 %.1f%%", percentile(shell.dirtyFraction, 0.5) * 100, percentile(shell.dirtyFraction, 0.95) * 100)) }
    if let outPath { print("wrote \(outPath)") }
}

let cmd = args.isEmpty ? "" : args.removeFirst()
switch cmd {
case "capture":
    await capture()
case "parse":
    let pic = option("--picture", "1512x982").split(separator: "x").compactMap { Int($0) }
    let fence = FrameFence()
    for _ in 0..<50 { _ = fence.emit(at: nowNs(), width: pic.first ?? 1512, height: pic.last ?? 982) }
    while let raw = readLine() {
        guard !raw.hasPrefix("#"), !raw.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
        let line = expandLatest(raw, generation: fence.generation)
        do {
            let p = try parseCommand(line)
            switch fence.check(p, now: nowNs()) {
            case .accept: print("ok     \(line)  ->  \(p.command)")
            case let .reject(why): print("reject \(line)  ->  \(why)")
            }
        } catch { print("error  \(line)  ->  \(error)") }
    }
default:
    die("usage: odstream capture|parse, see header of Sources/odstream/main.swift")
}
