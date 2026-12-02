import Foundation
import CoreBluetooth

final class Scanner: NSObject, CBCentralManagerDelegate {
    var central: CBCentralManager!
    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        print("state=\(central.state.rawValue)")
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData d: [String: Any], rssi RSSI: NSNumber) {
        let name = p.name ?? d[CBAdvertisementDataLocalNameKey] as? String ?? "-"
        let svc = (d[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
        let mfg = (d[CBAdvertisementDataManufacturerDataKey] as? Data)?.map { String(format: "%02x", $0) }.joined() ?? ""
        let sdat = (d[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?.map { "\($0.key.uuidString):\($0.value.map { String(format: "%02x", $0) }.joined())" }.joined(separator: ",") ?? ""
        print("PERIPH name=\(name) id=\(p.identifier.uuidString) rssi=\(RSSI) services=\(svc) mfg=\(mfg) sdat=\(sdat)")
    }
}
let s = Scanner()
RunLoop.main.run(until: Date().addingTimeInterval(20))
