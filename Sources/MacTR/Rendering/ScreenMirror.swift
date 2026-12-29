// ScreenMirror.swift — Captures a virtual display so it can be shown on the LCD
//
// macOS cannot drive the panel as a monitor, so a virtual display (e.g. made with
// BetterDisplay) stands in for it. Its contents arrive here via ScreenCaptureKit,
// already scaled to the panel's resolution.

import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import VideoToolbox

final class ScreenMirror: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {

    static let framesPerSecond = 30
    private static let retryDelay: TimeInterval = 2

    private let sampleQueue = DispatchQueue(label: "com.thermalvision.mirror")

    // All mutable state below is guarded by `lock`.
    private let lock = NSLock()
    private var wanted = false
    private var starting = false
    private var askedForAccess = false
    private var retryAt = Date.distantPast
    private var stream: SCStream?
    private var frame: (image: CGImage, number: Int)?
    private var frameNumber = 0
    private var currentProblem: String?

    /// Newest captured frame. `number` changes only when the picture does.
    var latest: (image: CGImage, number: Int)? { lock.withLock { frame } }

    /// Why nothing is being captured, for the menu bar status line.
    var problem: String? { lock.withLock { currentProblem } }

    /// Safe to call on every tick: does nothing while capture is running or starting.
    func start(width: Int, height: Int) {
        let shouldStart = lock.withLock {
            wanted = true
            guard stream == nil, !starting, Date() >= retryAt else { return false }
            starting = true
            return true
        }
        guard shouldStart else { return }

        guard CGPreflightScreenCaptureAccess() else {
            let ask = lock.withLock {
                defer { askedForAccess = true }
                return !askedForAccess
            }
            if ask { CGRequestScreenCaptureAccess() }
            failed("Allow Screen Recording, then restart MacTR")
            return
        }

        Task {
            do {
                let displays = try await SCShareableContent.current.displays
                guard let display = displays.first(where: {
                    Self.matchesPanel(width: $0.width, height: $0.height,
                                      panelWidth: width, panelHeight: height)
                }) else {
                    failed("No \(width)x\(height) virtual display found")
                    return
                }
                try await capture(display, width: width, height: height)
            } catch {
                failed("Screen capture failed: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        let old = lock.withLock {
            wanted = false
            frame = nil
            currentProblem = nil
            retryAt = .distantPast
            defer { stream = nil }
            return stream
        }
        old?.stopCapture { _ in }
    }

    /// Same shape as the panel, within 5%, so 1920x462 also fits a 1920x480 panel.
    /// Resolution may differ (HiDPI modes).
    static func matchesPanel(width: Int, height: Int, panelWidth: Int, panelHeight: Int) -> Bool {
        guard height > 0, panelHeight > 0 else { return false }
        let panel = Double(panelWidth) / Double(panelHeight)
        return abs(Double(width) / Double(height) / panel - 1) < 0.05
    }

    // MARK: - Private

    private func capture(_ display: SCDisplay, width: Int, height: Int) async throws {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.pixelFormat = kCVPixelFormatType_32BGRA
        // Bars when the shapes differ slightly. Must be a constant color: the property does
        // not retain its value, so a temporary CGColor crashes in SCStream.init.
        config.backgroundColor = .black
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Self.framesPerSecond))
        // We hold up to two frames (newest + one being encoded); leave the rest to the capturer.
        config.queueDepth = 5

        let new = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                           configuration: config, delegate: self)
        try new.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try await new.startCapture()

        let keep = lock.withLock {
            starting = false
            if wanted {
                stream = new
                currentProblem = nil
            }
            return wanted
        }
        if keep {
            log("[Mirror] Capturing display \(display.displayID) at \(width)x\(height)")
        } else {
            try? await new.stopCapture()  // stop() was called while we were starting
        }
    }

    private func failed(_ message: String) {
        let changed = lock.withLock {
            starting = false
            stream = nil
            frame = nil
            retryAt = Date() + Self.retryDelay
            defer { currentProblem = message }
            return currentProblem != message
        }
        if changed { log("[Mirror] \(message)") }
    }

    // MARK: - ScreenCaptureKit callbacks

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        // Unchanged screens deliver "idle" buffers that carry no picture.
        guard let pixels = sampleBuffer.imageBuffer else { return }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        guard let image else { return }
        lock.withLock {
            guard wanted else { return }
            frameNumber += 1
            frame = (image, frameNumber)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard lock.withLock({ self.stream === stream }) else { return }
        failed("Screen capture stopped: \(error.localizedDescription)")
    }
}
