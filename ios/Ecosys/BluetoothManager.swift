import Foundation
import CoreBluetooth
import UIKit
import Combine

struct EcosysDevice: Identifiable {
    let id: UUID
    let name: String
    let detail: String
    let icon: String
    let peripheral: CBPeripheral
}

final class BluetoothManager: NSObject, ObservableObject {
    static let serviceUUID = CBUUID(string: "6E6F4D4F-0002-4D4F-4D4F-45434F595300")
    static let txUUID = CBUUID(string: "6E6F4D4F-0003-4D4F-4D4F-45434F595300")
    static let rxUUID = CBUUID(string: "6E6F4D4F-0004-4D4F-4D4F-45434F595300")

    /// UserDefaults key holding the encoded history, the same document the other clients keep.
    static let peersKey = "knownPeers"

    @Published var devices: [EcosysDevice] = []
    @Published var status = "Bluetooth wird initialisiert…"
    @Published var lastMessage: String?
    @Published var isScanning = false
    @Published private(set) var isReady = false
    @Published private(set) var connectedName: String?
    @Published private(set) var hasPeerSubscriber = false

    /// Local history and legacy UI approvals. An approval is not cryptographic trust.
    @Published private(set) var knownPeers: [KnownPeer] = []

    /// True only when the secure session exists. It is intentionally false until
    /// the Rust Noise XX core is integrated and authorized on both endpoints.
    var canSend: Bool { false }

    /// The BLE transport is connected, but this alone never authorizes messages.
    var isTransportConnected: Bool { connectedName != nil || hasPeerSubscriber }

    private let peerStore: KnownPeers
    private var central: CBCentralManager!
    private var connected: CBPeripheral?
    private var txCharacteristic: CBCharacteristic?
    private var peripheralManager: CBPeripheralManager!
    private var peripheralService: CBMutableService?
    private var peripheralTxCharacteristic: CBMutableCharacteristic?
    private var peripheralRxCharacteristic: CBMutableCharacteristic?

    override init() {
        peerStore = KnownPeers(json: UserDefaults.standard.string(forKey: BluetoothManager.peersKey))
        super.init()
        knownPeers = peerStore.list
        central = CBCentralManager(delegate: self, queue: .main)
        peripheralManager = CBPeripheralManager(delegate: self, queue: .main)
    }

    // MARK: - Scanning

    func scan() {
        guard central.state == .poweredOn else {
            status = "Bluetooth ist nicht verfügbar"
            return
        }
        devices.removeAll()
        isScanning = true
        status = "Suche nach Ecosys-Geräten…"
        // Do not filter at the controller level. Some Windows BLE stacks omit the
        // service UUID from the first advertisement even though the service is
        // present. We validate the service after discovery instead.
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.stopScan()
        }
    }

    private func stopScan() {
        if central.state == .poweredOn {
            central.stopScan()
        }
        isScanning = false
        if connected == nil {
            status = devices.isEmpty ? "Keine Ecosys-Geräte gefunden" : "\(devices.count) Gerät(e) gefunden"
        }
    }

    // MARK: - Connection

    func connect(to device: EcosysDevice) {
        if let current = connected, current.identifier != device.peripheral.identifier {
            central.cancelPeripheralConnection(current)
        }
        if let current = connected, current.identifier == device.peripheral.identifier {
            disconnect()
            return
        }

        status = "Verbinde mit \(device.name)…"
        connected = device.peripheral
        txCharacteristic = nil
        incomingFrames.reset()
        device.peripheral.delegate = self
        central.connect(device.peripheral, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true])
    }

    func disconnect() {
        if let current = connected {
            central.cancelPeripheralConnection(current)
        }
        connected = nil
        txCharacteristic = nil
        connectedName = nil
        status = hasPeerSubscriber ? "Windows-Gerät verbunden" : "Bluetooth bereit"
    }

    // MARK: - Sending

    func sendHello() {
        lastMessage = "Sicherer Kanal fehlt: Hello bleibt bis zur authentifizierten Noise-XX-Sitzung blockiert."
        status = "Bluetooth ist verbunden, aber Nutzdaten bleiben gesperrt."
    }

    /// Writes opaque transport bytes. Callers must supply authenticated ciphertext only.
    /// Notifies opaque transport bytes. Callers must supply authenticated ciphertext only.
    // MARK: - Known devices

    /// Legacy local approval only; never use this as a cryptographic identity check.
    func isTrusted(_ id: String?) -> Bool {
        peerStore.isTrusted(id)
    }

    /// Stores a local UI approval for historical display. This is not a Noise key pin
    /// and must never authorize data exchange.
    func setTrusted(_ id: String, _ trusted: Bool) {
        guard peerStore.setTrusted(id, trusted) else { return }
        savePeers()
        knownPeers = peerStore.list
        let name = peerStore.find(id)?.name ?? "Gerät"
        status = trusted ? "\(name) lokal freigegeben (nicht kryptografisch)" : "Lokale Freigabe für \(name) entzogen"
    }

    /// Removes entries without a local UI approval; these approvals are not
    /// cryptographic trust and never authorize data exchange.
    func clearPeerHistory() {
        let removed = peerStore.forgetUntrusted()
        savePeers()
        knownPeers = peerStore.list
        status = removed == 0
            ? "Keine unbestätigten Geräte im Verlauf"
            : "\(removed) Eintrag/Einträge aus dem Verlauf entfernt"
    }

    private func savePeers() {
        UserDefaults.standard.set(peerStore.snapshot(), forKey: BluetoothManager.peersKey)
    }

    // MARK: - Receiving

    private func receive(_ data: Data) {
        // Do not reassemble, decode or parse legacy JSON. Once the Noise core is
        // integrated, only its authenticated decryptor may produce app messages.
        guard !data.isEmpty else { return }
        if lastMessage != "Unverschlüsselte BLE-Nutzdaten verworfen – sicherer Kanal fehlt." {
            lastMessage = "Unverschlüsselte BLE-Nutzdaten verworfen – sicherer Kanal fehlt."
        }
        status = "Eingehende Daten verworfen: keine authentifizierte Noise-XX-Sitzung."
    }
}

// MARK: - Central

extension BluetoothManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            isReady = true
            status = "Bluetooth bereit"
        case .poweredOff:
            isReady = false
            status = "Bluetooth ist ausgeschaltet"
        case .unauthorized:
            isReady = false
            status = "Bluetooth-Berechtigung fehlt – bitte in Einstellungen erlauben"
        case .unsupported:
            isReady = false
            status = "Bluetooth wird nicht unterstützt"
        default:
            isReady = false
            status = "Bluetooth wird initialisiert…"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard devices.first(where: { $0.id == peripheral.identifier }) == nil else { return }

        let advertisedServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let hasEcosysService = advertisedServices.contains(Self.serviceUUID)
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        // Prefer the advertised local name: peripheral.name may be the user's
        // system Bluetooth name (for example, "Momo's iPhone"), not the app name.
        let advertisedName = localName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = advertisedName?.isEmpty == false ? advertisedName! : (peripheral.name ?? "Ecosys device")

        // Only show devices that advertise our private service UUID or explicitly
        // identify this app. Windows publishes the "Ecosys" local name for discovery.
        let hasEcosysName = advertisedName?.localizedCaseInsensitiveCompare("Ecosys") == .orderedSame
        guard hasEcosysService || hasEcosysName else { return }

        devices.append(EcosysDevice(
            id: peripheral.identifier,
            name: name,
            detail: "Bluetooth Low Energy",
            icon: "antenna.radiowaves.left.and.right",
            peripheral: peripheral
        ))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        status = "Bluetooth verbunden – sichere Noise-XX-Sitzung wird benötigt."
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if connected?.identifier == peripheral.identifier {
            connected = nil
            txCharacteristic = nil
            connectedName = nil
        }
        status = "Verbindung fehlgeschlagen\(error.map { ": \($0.localizedDescription)" } ?? "")"
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard connected?.identifier == peripheral.identifier else { return }
        connected = nil
        txCharacteristic = nil
        connectedName = nil
        incomingFrames.reset()
        status = error == nil
            ? "Bluetooth-Verbindung getrennt"
            : "Bluetooth-Verbindung getrennt: \(error!.localizedDescription)"
    }
}

// MARK: - Peripheral (client side)

extension BluetoothManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            status = "BLE-Dienste konnten nicht geladen werden: \(error.localizedDescription)"
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            status = "Ecosys-BLE-Dienst auf dem Gerät nicht gefunden"
            return
        }
        peripheral.discoverCharacteristics([Self.txUUID, Self.rxUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            status = "BLE-Characteristics konnten nicht geladen werden: \(error.localizedDescription)"
            return
        }
        txCharacteristic = service.characteristics?.first(where: { $0.uuid == Self.txUUID })
        let rx = service.characteristics?.first(where: { $0.uuid == Self.rxUUID })
        guard txCharacteristic != nil || rx != nil else {
            status = "Ecosys-BLE-Characteristics nicht gefunden"
            return
        }
        if let rx {
            peripheral.setNotifyValue(true, for: rx)
        }
        connectedName = peripheral.name ?? "Ecosys device"
        status = "Bluetooth verbunden. Nutzdaten bleiben bis zur Noise-XX-Authentifizierung gesperrt."
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            status = "BLE-Benachrichtigungen konnten nicht aktiviert werden: \(error.localizedDescription)"
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            status = "BLE-Empfang fehlgeschlagen: \(error.localizedDescription)"
            return
        }
        guard let data = characteristic.value else { return }
        receive(data)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            status = "BLE-Senden fehlgeschlagen: \(error.localizedDescription)"
        }
    }
}

// MARK: - Peripheral role (server side)

extension BluetoothManager: CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn:
            publishPeripheralService()
        case .unauthorized:
            status = "Bluetooth-Berechtigung fehlt – bitte in Einstellungen erlauben"
        case .poweredOff:
            hasPeerSubscriber = false
        default:
            break
        }
    }

    private func publishPeripheralService() {
        guard peripheralManager.state == .poweredOn else { return }
        if peripheralService != nil {
            startAdvertisingIfReady()
            return
        }

        let tx = CBMutableCharacteristic(
            type: Self.txUUID,
            properties: [.write, .writeWithoutResponse],
            value: nil,
            permissions: [.writeable]
        )
        let rx = CBMutableCharacteristic(
            type: Self.rxUUID,
            properties: [.notify, .read],
            value: nil,
            permissions: [.readable]
        )
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = [tx, rx]
        peripheralTxCharacteristic = tx
        peripheralRxCharacteristic = rx
        peripheralService = service
        peripheralManager.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            status = "Ecosys-BLE-Dienst konnte nicht veröffentlicht werden: \(error.localizedDescription)"
            peripheralService = nil
            return
        }
        startAdvertisingIfReady()
    }

    private func startAdvertisingIfReady() {
        guard peripheralManager.state == .poweredOn, peripheralService != nil else { return }
        if peripheralManager.isAdvertising { return }
        peripheralManager.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
            CBAdvertisementDataLocalNameKey: "Ecosys"
        ])
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didStartAdvertising error: Error?) {
        if let error {
            status = "BLE-Werbung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        // Multiple writes may arrive in one ATT packet; only the first request may
        // be answered. Every payload write is rejected before application parsing.
        var failure: CBATTError.Code?
        for request in requests {
            guard request.characteristic.uuid == Self.txUUID, let value = request.value else {
                failure = .requestNotSupported
                continue
            }
            receive(value)
            // Do not acknowledge dropped legacy payloads as successful writes.
            failure = .insufficientAuthentication
        }

        if let first = requests.first {
            peripheral.respond(to: first, withResult: failure ?? .requestNotSupported)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard characteristic.uuid == Self.rxUUID else { return }
        hasPeerSubscriber = true
        status = "BLE-Gerät verbunden. Sicherer Noise-XX-Kanal fehlt; Nutzdaten bleiben gesperrt."
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard characteristic.uuid == Self.rxUUID else { return }
        hasPeerSubscriber = false
        if connected == nil {
            status = "Bluetooth bereit"
        }
    }
}
