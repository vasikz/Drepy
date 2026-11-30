import AVFoundation
import Combine
import CoreImage
import UIKit
import Vision

/// Runs the front camera, detects the body pose with Apple's Vision framework,
/// computes the knee angle and feeds the squat/fatigue engine (port of drepy.py).
final class PoseModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Phase { case countdown, active, done }

    @Published private(set) var phase: Phase = .countdown
    @Published private(set) var squatState: SquatTracker.State = .up
    @Published private(set) var repCount = 0
    @Published private(set) var effort = 0.0
    @Published private(set) var cameraDenied = false

    /// Called on the main thread once, when the engine decides the set is finished.
    var onFinished: ((SessionResult) -> Void)?

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "squat.pose")
    private let request = VNDetectHumanBodyPoseRequest()
    private let tracker = SquatTracker()
    private let fatigue = FatiguePredictor()
    private let ciContext = CIContext()

    // Only touched on `queue`
    private var internalPhase: Phase = .countdown
    private var activeFrom: TimeInterval = 0
    private var smoothed: Double?
    private var configured = false
    private var sessionStart: TimeInterval = 0
    private var deepestAngle = 999.0
    private var deepestJPEG: Data?

    // MARK: - Lifecycle

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            guard granted else {
                DispatchQueue.main.async { self.cameraDenied = true }
                return
            }
            self.queue.async {
                self.resetOnQueue()
                if !self.configured { self.configureSession() }
                if self.configured && !self.session.isRunning { self.session.startRunning() }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func resetOnQueue() {
        tracker.reset()
        fatigue.reset()
        smoothed = nil
        deepestAngle = 999.0
        deepestJPEG = nil
        internalPhase = .countdown
        activeFrom = ProcessInfo.processInfo.systemUptime + SquatConfig.startupDelay
        DispatchQueue.main.async { [weak self] in
            self?.phase = .countdown
            self?.squatState = .up
            self?.repCount = 0
            self?.effort = 0
        }
    }

    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = .vga640x480

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return
        }
        session.addOutput(output)

        // Upright (portrait) buffers so Vision coordinates map directly to the body
        if let conn = output.connection(with: .video) {
            if #available(iOS 17.0, *) {
                if conn.isVideoRotationAngleSupported(90) { conn.videoRotationAngle = 90 }
            } else if conn.isVideoOrientationSupported {
                conn.videoOrientation = .portrait
            }
        }

        session.commitConfiguration()
        configured = true
    }

    // MARK: - Frame processing (runs on `queue`)

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard internalPhase != .done,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = ProcessInfo.processInfo.systemUptime

        if internalPhase == .countdown {
            if now < activeFrom { return }
            internalPhase = .active
            tracker.reset()
            fatigue.reset()
            smoothed = nil
            sessionStart = now
            deepestAngle = 999.0
            deepestJPEG = nil
            DispatchQueue.main.async { [weak self] in self?.phase = .active }
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up)
        var rawAngle: Double?
        if (try? handler.perform([request])) != nil, let obs = request.results?.first {
            rawAngle = kneeAngle(obs,
                                 width: Double(CVPixelBufferGetWidth(buffer)),
                                 height: Double(CVPixelBufferGetHeight(buffer)))
        }

        // EMA smoothing, same weights as drepy.py
        if let raw = rawAngle {
            smoothed = smoothed.map { 0.7 * raw + 0.3 * $0 } ?? raw
        }
        let angle: Double? = rawAngle == nil ? nil : smoothed
        tracker.update(kneeAngle: angle, now: now, fatigue: fatigue)

        // Keep a photo of the deepest point of the whole session
        if let angle, angle < deepestAngle - 2, angle <= SquatConfig.downAngle + 20 {
            deepestAngle = angle
            deepestJPEG = jpeg(from: buffer)
        }

        let state = tracker.state
        let reps = tracker.repCount
        let eff = fatigue.fatiguePercent
        let finished = fatigue.isUnlocked
        var result: SessionResult?
        if finished {
            internalPhase = .done
            result = SessionResult(reps: reps, duration: now - sessionStart, photo: deepestJPEG)
            queue.async { [weak self] in self?.session.stopRunning() }
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.squatState != state { self.squatState = state }
            if self.repCount != reps { self.repCount = reps }
            if self.effort != eff { self.effort = eff }
            if let result, self.phase != .done {
                self.phase = .done
                self.onFinished?(result)
            }
        }
    }

    /// Mirrored like a selfie, small JPEG (~40 KB).
    private func jpeg(from buffer: CVPixelBuffer) -> Data? {
        let image = CIImage(cvPixelBuffer: buffer).oriented(.upMirrored)
        guard let cg = ciContext.createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.6)
    }

    /// Knee angle of the leg Vision is most confident about.
    private func kneeAngle(_ obs: VNHumanBodyPoseObservation, width: Double, height: Double) -> Double? {
        func px(_ p: VNRecognizedPoint) -> CGPoint {
            CGPoint(x: p.location.x * width, y: p.location.y * height)
        }
        func leg(_ hip: VNHumanBodyPoseObservation.JointName,
                 _ knee: VNHumanBodyPoseObservation.JointName,
                 _ ankle: VNHumanBodyPoseObservation.JointName) -> (angle: Double, confidence: Float)? {
            guard let h = try? obs.recognizedPoint(hip),
                  let k = try? obs.recognizedPoint(knee),
                  let a = try? obs.recognizedPoint(ankle) else { return nil }
            let conf = min(h.confidence, k.confidence, a.confidence)
            guard conf > 0.2 else { return nil }
            return (calculateAngle(px(h), px(k), px(a)), conf)
        }

        let left = leg(.leftHip, .leftKnee, .leftAnkle)
        let right = leg(.rightHip, .rightKnee, .rightAnkle)
        switch (left, right) {
        case let (l?, r?): return l.confidence >= r.confidence ? l.angle : r.angle
        case let (l?, nil): return l.angle
        case let (nil, r?): return r.angle
        default: return nil
        }
    }
}
