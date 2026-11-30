import Foundation
import Combine
import CoreBluetooth

struct DiscoveredDevice: Identifiable {
    let id: UUID
    let peripheral: CBPeripheral
    let name: String
    var rssi: Int
}

/// Talks to the ESP32-S3 over the Nordic UART Service (NUS).
/// Phone -> ESP32: write characteristic (6E400002...), ESP32 -> phone: notify (6E400003...).
final class BLEManager: NSObject, ObservableObject {
    static let serviceUUID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let writeUUID   = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let notifyUUID  = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    @Published private(set) var devices: [DiscoveredDevice] = []
    @Published private(set) var isScanning = false
    @Published private(set) var isConnected = false
    @Published private(set) var connectedName: String?
    @Published private(set) var status = "Starting Bluetooth…"
    @Published private(set) var lastReply = ""
    @Published private(set) var lastSent = ""

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var scanWanted = false

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Public API

    func startScan() {
        scanWanted = true
        guard central.state == .poweredOn else {
            status = "Turn Bluetooth on"
            return
        }
        devices.removeAll()
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        isScanning = true
        status = "Scanning…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.stopScan()
        }
    }

    func stopScan() {
        guard isScanning else { return }
        central.stopScan()
        isScanning = false
        scanWanted = false
        if !isConnected {
            status = devices.isEmpty ? "No devices found" : "Pick a device"
        }
    }

    func connect(_ device: DiscoveredDevice) {
        stopScan()
        status = "Connecting to \(device.name)…"
        peripheral = device.peripheral
        device.peripheral.delegate = self
        central.connect(device.peripheral, options: nil)
    }

    func disconnect() {
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
    }

    /// Sends a text command, e.g. "ROTATE" or "RESET".
    func send(_ command: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        guard let p = peripheral, let ch = writeChar else {
            lastSent = "NOT SENT (not connected): \(command)"
            return
        }
        guard let data = (command + "\n").data(using: .utf8) else { return }
        let type: CBCharacteristicWriteType =
            ch.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        p.writeValue(data, for: ch, type: type)
        lastSent = "\(command) at \(stamp)"
    }

    // MARK: - Helpers

    private func resetConnectionState(_ message: String) {
        isConnected = false
        connectedName = nil
        writeChar = nil
        peripheral = nil
        status = message
    }
}

// MARK: - CBCentralManagerDelegate

extension BLEManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            status = "Ready"
            if scanWanted { startScan() }
        case .poweredOff:
            resetConnectionState("Bluetooth is off")
            isScanning = false
        case .unauthorized:
            status = "Bluetooth permission denied"
        case .unsupported:
            status = "Bluetooth not supported"
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let name = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        guard let name else { return }

        if let i = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
            devices[i].rssi = RSSI.intValue
        } else {
            devices.append(DiscoveredDevice(id: peripheral.identifier,
                                            peripheral: peripheral,
                                            name: name,
                                            rssi: RSSI.intValue))
        }
        // ESP32 devices first, then strongest signal
        devices.sort {
            let a = $0.name.localizedCaseInsensitiveContains("esp32")
            let b = $1.name.localizedCaseInsensitiveContains("esp32")
            if a != b { return a }
            return $0.rssi > $1.rssi
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        status = "Discovering services…"
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        resetConnectionState("Connection failed")
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        resetConnectionState("Disconnected")
    }
}

// MARK: - CBPeripheralDelegate

extension BLEManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            status = "UART service not found"
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        for ch in service.characteristics ?? [] {
            if ch.uuid == Self.writeUUID {
                writeChar = ch
            } else if ch.uuid == Self.notifyUUID {
                peripheral.setNotifyValue(true, for: ch)
            }
        }
        if writeChar != nil {
            isConnected = true
            connectedName = peripheral.name
            status = "Connected"
        } else {
            status = "Write characteristic not found"
            central.cancelPeripheralConnection(peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        if let data = characteristic.value, let text = String(data: data, encoding: .utf8) {
            lastReply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
