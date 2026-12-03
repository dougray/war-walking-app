import Foundation

/// One observation row of a WigleWifi-1.6 file.
public struct WigleRow: Equatable, Sendable {
    public enum Kind: String, Sendable { case wifi = "WIFI", ble = "BLE" }

    public var mac: String
    public var ssid: String
    public var authMode: String
    public var firstSeen: Date
    /// Wi-Fi channel; 0 = unknown (written blank). Always blank for BLE.
    public var channel: Int
    public var rssi: Int
    public var lat: Double
    public var lon: Double
    public var alt: Double
    public var accuracy: Double
    public var type: Kind
    /// Wi-Fi centre frequency in MHz (tells 6 GHz channel 1 from 2.4 GHz channel 1); 0 = unknown (blank).
    public var frequency: Int
    /// BLE: Bluetooth SIG company id from the advert's manufacturer data (decimal), nil = blank.
    public var mfgrId: Int?

    public init(mac: String, ssid: String, authMode: String, firstSeen: Date, channel: Int, rssi: Int,
                lat: Double, lon: Double, alt: Double, accuracy: Double, type: Kind,
                frequency: Int = 0, mfgrId: Int? = nil) {
        self.mac = mac; self.ssid = ssid; self.authMode = authMode; self.firstSeen = firstSeen
        self.channel = channel; self.rssi = rssi; self.lat = lat; self.lon = lon; self.alt = alt
        self.accuracy = accuracy; self.type = type; self.frequency = frequency; self.mfgrId = mfgrId
    }
}

/// WigleWifi-1.6 CSV, the format WiGLE's own Android app writes and
/// https://api.wigle.net/csvFormat.html documents (see docs/protocol/wigle-csv.md):
/// a `WigleWifi-1.6,appRelease=...` pre-header, the 14-column header, then one
/// row per observation. Fields with a comma, quote, CR or LF are quoted (quotes
/// doubled). FirstSeen is UTC `yyyy-MM-dd HH:mm:ss`. Lines end in `\n`.
public enum WigleCSV {
    public static let formatVersion = "WigleWifi-1.6"

    public static let columnHeader =
        "MAC,SSID,AuthMode,FirstSeen,Channel,Frequency,RSSI,CurrentLatitude,CurrentLongitude,AltitudeMeters,AccuracyMeters,RCOIs,MfgrId,Type"

    /// AuthMode for BLE rows (WiGLE's documented device-type + [LE] form; the
    /// scanner can't learn the real device class from a passive scan).
    public static let bleAuthMode = "Misc [LE]"

    public static func preHeader(appRelease: String, model: String, release: String = "", device: String,
                                 display: String, board: String, brand: String) -> String {
        "\(formatVersion),appRelease=\(appRelease),model=\(model),release=\(release),device=\(device),"
            + "display=\(display),board=\(board),brand=\(brand),star=Sol,body=3,subBody=0"
    }

    public static func header(appRelease: String, model: String, release: String = "", device: String,
                              display: String, board: String, brand: String) -> String {
        preHeader(appRelease: appRelease, model: model, release: release, device: device, display: display,
                  board: board, brand: brand) + "\n" + columnHeader + "\n"
    }

    /// FirstSeen formatter. WiGLE's app writes UTC; so does every WarWalker writer.
    public static func makeTimestampFormatter(timeZone: TimeZone = TimeZone(identifier: "UTC")!) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }

    /// Quotes a field if it contains a comma, quote, CR or LF (SSIDs can hold any of these).
    public static func csvSafe(_ field: String) -> String {
        if field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    /// Shortest round-trip decimal, always with at least one decimal (162 -> "162.0").
    public static func number(_ d: Double) -> String {
        if d.isNaN || d.isInfinite { return "0.0" }
        if d == d.rounded() && abs(d) < 1e15 { return String(format: "%.1f", d) }
        return "\(d)"
    }

    public static func line(_ r: WigleRow, formatter: DateFormatter) -> String {
        let channel = r.type == .wifi && r.channel > 0 ? String(r.channel) : ""
        let freq = r.type == .wifi && r.frequency > 0 ? String(r.frequency) : ""
        let mfgr = r.mfgrId.flatMap { $0 > 0 ? String($0) : nil } ?? ""
        return [
            r.mac, csvSafe(r.ssid), csvSafe(r.authMode), formatter.string(from: r.firstSeen),
            channel, freq, String(r.rssi), number(r.lat), number(r.lon), number(r.alt),
            number(r.accuracy), "", mfgr, r.type.rawValue,
        ].joined(separator: ",") + "\n"
    }

    // MARK: Reading back (resume after iOS closed the app)

    /// Splits CSV text into records of fields (RFC 4180 quoting, quoted newlines kept).
    public static func records(_ text: String) -> [[String]] {
        var out: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var it = Array(text.unicodeScalars)[...]
        var atFieldStart = true
        while let c = it.popFirst() {
            if quoted {
                if c == "\"" {
                    if it.first == "\"" { field.unicodeScalars.append("\""); it.removeFirst() } else { quoted = false }
                } else { field.unicodeScalars.append(c) }
                continue
            }
            switch c {
            case "\"" where atFieldStart: quoted = true; atFieldStart = false
            case ",": row.append(field); field = ""; atFieldStart = true
            case "\r": continue
            case "\n":
                row.append(field); out.append(row); row = []; field = ""; atFieldStart = true
            default: field.unicodeScalars.append(c); atFieldStart = false
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); out.append(row) }
        return out
    }

    /// Rows of a WigleWifi-1.4 or -1.6 file (pre-header and header skipped, bad rows ignored).
    public static func parseRows(_ text: String, timeZone: TimeZone = TimeZone(identifier: "UTC")!) -> [WigleRow] {
        let recs = records(text)
        guard recs.count >= 2 else { return [] }
        let cols = recs[1]
        func idx(_ n: String) -> Int? { cols.firstIndex(of: n) }
        guard let iMac = idx("MAC"), let iSsid = idx("SSID"), let iAuth = idx("AuthMode"), let iSeen = idx("FirstSeen"),
              let iCh = idx("Channel"), let iRssi = idx("RSSI"), let iLat = idx("CurrentLatitude"),
              let iLon = idx("CurrentLongitude"), let iAlt = idx("AltitudeMeters"), let iAcc = idx("AccuracyMeters"),
              let iType = idx("Type") else { return [] }
        let iFreq = idx("Frequency"), iMfgr = idx("MfgrId")
        let f = makeTimestampFormatter(timeZone: timeZone)
        return recs.dropFirst(2).compactMap { r in
            guard r.count == cols.count, let kind = WigleRow.Kind(rawValue: r[iType]),
                  let seen = f.date(from: r[iSeen]), let rssi = Int(r[iRssi]),
                  let lat = Double(r[iLat]), let lon = Double(r[iLon]) else { return nil }
            return WigleRow(mac: r[iMac], ssid: r[iSsid], authMode: r[iAuth], firstSeen: seen,
                            channel: Int(r[iCh]) ?? 0, rssi: rssi, lat: lat, lon: lon,
                            alt: Double(r[iAlt]) ?? 0, accuracy: Double(r[iAcc]) ?? 0, type: kind,
                            frequency: iFreq.flatMap { Int(r[$0]) } ?? 0, mfgrId: iMfgr.flatMap { Int(r[$0]) })
        }
    }
}

/// Appends rows to a CSV file on disk, one write per row (crash-safe enough
/// for a run: whatever reached the file is kept).
public final class WigleCSVWriter {
    public let url: URL
    private let handle: FileHandle
    private let formatter: DateFormatter
    public private(set) var rowCount = 0

    /// `append`: keep an existing non-empty file (a run picked back up after iOS
    /// closed the app) and add rows after it; a half-written last line is cut off.
    /// Otherwise the file is (re)written with `header`.
    public init(url: URL, header: String, timeZone: TimeZone = TimeZone(identifier: "UTC")!, append: Bool = false) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = append ? (try? Data(contentsOf: url)) : nil
        if let existing, !existing.isEmpty {
            let keep = existing.lastIndex(of: 0x0A).map { existing.index(after: $0) } ?? existing.startIndex
            handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(keep - existing.startIndex))
            if keep == existing.startIndex { handle.write(Data(header.utf8)) }
            rowCount = max(0, existing[..<keep].reduce(0) { $1 == 0x0A ? $0 + 1 : $0 } - 2)
        } else {
            try Data(header.utf8).write(to: url, options: .atomic)
            handle = try FileHandle(forWritingTo: url)
        }
        handle.seekToEndOfFile()
        formatter = WigleCSV.makeTimestampFormatter(timeZone: timeZone)
    }

    public func append(_ row: WigleRow) {
        handle.write(Data(WigleCSV.line(row, formatter: formatter).utf8))
        rowCount += 1
    }

    public func close() {
        try? handle.synchronize()
        try? handle.close()
    }

    deinit { try? handle.close() }
}

/// Wi-Fi security as a scanner sees it, mapped to WiGLE/Android capability strings.
public struct WifiSecurity: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let wep = WifiSecurity(rawValue: 1 << 0)
    public static let wpaPersonal = WifiSecurity(rawValue: 1 << 1)
    public static let wpa2Personal = WifiSecurity(rawValue: 1 << 2)
    public static let wpa3Personal = WifiSecurity(rawValue: 1 << 3)
    public static let wpaEnterprise = WifiSecurity(rawValue: 1 << 4)
    public static let wpa2Enterprise = WifiSecurity(rawValue: 1 << 5)
    public static let wpa3Enterprise = WifiSecurity(rawValue: 1 << 6)
    public static let owe = WifiSecurity(rawValue: 1 << 7)

    /// WiGLE AuthMode string in the style Android's ScanResult.capabilities uses.
    public var wigleAuthMode: String {
        var parts: [String] = []
        if contains(.wpaPersonal) { parts.append("[WPA-PSK-CCMP+TKIP]") }
        if contains(.wpaEnterprise) { parts.append("[WPA-EAP-CCMP+TKIP]") }
        if contains(.wpa2Personal) { parts.append("[WPA2-PSK-CCMP]") }
        if contains(.wpa2Enterprise) { parts.append("[WPA2-EAP-CCMP]") }
        if contains(.wpa3Personal) { parts.append(contains(.wpa2Personal) ? "[RSN-PSK+SAE-CCMP]" : "[RSN-SAE-CCMP]") }
        if contains(.wpa3Enterprise) { parts.append("[RSN-EAP-SUITE-B-192-GCMP-256]") }
        if contains(.owe) { parts.append("[RSN-OWE-CCMP]") }
        if contains(.wep) { parts.append("[WEP]") }
        parts.append("[ESS]")
        return parts.joined()
    }
}

public enum WifiChannel {
    /// Centre frequency (MHz) for a channel on a band.
    public static func frequency(channel: Int, band: RadioBand) -> Int {
        switch band {
        case .ghz24: return channel == 14 ? 2484 : 2407 + 5 * channel
        case .ghz5: return 5000 + 5 * channel
        case .ghz6: return channel == 2 ? 5935 : 5950 + 5 * channel
        case .ble: return 0
        }
    }

    /// Channel for a centre frequency (inverse of `frequency`), 0 if unknown.
    public static func channel(frequency f: Int) -> Int {
        switch f {
        case 2484: return 14
        case 2412...2472: return (f - 2407) / 5
        case 5935: return 2
        case 5955...7115: return (f - 5950) / 5
        case 4900...5899: return (f - 5000) / 5
        default: return 0
        }
    }
}
