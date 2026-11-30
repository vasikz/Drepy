import SwiftUI
import Combine

/// Main page: plain white screen. Swipe right -> Bluetooth menu. Tap the white area -> start squats.
struct ContentView: View {
    @EnvironmentObject var ble: BLEManager
    @EnvironmentObject var store: SessionStore
    @State private var menuOpen = false
    @State private var showSession = false

    @State private var showDatabase = false
    @State private var showPrivacyPolicy = false
    private let menuWidth: CGFloat = 300

    var body: some View {
        ZStack(alignment: .leading) {
            Color.white
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { handleTap() }

            VStack(spacing: 12) {
                Image(systemName: "figure.strengthtraining.traditional")
                    .font(.system(size: 64))
                    .foregroundColor(.gray.opacity(0.45))
                Text(ble.isConnected ? "Tap to set up a workout" : "Swipe right to connect")
                    .font(.headline)
                    .foregroundColor(.gray)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)

            if menuOpen {
                Color.black.opacity(0.25)
                    .ignoresSafeArea()
                    .onTapGesture { menuOpen = false }
                    .transition(.opacity)
            }

            VStack {
                Spacer()
                Button("Privacy Policy") { showPrivacyPolicy = true }
                    .padding()
            }
            .frame(maxWidth: .infinity)
            .opacity(menuOpen ? 0 : 1)
            .allowsHitTesting(!menuOpen)
            .accessibilityHidden(menuOpen)

            MenuView { showDatabase = true }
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
                        Text("Drepy uses the front camera to count squats on your device. If you connect a database account, you can choose to capture one workout photo and manually upload it with your rep count and duration to private Supabase storage.")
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
            SessionView()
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
        showSession = true
    }
}

/// Side menu with BLE scan / connect.
struct MenuView: View {
    let openDatabase: () -> Void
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

                Button("Test servo") { ble.send("ROTATE") }
                    .buttonStyle(.borderedProminent)

                Button("Disconnect", role: .destructive) { ble.disconnect() }
                    .buttonStyle(.bordered)
            } else {
                Button(ble.isScanning ? "Scanning…" : "Scan for devices") { ble.startScan() }
                    .buttonStyle(.borderedProminent)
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
            Button(action: openDatabase) { Label("Database", systemImage: "cylinder") }
                .buttonStyle(.bordered)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
