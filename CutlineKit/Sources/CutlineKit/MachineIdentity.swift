// The same physical cutter can be found twice: on the USB cable and over Bluetooth. Both carry the model and the
// serial number in the name ("Portrait 4-0000001" over Bluetooth, "Portrait 4-0000001" built the same way over USB),
// which is what tells them apart from another machine of the same model.
import Foundation

extension DiscoveredCutter {
    /// Model + serial number ("4415-0000001", by the USB product id): the same on the cable and over Bluetooth. Nil
    /// without a serial number or for an unknown model (then the cutter is only ever the same as itself).
    public var machineKey: String? {
        guard let serial, let product = Hardware.match(self)?.productID else { return nil }
        return "\(product)-\(serial.uppercased())"
    }

    /// The same machine, on either link.
    public func isSameMachine(as other: DiscoveredCutter) -> Bool {
        if id == other.id { return true }
        guard let key = machineKey else { return false }
        return key == other.machineKey
    }

    /// The cutters of both searches in one list, each machine once. A machine found on the cable and over Bluetooth
    /// keeps the link `preferred` gives for it; the order is the cable's first, then Bluetooth's.
    public static func merged(usb: [DiscoveredCutter], bluetooth: [DiscoveredCutter],
                              preferred: (DiscoveredCutter) -> Link) -> [DiscoveredCutter] {
        var list: [DiscoveredCutter] = []
        for cutter in usb + bluetooth {
            if let i = list.firstIndex(where: { $0.isSameMachine(as: cutter) }) {
                if cutter.link == preferred(cutter), list[i].link != cutter.link { list[i] = cutter }
            } else {
                list.append(cutter)
            }
        }
        return list
    }
}
