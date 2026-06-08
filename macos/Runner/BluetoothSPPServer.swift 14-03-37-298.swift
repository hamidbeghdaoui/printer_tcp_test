import Cocoa
import FlutterMacOS
import IOBluetooth

// ──────────────────────────────────────────────────────────────
//  BluetoothSPPServer – virtual SPP thermal-printer
// ──────────────────────────────────────────────────────────────
//  ROOT CAUSE: The SDP ProtocolDescriptorList channel parameter
//  was a {DataElementSize/Type/Value} dictionary — that's the
//  wrong format for IOBluetooth. It must be a plain NSNumber.
//  The remote device did SDP, got no valid channel, gave up.
//
//  FIX: Channel param is a bare NSNumber. After publishing,
//  read back the actual assigned channel and log it.
//  Also try publishing via plist-style SDP dictionary.
// ──────────────────────────────────────────────────────────────

class BluetoothSPPServer: NSObject {

    static let shared = BluetoothSPPServer()

    // Flutter
    private var methodChannel: FlutterMethodChannel?
    private var eventChannel: FlutterEventChannel?
    private var eventSink: FlutterEventSink?

    // Bluetooth
    private var rfcommNotifAll: IOBluetoothUserNotification?
    private var rfcommNotifSpecific: IOBluetoothUserNotification?
    private var deviceConnectNotif: IOBluetoothUserNotification?
    private var openedChannel: IOBluetoothRFCOMMChannel?
    private var connectedDeviceName = ""
    private var isServerRunning = false
    private var serviceRecord: IOBluetoothSDPServiceRecord?
    private var channelID: BluetoothRFCOMMChannelID = 0
    private var totalBytesReceived: UInt64 = 0

    // ── Setup ──

    func register(with messenger: FlutterBinaryMessenger) {
        methodChannel = FlutterMethodChannel(name: "bt_printer/control",
                                              binaryMessenger: messenger)
        methodChannel?.setMethodCallHandler { [weak self] call, result in
            self?.handleMethod(call, result: result)
        }
        eventChannel = FlutterEventChannel(name: "bt_printer/data_stream",
                                            binaryMessenger: messenger)
        eventChannel?.setStreamHandler(self)
        log("Channels registered")
    }

    private func log(_ msg: String) {
        let line = "[BT-SPP] \(msg)"
        print(line)
        sendEvent(["type": "log", "message": msg])
    }

    private func handleMethod(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "startServer":   startServer(result: result)
        case "stopServer":    stopServer(result: result)
        case "getConnectionStatus":
            result(["isServerRunning": isServerRunning,
                    "isConnected": openedChannel != nil,
                    "deviceName": connectedDeviceName,
                    "totalBytesReceived": totalBytesReceived])
        default: result(FlutterMethodNotImplemented)
        }
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - Start
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private func startServer(result: @escaping FlutterResult) {
        guard !isServerRunning else {
            result(FlutterError(code: "ALREADY", message: "Already running", details: nil))
            return
        }
        log("═══ Starting SPP server ═══")

        guard let hc = IOBluetoothHostController.default() else {
            log("ERROR: No Bluetooth controller")
            result(FlutterError(code: "NO_BT", message: "No BT", details: nil))
            return
        }
        log("Controller: \(hc.nameAsString() ?? "?")")
        log("Power: \(hc.powerState.rawValue) (1=ON)")

        // Paired
        if let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] {
            log("Paired (\(paired.count)):")
            for d in paired {
                log("  • \(d.name ?? "?") [\(d.addressString ?? "?")] conn=\(d.isConnected())")
            }
        }

        // ── Register ALL-channel RFCOMM listener BEFORE SDP ──
        rfcommNotifAll = IOBluetoothRFCOMMChannel.register(
            forChannelOpenNotifications: self,
            selector: #selector(onRFCOMM(_:channel:)),
            withChannelID: 0,
            direction: kIOBluetoothUserNotificationChannelDirectionIncoming)
        log("RFCOMM all-channel listener ✓")

        // ── Publish SDP ──
        let dict = buildSDP()
        log("SDP dict: \(dict)")

        guard let rec = IOBluetoothSDPServiceRecord.publishedServiceRecord(with: dict) else {
            log("ERROR: SDP publish failed")
            rfcommNotifAll?.unregister(); rfcommNotifAll = nil
            result(FlutterError(code: "SDP", message: "SDP failed", details: nil))
            return
        }
        serviceRecord = rec
        log("SDP published ✓")

        // Read assigned channel
        var ch: BluetoothRFCOMMChannelID = 0
        if rec.getRFCOMMChannelID(&ch) == kIOReturnSuccess {
            channelID = ch
            log("★ Assigned channel = \(channelID)")

            // Also listen specifically on our channel
            rfcommNotifSpecific = IOBluetoothRFCOMMChannel.register(
                forChannelOpenNotifications: self,
                selector: #selector(onRFCOMM(_:channel:)),
                withChannelID: channelID,
                direction: kIOBluetoothUserNotificationChannelDirectionIncoming)
            log("RFCOMM specific ch \(channelID) listener ✓")
        } else {
            log("WARNING: getRFCOMMChannelID failed")
        }

        // Dump the published SDP record for debugging
        if let sdpData = rec.attributes {
            log("SDP attributes dump:")
            for (key, value) in sdpData {
                log("  \(key) = \(value)")
            }
        }

        // Device-connect
        deviceConnectNotif = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(onDeviceConnect(_:device:)))
        log("Device-connect listener ✓")

        isServerRunning = true
        totalBytesReceived = 0
        openedChannel = nil

        log("═══ Server READY — ch \(channelID) ═══")
        result(true)
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - Stop
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private func stopServer(result: @escaping FlutterResult) {
        cleanup()
        log("Server stopped")
        result(true)
    }

    private func cleanup() {
        openedChannel?.setDelegate(nil)
        openedChannel?.close()
        openedChannel = nil
        rfcommNotifAll?.unregister();      rfcommNotifAll = nil
        rfcommNotifSpecific?.unregister(); rfcommNotifSpecific = nil
        deviceConnectNotif?.unregister();  deviceConnectNotif = nil
        serviceRecord?.remove();           serviceRecord = nil
        connectedDeviceName = ""
        isServerRunning = false
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - SDP (FIXED: plain NSNumber for channel!)
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private func buildSDP() -> [String: Any] {
        // UUIDs
        let spp    = IOBluetoothSDPUUID(uuid16: 0x1101)!   // Serial Port Profile
        let l2cap  = IOBluetoothSDPUUID(uuid16: 0x0100)!   // L2CAP
        let rfcomm = IOBluetoothSDPUUID(uuid16: 0x0003)!   // RFCOMM
        let browse = IOBluetoothSDPUUID(uuid16: 0x1002)!   // PublicBrowseRoot

        // Channel as PLAIN NSNumber — NOT a dictionary!
        // The system will replace this with the actual assigned channel.
        let channelNumber = NSNumber(value: 1)

        return [
            "0001 - ServiceClassIDList": [spp],
            "0004 - ProtocolDescriptorList": [
                [l2cap],                              // L2CAP (no params)
                [rfcomm, channelNumber]               // RFCOMM + channel as bare NSNumber
            ],
            "0005 - BrowseGroupList": [browse],
            "0100 - ServiceName*": "SEL Virtual Printer" as NSString
        ]
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - RFCOMM Notification
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    @objc func onRFCOMM(_ notif: IOBluetoothUserNotification,
                         channel: IOBluetoothRFCOMMChannel) {
        let chID = channel.getID()
        let devName = channel.getDevice()?.name ?? "?"
        let devAddr = channel.getDevice()?.addressString ?? "?"
        log("⚡ RFCOMM INCOMING  ch=\(chID)  \(devName) [\(devAddr)]")

        if let existing = openedChannel {
            if let d = existing.getDevice(), d.isConnected() {
                log("  Already connected — skipping")
                return
            }
            log("  Stale channel — replacing")
            existing.setDelegate(nil)
            openedChannel = nil
        }

        accept(channel)
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - Device Notifications
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    @objc func onDeviceConnect(_ notif: IOBluetoothUserNotification,
                                device: IOBluetoothDevice) {
        let name = device.name ?? "?"
        let addr = device.addressString ?? "?"
        log("──── DEVICE CONNECT: \(name) [\(addr)] ────")
        device.register(forDisconnectNotification: self,
                        selector: #selector(onDeviceDisconnect(_:device:)))

        if let ch = openedChannel, let d = ch.getDevice(), d.isConnected() {
            log("  Active RFCOMM ch=\(ch.getID())")
        } else {
            log("  Waiting for RFCOMM on ch \(channelID)...")
        }
    }

    @objc func onDeviceDisconnect(_ notif: IOBluetoothUserNotification,
                                   device: IOBluetoothDevice) {
        let name = device.name ?? "?"
        log("──── DEVICE DISCONNECT: \(name) ────")

        if let ch = openedChannel, let d = ch.getDevice(),
           d.addressString == device.addressString {
            let prev = connectedDeviceName
            ch.setDelegate(nil)
            openedChannel = nil
            connectedDeviceName = ""
            sendEvent(["type": "disconnected", "deviceName": prev])
        }
    }

    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    // MARK: - Accept
    // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    private func accept(_ channel: IOBluetoothRFCOMMChannel) {
        openedChannel = channel
        channel.setDelegate(self)

        let chID = channel.getID()
        if let dev = channel.getDevice() {
            connectedDeviceName = dev.name ?? "Unknown"
            log("═══════════════════════════════════════")
            log("  ✅ CONNECTED  ch=\(chID)  \(connectedDeviceName)")
            log("  Address: \(dev.addressString ?? "?")")
            log("═══════════════════════════════════════")
            dev.register(forDisconnectNotification: self,
                         selector: #selector(onDeviceDisconnect(_:device:)))
        } else {
            connectedDeviceName = "Unknown"
            log("═══ ✅ CONNECTED ch=\(chID) ═══")
        }
        sendEvent(["type": "connected", "deviceName": connectedDeviceName])
    }

    private func sendEvent(_ data: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            self?.eventSink?(data)
        }
    }
}

// ════════════════════════════════════════════════════════════
// MARK: - IOBluetoothRFCOMMChannelDelegate
// ════════════════════════════════════════════════════════════

extension BluetoothSPPServer: IOBluetoothRFCOMMChannelDelegate {

    func rfcommChannelData(_ ch: IOBluetoothRFCOMMChannel!,
                           data ptr: UnsafeMutableRawPointer!,
                           length len: Int) {
        guard let p = ptr else { return }
        let bytes = Data(bytes: p, count: len)
        totalBytesReceived += UInt64(len)
        log("📦 DATA \(len) bytes (total \(totalBytesReceived))")
        let hex = bytes.prefix(48).map { String(format: "%02X", $0) }.joined(separator: " ")
        log("  \(hex)\(bytes.count > 48 ? "..." : "")")
        sendEvent(["type": "data",
                   "bytes": FlutterStandardTypedData(bytes: bytes)])
    }

    func rfcommChannelClosed(_ ch: IOBluetoothRFCOMMChannel!) {
        log("🔴 RFCOMM CLOSED ch=\(ch?.getID() ?? 255)")
        let prev = connectedDeviceName
        openedChannel?.setDelegate(nil)
        openedChannel = nil
        connectedDeviceName = ""
        sendEvent(["type": "disconnected", "deviceName": prev])
    }

    func rfcommChannelOpenComplete(_ ch: IOBluetoothRFCOMMChannel!,
                                   status error: IOReturn) {
        if error == kIOReturnSuccess {
            log("🟢 RFCOMM OPEN COMPLETE ch=\(ch?.getID() ?? 255) ✓")
        } else {
            log("🔴 RFCOMM OPEN FAILED ch=\(ch?.getID() ?? 255) err=\(error)")
        }
    }
}

// ════════════════════════════════════════════════════════════
// MARK: - FlutterStreamHandler
// ════════════════════════════════════════════════════════════

extension BluetoothSPPServer: FlutterStreamHandler {
    func onListen(withArguments arguments: Any?,
                  eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        self.eventSink = events
        log("Flutter listener attached")
        return nil
    }
    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        self.eventSink = nil
        return nil
    }
}
