import SwiftUI
import UIKit

/// Squat screen: green background + big arrow (down = go down, up = push up).
/// When the fatigue engine decides you're done it turns red. If you still have a rotation
/// left today it sends ROTATE over BLE; otherwise it tells you the daily limit is used up.
/// Results are displayed on the device at the end of the set.
struct SessionView: View {
    var isTestWorkout = false

    @EnvironmentObject var ble: BLEManager
    @EnvironmentObject var cloud: WorkoutCloud
    @EnvironmentObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = PoseModel()

    @State private var prepareUpload = false
    @State private var started = false
    @State private var boxDisconnected = false
    @State private var result: SessionResult?
    @State private var limitReached = false

    var body: some View {
        ZStack {
            (model.phase == .done ? Color.red : Color.green)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.3), value: model.phase == .done)

            if boxDisconnected {
                Text("Reward box disconnected. Close this screen and reconnect to start a new workout.")
                    .multilineTextAlignment(.center)
                    .padding()
            } else if started {
                content
                if model.phase != .done && !model.cameraDenied && !model.cameraUnavailable {
                    VStack {
                        Spacer()
                        Label("Camera in use for squat tracking", systemImage: "camera")
                            .font(.footnote.weight(.semibold))
                            .padding(10)
                            .background(.regularMaterial, in: Capsule())
                            .padding()
                    }
                    .allowsHitTesting(false)
                }
            } else {
                VStack(spacing: 16) {
                    Text(isTestWorkout ? "Test workout" : "Ready to squat?")
                        .font(.title.bold())
                    Text("Drepy uses your front camera to count squats on this device.")
                        .multilineTextAlignment(.center)
                    if !isTestWorkout && cloud.ownerID != nil && !cloud.hasWorkout && !cloud.busy {
                        Toggle("Automatically upload this workout and one photo", isOn: $prepareUpload)
                        Text("Rep count, duration, and a photo if captured are sent to your private Supabase account when you finish.")
                            .font(.footnote)
                    }
                    Button("Start with camera", action: beginWorkout)
                        .buttonStyle(.borderedProminent)
                        .disabled(!isTestWorkout && !ble.isConnected)
                    Text(isTestWorkout
                         ? "Test your squat tracking without a reward box. Results stay on this device."
                         : "Keep the reward box connected during your workout.")
                        .font(.footnote)
                }
                .padding(24)
            }

            VStack {
                HStack {
                    Button {
                        endCapture()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 32))
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .accessibilityLabel("Close workout")
                    Spacer()
                }
                .padding()
                Spacer()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if model.phase == .done { dismiss() }
        }
        .onChange(of: ble.isConnected) { connected in
            if !isTestWorkout && !connected && model.phase != .done {
                boxDisconnected = true
                endCapture()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background && started {
                endCapture()
                dismiss()
            }
        }
        .onChange(of: model.cameraDenied) { denied in
            if denied { endCapture() }
        }
        .onChange(of: model.cameraUnavailable) { unavailable in
            if unavailable { endCapture() }
        }
        .onDisappear(perform: endCapture)
        .statusBarHidden(true)
    }

    private func beginWorkout() {
        guard !started, isTestWorkout || ble.isConnected else { return }
        let uploadOwner = !isTestWorkout && prepareUpload && !cloud.hasWorkout && !cloud.busy ? cloud.ownerID : nil
        started = true
        UIApplication.shared.isIdleTimerDisabled = true
        model.onFinished = { res in
            if isTestWorkout {
                result = SessionResult(reps: res.reps, duration: res.duration, photo: nil)
                UIApplication.shared.isIdleTimerDisabled = false
                return
            }
            guard ble.isConnected else { return }
            let allowed = store.canRotateToday
            if allowed {
                ble.send("ROTATE")
                store.recordRotation()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
            if let uploadOwner {
                cloud.prepare(res, for: uploadOwner)
                Task { await cloud.upload() }
            }
            result = SessionResult(reps: res.reps, duration: res.duration, photo: nil)
            limitReached = !allowed
            UIApplication.shared.isIdleTimerDisabled = false
            DispatchQueue.main.asyncAfter(deadline: .now() + (allowed ? 2.0 : 3.5)) { dismiss() }
        }
        if !isTestWorkout { ble.send("RESET") }
        model.start(includePhoto: uploadOwner != nil)
    }

    private func endCapture() {
        UIApplication.shared.isIdleTimerDisabled = false
        model.stop()
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .countdown:
            if model.cameraDenied {
                Text("Camera access denied.\nEnable it in Settings.")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .foregroundColor(.white)
            } else if model.cameraUnavailable {
                Text("Front camera unavailable.")
                    .font(.title2.bold())
                    .foregroundColor(.white)
            } else {
                Text("GET READY")
                    .font(.system(size: 44, weight: .heavy))
                    .foregroundColor(.white)
            }

        case .active:
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Image(systemName: model.squatState == .up ? "arrow.down" : "arrow.up")
                    .font(.system(size: 260, weight: .black))
                    .foregroundColor(.white)
                    .offset(y: CGFloat(sin(t * 7.0) * 18.0))
            }

        case .done:
            VStack(spacing: 16) {
                Image(systemName: limitReached ? "lock.fill" : "checkmark")
                    .font(.system(size: 140, weight: .black))
                Text(limitReached ? "DAILY LIMIT" : "DONE")
                    .font(.system(size: 60, weight: .heavy))
                if let result {
                    Text("\(result.reps) reps · \(formatTime(result.duration))")
                        .font(.title2.weight(.semibold))
                }
                if limitReached {
                    Text("\(SessionStore.dailyLimit) of \(SessionStore.dailyLimit) rewards used today.\nThe box stays locked.")
                        .font(.title3)
                        .multilineTextAlignment(.center)
                        .opacity(0.9)
                }
            }
            .foregroundColor(.white)
            .padding()
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
