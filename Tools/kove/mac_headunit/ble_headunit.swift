// Mac 端「假车机」BLE 外设：模拟 Eryanet 车机的 GATT 服务，供手机 App 连接
//
// 服务 0000AAA0-0000-1000-8000-00805F9B34FB
//   AAA1 读：车机 IP（App 轮询读取 -> Constants.SERVER_IP）
//   AAA2 写：SSID       AAA3 写：密码
//   AAA4 读/写：连接类型 / OK 触发
//   AAA5 读：MAC（可带 &activeKey）  AAA6/AAA7：信息
//   AAA8 OTA  AAA9/AAAA：能力位（存在即支持 11113 控制 / 11111 TCP 视频）
//
// 编译：swiftc -O ble_headunit.swift -o ble_headunit
// 运行：./ble_headunit --ip 192.168.43.1 --type -1 --name ITE-MacTest
//
// 注意：这是实验性验证工具，不是车机固件；仅在自有设备上做协议研究。

import Foundation
import CoreBluetooth

func ts() -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f.string(from: Date())
}

func log(_ items: Any...) {
    print("[" + ts() + "]", items.map { "\($0)" }.joined(separator: " "))
    fflush(stdout)
}

final class HeadUnitPeripheral: NSObject, CBPeripheralManagerDelegate {
    let serviceUUID = CBUUID(string: "0000AAA0-0000-1000-8000-00805F9B34FB")
    let ipUUID      = CBUUID(string: "0000AAA1-0000-1000-8000-00805F9B34FB")
    let ssidUUID    = CBUUID(string: "0000AAA2-0000-1000-8000-00805F9B34FB")
    let pwdUUID     = CBUUID(string: "0000AAA3-0000-1000-8000-00805F9B34FB")
    let okUUID      = CBUUID(string: "0000AAA4-0000-1000-8000-00805F9B34FB")
    let macUUID     = CBUUID(string: "0000AAA5-0000-1000-8000-00805F9B34FB")
    let infoUUID    = CBUUID(string: "0000AAA6-0000-1000-8000-00805F9B34FB")
    let carUUID     = CBUUID(string: "0000AAA7-0000-1000-8000-00805F9B34FB")
    let otaUUID     = CBUUID(string: "0000AAA8-0000-1000-8000-00805F9B34FB")
    let tcpUUID     = CBUUID(string: "0000AAA9-0000-1000-8000-00805F9B34FB")
    let mirrorUUID  = CBUUID(string: "0000AAAA-0000-1000-8000-00805F9B34FB")

    var name: String
    var ip: String
    var connectType: String
    var mac: String
    var carInfo: String
    var ssid = ""
    var pwd = ""
    var manager: CBPeripheralManager!
    var chars: [CBUUID: CBMutableCharacteristic] = [:]

    init(name: String, ip: String, connectType: String, mac: String, carInfo: String) {
        self.name = name
        self.ip = ip
        self.connectType = connectType
        self.mac = mac
        self.carInfo = carInfo
        super.init()
    }

    func start() {
        manager = CBPeripheralManager(delegate: self, queue: nil,
                                      options: [CBPeripheralManagerOptionShowPowerAlertKey: true])
    }

    func char(_ uuid: CBUUID,
              _ props: CBCharacteristicProperties,
              _ value: String,
              _ perms: CBAttributePermissions) -> CBMutableCharacteristic {
        let c = CBMutableCharacteristic(type: uuid, properties: props,
                                        value: value.data(using: .utf8),
                                        permissions: perms)
        chars[uuid] = c
        return c
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        log("BLE state:", peripheral.state.rawValue)
        guard peripheral.state == .poweredOn else {
            if peripheral.state == .unauthorized {
                log("蓝牙权限被拒绝：系统设置 -> 隐私与安全性 -> 蓝牙，允许终端 / 本程序")
            }
            return
        }
        let service = CBMutableService(type: serviceUUID, primary: true)
        service.characteristics = [
            char(ipUUID,     [.read, .notify], ip,          [.readable]),
            char(ssidUUID,   [.read, .write],  ssid,        [.readable, .writeable]),
            char(pwdUUID,    [.read, .write],  pwd,         [.readable, .writeable]),
            char(okUUID,     [.read, .write, .notify], connectType, [.readable, .writeable]),
            char(macUUID,    [.read],          mac,         [.readable]),
            char(infoUUID,   [.read],          "{\"name\":\"ITE-MacTest\"}", [.readable]),
            char(carUUID,    [.read],          carInfo,     [.readable]),
            char(otaUUID,    [.read, .write],  "",          [.readable, .writeable]),
            char(tcpUUID,    [.read],          "1",         [.readable]),
            char(mirrorUUID, [.read],          "1",         [.readable]),
        ]
        manager.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           didAdd service: CBService, error: Error?) {
        if let error {
            log("add service error:", error.localizedDescription)
            return
        }
        log("service added:", service.uuid.uuidString)
        manager.startAdvertising([
            CBAdvertisementDataLocalNameKey: name,
            CBAdvertisementDataServiceUUIDsKey: [serviceUUID],
        ])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error {
            log("advertising error:", error.localizedDescription)
        } else {
            log("advertising as \"\(name)\" (service \(serviceUUID.uuidString))")
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           didReceiveRead request: CBATTRequest) {
        guard let c = chars[request.characteristic.uuid] else {
            peripheral.respond(to: request, withResult: .attributeNotFound)
            return
        }
        let data = (c.value ?? Data())
        if request.offset > data.count {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = data.subdata(in: request.offset..<data.count)
        log("READ  \(short(request.characteristic.uuid)) ->", c.value.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           didReceiveWrite requests: [CBATTRequest]) {
        for r in requests {
            let value = r.value.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            log("WRITE \(short(r.characteristic.uuid)) =", value.isEmpty ? "(empty)" : value)
            switch r.characteristic.uuid {
            case ssidUUID: ssid = value; chars[ssidUUID]?.value = Data(value.utf8)
            case pwdUUID:  pwd = value;  chars[pwdUUID]?.value = Data(value.utf8)
            case okUUID:   chars[okUUID]?.value = Data(value.utf8)
            default: break
            }
            if let c = r.characteristic as? CBMutableCharacteristic, let v = r.value {
                c.value = v
            }
        }
        peripheral.respond(to: requests[0], withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        log("SUBSCRIBE", short(characteristic.uuid), "central:", central.identifier.uuidString)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        log("UNSUBSCRIBE", short(characteristic.uuid))
    }

    func short(_ uuid: CBUUID) -> String {
        let s = uuid.uuidString
        return s.count >= 4 ? String(s.prefix(4)) : s
    }
}

// MARK: - CLI

let args = CommandLine.arguments
func arg(_ key: String, default def: String) -> String {
    if let i = args.firstIndex(of: key), i + 1 < args.count { return args[i + 1] }
    return def
}

let ip = arg("--ip", default: "192.168.43.1")
let type = arg("--type", default: "-1")          // -1: 手机热点；-4: Wi-Fi Direct；其它值按 IP 处理
let name = arg("--name", default: "ITE-MacTest") // App 可能按 "ITE" 前缀筛选设备名
let mac = arg("--mac", default: "AA:BB:CC:DD:EE:FF")
let car = arg("--car", default: "{\"name\":\"Kove\"}")

log("fake BLE head unit: name=\(name) ip=\(ip) type=\(type)")
let peripheral = HeadUnitPeripheral(name: name, ip: ip, connectType: type, mac: mac, carInfo: car)
peripheral.start()
RunLoop.main.run()
