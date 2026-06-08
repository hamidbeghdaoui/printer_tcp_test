import Foundation
import FlutterMacOS

// MARK: - Flutter Plugin Bridge for Bluetooth Classic SPP
// يربط بين Flutter (Dart) والكود الأصلي (Swift) عبر MethodChannel + EventChannel

class BluetoothSPPPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    
    private let sppServer = BluetoothSPPServer()
    private var eventSink: FlutterEventSink?
    
    // MARK: - Plugin Registration
    
    static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: "sel_printer/bluetooth_spp",
            binaryMessenger: registrar.messenger
        )
        
        let eventChannel = FlutterEventChannel(
            name: "sel_printer/bluetooth_spp_data",
            binaryMessenger: registrar.messenger
        )
        
        let instance = BluetoothSPPPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
        eventChannel.setStreamHandler(instance)
        
        NSLog("BluetoothSPPPlugin: Registered")
    }
    
    // MARK: - Method Channel Handler
    
    func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "start":
            let args = call.arguments as? [String: Any]
            let name = args?["name"] as? String ?? "Bluetooth Printer"
            
            // إعداد callbacks
            sppServer.onDataReceived = { [weak self] data in
                DispatchQueue.main.async {
                    // إرسال البيانات كـ FlutterStandardTypedData عبر EventChannel
                    self?.eventSink?([
                        "type": "data",
                        "bytes": FlutterStandardTypedData(bytes: data)
                    ])
                }
            }
            
            sppServer.onStatusChanged = { [weak self] status in
                DispatchQueue.main.async {
                    self?.eventSink?([
                        "type": "status",
                        "message": status
                    ])
                }
            }
            
            sppServer.onConnectionChanged = { [weak self] connected, deviceName in
                DispatchQueue.main.async {
                    self?.eventSink?([
                        "type": "connection",
                        "connected": connected,
                        "device": deviceName
                    ])
                }
            }
            
            let success = sppServer.start(name: name)
            result(success)
            
        case "stop":
            sppServer.stop()
            result(nil)
            
        case "isAvailable":
            // بلوتوث كلاسيكي متاح على macOS دائماً إذا عنده بلوتوث
            result(true)
            
        case "openBluetoothSettings":
            // فتح إعدادات البلوتوث عشان المستخدم يقدر يقرن مع الأندرويد
            // وكذلك يصير الماك Discoverable وهو مفتوح
            NSLog("BluetoothSPPPlugin: Opening Bluetooth settings")
            if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                NSWorkspace.shared.open(url)
                result(true)
            } else {
                // Fallback for older macOS
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preferences.Bluetooth")!)
                result(true)
            }
            
        default:
            result(FlutterMethodNotImplemented)
        }
    }
    
    // MARK: - Event Channel (Stream Handler)
    
    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        self.eventSink = events
        NSLog("BluetoothSPPPlugin: EventChannel listening")
        return nil
    }
    
    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        self.eventSink = nil
        NSLog("BluetoothSPPPlugin: EventChannel cancelled")
        return nil
    }
}
