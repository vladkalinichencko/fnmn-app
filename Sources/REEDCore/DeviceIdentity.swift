import Foundation

public enum DeviceIdentity {
    public static var current: String {
        if let storedDeviceID = UserDefaults.standard.string(forKey: "deviceID") {
            return storedDeviceID
        }
        let generatedDeviceID = UUID().uuidString
        UserDefaults.standard.set(generatedDeviceID, forKey: "deviceID")
        return generatedDeviceID
    }
}
