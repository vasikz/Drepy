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
    @Published private(set) var cameraUnavailable = false

    /// Called on the main thread once, when the engine decides the set is finished.
    var onFinished: ((SessionResult) -> Void)?

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "squat.pose")
    private let request = VNDetectHumanBodyPoseRequest()
    private let tracker = SquatTracker()
    private let fatigue = FatiguePredictor()

    // Updated on the main queue to invalidate a pending camera permission callback.
    private var requestID: UUID?

    // Only touched on `queue`
    private var internalPhase: Phase = .countdown
    private var activeFrom: TimeInterval = 0
    private var smoothed: Double?
    private var configured = false
    private var sessionStart: TimeInterval = 0
    private var includePhoto = false
    private var deepestAngle = Double.infinity
    private var workoutPhoto: Data?
    private let ciContext = CIContext()

    // MARK: - Lifecycle

    func start(includePhoto: Bool) {
        let id = UUID()
        requestID = id
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.requestID == id else { return }
                guard granted else {
                    self.cameraDenied = true
                    return
                }
                self.queue.async {
                    self.resetOnQueue()
                    self.includePhoto = includePhoto
                    if !self.configured { self.configureSession() }
                    guard self.configured else {
                        DispatchQueue.main.async {
                            if self.requestID == id { self.cameraUnavailable = true }
                        }
                        return
                    }
                    if !self.session.isRunning { self.session.startRunning() }
                }
            }
        }
    }

    func stop() {
        requestID = nil
        onFinished = nil
        queue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
            self.workoutPhoto = nil
        }
    }

    private func resetOnQueue() {
        deepestAngle = .infinity
        workoutPhoto = nil
        tracker.reset()
        fatigue.reset()
        smoothed = nil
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

        if includePhoto, let angle, angle < deepestAngle,
           angle <= SquatConfig.downAngle + 20 {
            let image = CIImage(cvPixelBuffer: buffer).oriented(.upMirrored)
            if let cgImage = ciContext.createCGImage(image, from: image.extent),
               let jpeg = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.6) {
                deepestAngle = angle
                workoutPhoto = jpeg
            }
        }

        let state = tracker.state
        let reps = tracker.repCount
        let eff = fatigue.fatiguePercent
        let finished = fatigue.isUnlocked
        var result: SessionResult?
        if finished {
            internalPhase = .done
            result = SessionResult(reps: reps, duration: now - sessionStart, photo: workoutPhoto)
            workoutPhoto = nil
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
