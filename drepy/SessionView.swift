import SwiftUI
import UIKit

/// Squat screen: green background + big arrow (down = go down, up = push up).
/// When the fatigue engine decides you're done it turns red. If you still have a rotation
/// left today it sends ROTATE over BLE; otherwise it tells you the daily limit is used up.
/// Either way the session (reps, time, deepest-squat photo) is saved.
struct SessionView: View {
    @EnvironmentObject var ble: BLEManager
    @EnvironmentObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PoseModel()

    @State private var result: SessionResult?
    @State private var limitReached = false

    var body: some View {
        ZStack {
            (model.phase == .done ? Color.red : Color.green)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.3), value: model.phase == .done)

            content

            VStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 32))
                            .foregroundColor(.white.opacity(0.7))
                    }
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
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            model.onFinished = { res in
                let allowed = store.canRotateToday
                if allowed {
                    ble.send("ROTATE")
                    store.recordRotation()
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } else {
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                }
                store.save(res, rotated: allowed)
                result = res
                limitReached = !allowed
                // Close the red screen by itself after a moment
                DispatchQueue.main.asyncAfter(deadline: .now() + (allowed ? 2.0 : 3.5)) { dismiss() }
            }
            ble.send("RESET")   // re-lock the box before a new set
            model.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.stop()
        }
        .statusBarHidden(true)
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
