import SwiftUI
import Combine
import LocalAuthentication

struct ContentView: View {
    @EnvironmentObject var ble: BLEManager
    @EnvironmentObject var store: SessionStore
    @State private var menuOpen = false
    @State private var showSession = false
    @State private var isTestWorkout = false

    @State private var showDatabase = false
    @State private var showPrivacyPolicy = false
    private let menuWidth: CGFloat = 300

    var body: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [Color(red: 0.05, green: 0.15, blue: 0.12), .black],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Text("Drepy").font(.title2.bold())
                    Spacer()
                    MenuIcon(symbol: "slider.horizontal.3", label: "Open menu") { menuOpen = true }
                }
                Spacer()
                VStack(spacing: 18) {
                    Image(systemName: "figure.strengthtraining.traditional")
                        .font(.system(size: 58, weight: .semibold))
                        .foregroundStyle(.mint)
                        .frame(width: 120, height: 120)
                        .background(Color.mint.opacity(0.13), in: RoundedRectangle(cornerRadius: 32))
                        .accessibilityHidden(true)
                    Text("Squat session").font(.largeTitle.bold())
                    Button(ble.isConnected ? "Set up workout" : "Connect reward box", action: handleTap)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .tint(.mint)
                        .foregroundStyle(.black)
                    Button("Test workout") {
                        isTestWorkout = true
                        showSession = true
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(.mint)
                }
                Spacer()
            }
            .padding(24)
            .foregroundStyle(.white)
            .accessibilityHidden(menuOpen)

            if menuOpen {
                Color.black.opacity(0.25)
                    .ignoresSafeArea()
                    .onTapGesture { menuOpen = false }
                    .transition(.opacity)
            }

            MenuView(openDatabase: { showDatabase = true },
                     openPrivacy: { showPrivacyPolicy = true })
                .frame(width: menuWidth)
                .frame(maxHeight: .infinity)
                .background(
                    // Extends 30pt off the left edge, so only the right corners look rounded (works on iOS 15+)
                    RoundedRectangle(cornerRadius: 24)
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.18), radius: 12, x: 4, y: 0)
                        .padding(.leading, -30)
                        .ignoresSafeArea()
                )
                .offset(x: menuOpen ? 0 : -(menuWidth + 40))
                .allowsHitTesting(menuOpen)
                .accessibilityHidden(!menuOpen)
        }
        .animation(.easeInOut(duration: 0.25), value: menuOpen)
        .gesture(
            DragGesture(minimumDistance: 25)
                .onEnded { value in
                    if value.translation.width > 60, abs(value.translation.height) < 100 {
                        menuOpen = true
                    } else if value.translation.width < -60 {
                        menuOpen = false
                    }
                }
        )
        // Close the menu by itself shortly after the ESP32 connects
        .onReceive(ble.$isConnected) { connected in
            guard connected else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { menuOpen = false }
        }
        .sheet(isPresented: $showDatabase) { DatabaseView() }
        .sheet(isPresented: $showPrivacyPolicy) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Drepy uses the front camera to count squats on your device. If you connect a database account, you can opt in before a workout to automatically upload one photo, rep count, and duration to private Supabase storage.")
                        Text("Drepy sends control commands over Bluetooth to your connected reward box. It keeps a rolling record of up to 30 reward uses on this device to enforce the daily limit. Removing the app deletes its local data.")
                        Text("Disconnect in the Database menu to clear your sign-in and pending workout from memory. Uploaded data is retained until deleted. Contact the developer to request deletion of current or earlier uploads.")
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .navigationTitle("Privacy Policy")
                .toolbar {
                    Button("Done") { showPrivacyPolicy = false }
                }
            }
        }
        .fullScreenCover(isPresented: $showSession) {
            SessionView(isTestWorkout: isTestWorkout)
                .environmentObject(ble)
                .environmentObject(store)
        }
    }

    private func handleTap() {
        if menuOpen { menuOpen = false; return }
        if !ble.isConnected {
            menuOpen = true   // not connected yet -> show the Bluetooth menu
            return
        }
        isTestWorkout = false
        showSession = true
    }
}

/// Side menu with BLE scan / connect.
struct MenuView: View {
    let openDatabase: () -> Void
    let openPrivacy: () -> Void
    @State private var authenticatingLoad = false
    @State private var showLoadError = false
    @State private var loadError = ""
    @EnvironmentObject private var cloud: WorkoutCloud
    @EnvironmentObject var ble: BLEManager

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Bluetooth")
                .font(.title2.bold())

            HStack(spacing: 8) {
                Circle()
                    .fill(ble.isConnected ? Color.green : Color.gray.opacity(0.5))
                    .frame(width: 10, height: 10)
                Text(ble.status)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            if !ble.lastSent.isEmpty {
                Text("Sent: \(ble.lastSent)")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            if ble.isConnected {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ble.connectedName ?? "ESP32")
                        .font(.headline)
                    if !ble.lastReply.isEmpty {
                        Text("ESP32: \(ble.lastReply)")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))

                HStack {
                    MenuIcon(symbol: "arrow.clockwise", label: "Load reward box") {
                        Task { await loadRewardBox() }
                    }
                    .disabled(authenticatingLoad)
                    MenuIcon(symbol: "link.badge.minus", label: "Disconnect reward box") { ble.disconnect() }
                }
            } else {
                MenuIcon(symbol: "antenna.radiowaves.left.and.right", label: "Scan for devices") { ble.startScan() }
                    .disabled(ble.isScanning)

                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(ble.devices) { device in
                            Button {
                                ble.connect(device)
                            } label: {
                                HStack {
                                    Text(device.name)
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(device.rssi) dBm")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .padding(12)
                                .background(Color.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider()
            HStack {
                MenuIcon(symbol: cloud.ownerID == nil ? "cylinder" : "cylinder.fill",
                         label: "Database and workout sync", action: openDatabase)
                MenuIcon(symbol: "hand.raised", label: "Privacy policy", action: openPrivacy)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .alert("Load reward box", isPresented: $showLoadError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(loadError)
        }
    }

    @MainActor
    private func loadRewardBox() async {
        guard ble.isConnected, !authenticatingLoad else { return }
        authenticatingLoad = true
        defer { authenticatingLoad = false }

        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            loadError = "Set an iPhone passcode to use the loading control."
            showLoadError = true
            return
        }
        do {
            let approved = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Authorize one slow rotation to load the reward box."
            )
            guard approved, ble.isConnected else { return }
            ble.send("LOAD_SLOW")
        } catch let error as LAError where [.userCancel, .systemCancel, .appCancel].contains(error.code) {
            return
        } catch {
            loadError = "Couldn’t verify your identity. Try again."
            showLoadError = true
        }
    }
}

private struct MenuIcon: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(Color.gray.opacity(0.16), in: RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}
