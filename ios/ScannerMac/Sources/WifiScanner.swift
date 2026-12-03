import Foundation
import CoreWLAN

/// One network from a CoreWLAN scan, already in protocol terms.
struct ScannedNetwork {
    var bssid: String
    var ssid: String
    var auth: String
    var freq: Int
    var channel: Int
    var rssi: Int
}

/// Real Wi-Fi scans with CoreWLAN (2.4 / 5 / 6 GHz as the Mac's card allows).
/// macOS returns BSSIDs only to apps with Location access; networks without
/// one are skipped (a row without a MAC can't go to WiGLE).
enum WifiScanner {
    struct Result {
        var networks: [ScannedNetwork]
        var hiddenBSSIDs: Int
        var error: String?
    }

    static var interfaceName: String? { CWWiFiClient.shared().interface()?.interfaceName }

    /// Blocking (a scan takes a few seconds): call off the main queue.
    static func scan() -> Result {
        guard let iface = CWWiFiClient.shared().interface() else {
            return Result(networks: [], hiddenBSSIDs: 0, error: "No Wi-Fi interface")
        }
        do {
            let found = try iface.scanForNetworks(withSSID: nil)
            var out: [ScannedNetwork] = []
            var hidden = 0
            for n in found {
                guard let bssid = n.bssid, !bssid.isEmpty else { hidden += 1; continue }
                guard let ch = n.wlanChannel, let band = band(ch.channelBand) else { continue }
                let number = ch.channelNumber
                out.append(ScannedNetwork(bssid: bssid.lowercased(), ssid: n.ssid ?? "", auth: authMode(n),
                                          freq: WifiChannel.frequency(channel: number, band: band),
                                          channel: number, rssi: n.rssiValue))
            }
            return Result(networks: out, hiddenBSSIDs: hidden, error: nil)
        } catch {
            return Result(networks: [], hiddenBSSIDs: 0, error: error.localizedDescription)
        }
    }

    static func band(_ b: CWChannelBand) -> RadioBand? {
        switch b {
        case .band2GHz: return .ghz24
        case .band5GHz: return .ghz5
        case .band6GHz: return .ghz6
        default: return nil
        }
    }

    /// CoreWLAN security flags -> WiGLE AuthMode (Android capability style).
    static func authMode(_ n: CWNetwork) -> String {
        var s = WifiSecurity()
        if n.supportsSecurity(.WEP) || n.supportsSecurity(.dynamicWEP) { s.insert(.wep) }
        if n.supportsSecurity(.wpaPersonal) || n.supportsSecurity(.wpaPersonalMixed) { s.insert(.wpaPersonal) }
        if n.supportsSecurity(.wpa2Personal) || n.supportsSecurity(.personal) || n.supportsSecurity(.wpaPersonalMixed) {
            s.insert(.wpa2Personal)
        }
        if n.supportsSecurity(.wpa3Personal) { s.insert(.wpa3Personal) }
        if n.supportsSecurity(.wpa3Transition) { s.insert([.wpa2Personal, .wpa3Personal]) }
        if n.supportsSecurity(.wpaEnterprise) || n.supportsSecurity(.wpaEnterpriseMixed) { s.insert(.wpaEnterprise) }
        if n.supportsSecurity(.wpa2Enterprise) || n.supportsSecurity(.enterprise) { s.insert(.wpa2Enterprise) }
        if n.supportsSecurity(.wpa3Enterprise) { s.insert(.wpa3Enterprise) }
        if n.supportsSecurity(.OWE) || n.supportsSecurity(.oweTransition) { s.insert(.owe) }
        return s.wigleAuthMode
    }
}
