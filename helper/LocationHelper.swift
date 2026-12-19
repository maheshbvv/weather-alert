import CoreLocation
import CoreWLAN
import Foundation

// Finds the Mac's current location and writes the result to the file path
// given as the first argument.
// Success: "OK <latitude> <longitude> <accuracy_m> <age_s>"
// Failure: "ERR <reason>"
//
// Order of attempts:
// 1. A recent cached result (last 15 minutes).
// 2. Nearby Wi-Fi networks: a CoreWLAN scan plus Apple's Wi-Fi location
//    service. This is quick and accurate to a few dozen metres.
// 3. macOS Location Services (CoreLocation).

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    exit(2)
}
let outputPath = arguments[1]
let startedAt = Date()
let overallTimeout: TimeInterval = 32

func finish(_ text: String) -> Never {
    try? text.write(toFile: outputPath, atomically: true, encoding: .utf8)
    exit(0)
}

func validCoordinates(_ latitude: Double, _ longitude: Double) -> Bool {
    latitude.isFinite && longitude.isFinite
        && (-90.0...90.0).contains(latitude)
        && (-180.0...180.0).contains(longitude)
}

// MARK: - Cache

let cacheURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/ClimateAlert/last_location.txt")
let cacheMaxAge: TimeInterval = 900

func saveCache(_ latitude: Double, _ longitude: Double) {
    let text = String(
        format: "%.6f %.6f %.0f",
        latitude,
        longitude,
        Date().timeIntervalSince1970
    )
    try? FileManager.default.createDirectory(
        at: cacheURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try? text.write(to: cacheURL, atomically: true, encoding: .utf8)
}

func cachedLocation() -> (latitude: Double, longitude: Double, age: Double)? {
    guard let text = try? String(contentsOf: cacheURL, encoding: .utf8) else { return nil }
    let fields = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
    guard fields.count >= 3,
          let latitude = Double(fields[0]),
          let longitude = Double(fields[1]),
          let stamp = Double(fields[2]),
          validCoordinates(latitude, longitude) else { return nil }
    let age = Date().timeIntervalSince1970 - stamp
    guard age >= 0, age <= cacheMaxAge else { return nil }
    return (latitude, longitude, age)
}

func writeLocation(
    _ latitude: Double,
    _ longitude: Double,
    accuracy: Double,
    age: Double
) -> Never {
    saveCache(latitude, longitude)
    finish(
        String(
            format: "OK %.6f %.6f %.1f %.1f",
            latitude,
            longitude,
            accuracy,
            age
        )
    )
}

// MARK: - Wi-Fi positioning

func scanBSSIDs() -> [(bssid: String, rssi: Int)] {
    guard let interface = CWWiFiClient.shared().interfaces()?.first, interface.powerOn() else {
        return []
    }
    let networks = (try? interface.scanForNetworks(withSSID: nil)) ?? []
    return networks.compactMap { network -> (bssid: String, rssi: Int)? in
        guard let bssid = network.bssid?.lowercased(), bssid.count == 17 else { return nil }
        return (bssid, network.rssiValue)
    }
    .sorted { $0.rssi > $1.rssi }
}

func readVarint(_ bytes: [UInt8], _ index: inout Int) -> Int64? {
    var result: Int64 = 0
    var shift = 0
    while index < bytes.count && shift < 64 {
        let byte = bytes[index]
        index += 1
        result |= Int64(byte & 0x7f) << shift
        if byte & 0x80 == 0 { return result }
        shift += 7
    }
    return nil
}

func skipField(_ bytes: [UInt8], _ index: inout Int, wire: Int) -> Bool {
    switch wire {
    case 0:
        return readVarint(bytes, &index) != nil
    case 1:
        index += 8
        return index <= bytes.count
    case 2:
        guard let length = readVarint(bytes, &index) else { return false }
        index += Int(length)
        return index <= bytes.count
    case 5:
        index += 4
        return index <= bytes.count
    default:
        return false
    }
}

struct AccessPointLocation {
    let bssid: String
    let latitude: Double
    let longitude: Double
    let accuracy: Double
}

func parseWlocResponse(_ data: Data) -> [AccessPointLocation] {
    let bytes = [UInt8](data)
    guard bytes.count > 10 else { return [] }
    let message = Array(bytes[10...])
    var results: [AccessPointLocation] = []
    var index = 0
    while index < message.count {
        guard let key = readVarint(message, &index) else { break }
        let field = key >> 3
        let wire = Int(key & 7)
        guard field == 2 && wire == 2 else {
            if !skipField(message, &index, wire: wire) { break }
            continue
        }
        guard let length = readVarint(message, &index) else { break }
        let end = index + Int(length)
        guard end <= message.count else { break }
        var cursor = index
        var mac = ""
        var latitude: Int64?
        var longitude: Int64?
        var accuracy: Int64?
        while cursor < end {
            guard let inner = readVarint(message, &cursor) else { break }
            let innerField = inner >> 3
            let innerWire = Int(inner & 7)
            if innerField == 1 && innerWire == 2 {
                guard let len = readVarint(message, &cursor) else { break }
                let next = cursor + Int(len)
                guard next <= end else { break }
                mac = String(bytes: message[cursor..<next], encoding: .utf8) ?? ""
                cursor = next
            } else if innerField == 2 && innerWire == 2 {
                guard let len = readVarint(message, &cursor) else { break }
                let locationEnd = cursor + Int(len)
                guard locationEnd <= end else { break }
                while cursor < locationEnd {
                    guard let locKey = readVarint(message, &cursor) else { break }
                    let locField = locKey >> 3
                    let locWire = Int(locKey & 7)
                    if locWire == 0, let value = readVarint(message, &cursor) {
                        switch locField {
                        case 1: latitude = value
                        case 2: longitude = value
                        case 3: accuracy = value
                        default: break
                        }
                    } else if !skipField(message, &cursor, wire: locWire) {
                        break
                    }
                }
            } else if !skipField(message, &cursor, wire: innerWire) {
                break
            }
        }
        if let rawLat = latitude, let rawLon = longitude {
            let lat = Double(rawLat) / 1e8
            let lon = Double(rawLon) / 1e8
            if validCoordinates(lat, lon) && !(lat == -180 && lon == -180) {
                results.append(
                    AccessPointLocation(
                        bssid: mac.lowercased(),
                        latitude: lat,
                        longitude: lon,
                        accuracy: accuracy.map { Double($0) } ?? -1
                    )
                )
            }
        }
        index = end
    }
    return results
}

func wlocLookup(bssids: [String]) -> [AccessPointLocation] {
    var payload = Data()
    for bssid in bssids.prefix(10) {
        let bytes = Array(bssid.utf8)
        guard bytes.count == 17 else { continue }
        payload.append(contentsOf: [0x12, 0x13, 0x0a, 0x11])
        payload.append(contentsOf: bytes)
        payload.append(contentsOf: [0x18, 0x00, 0x20, 0x00])
    }
    guard !payload.isEmpty, payload.count < 256 else { return [] }

    var body = Data([0x00, 0x01, 0x00, 0x05])
    body.append("en_US".data(using: .utf8)!)
    body.append(contentsOf: [0x00, 0x13])
    body.append("com.apple.locationd".data(using: .utf8)!)
    body.append(contentsOf: [0x00, 0x0a])
    body.append("8.1.12B411".data(using: .utf8)!)
    body.append(contentsOf: [0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00])
    body.append(UInt8(payload.count))
    body.append(payload)

    var request = URLRequest(url: URL(string: "https://gs-loc.apple.com/clls/wloc")!)
    request.httpMethod = "POST"
    request.httpBody = body
    request.timeoutInterval = 6
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.setValue("*/*", forHTTPHeaderField: "Accept")
    request.setValue(
        "locationd/1753.17 CFNetwork/711.1.12 Darwin/14.0.0",
        forHTTPHeaderField: "User-Agent"
    )

    let semaphore = DispatchSemaphore(value: 0)
    var output: [AccessPointLocation] = []
    URLSession.shared.dataTask(with: request) { data, response, error in
        if error == nil, let data = data,
           let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
            output = parseWlocResponse(data)
        }
        semaphore.signal()
    }.resume()
    if semaphore.wait(timeout: .now() + 8) == .timedOut {
        return []
    }
    return output
}

func wifiLocation() -> (latitude: Double, longitude: Double, accuracy: Double)? {
    for attempt in 0..<2 {
        let accessPoints = scanBSSIDs()
        if accessPoints.isEmpty {
            if attempt == 0 {
                usleep(1_500_000)
                continue
            }
            return nil
        }
        let bssids = accessPoints.map { $0.bssid }
        let found = wlocLookup(bssids: bssids)
        // Use the strongest network that has a known position.
        for bssid in bssids {
            guard let hit = found.first(where: { $0.bssid == bssid }) else { continue }
            let accuracy = hit.accuracy > 0 ? hit.accuracy : 50
            return (hit.latitude, hit.longitude, accuracy)
        }
        if attempt == 0 {
            usleep(1_000_000)
        }
    }
    return nil
}

// MARK: - Start

// 1. A recent cached result is fast and accurate enough.
if let cached = cachedLocation() {
    finish(
        String(
            format: "OK %.6f %.6f %.1f %.1f",
            cached.latitude,
            cached.longitude,
            50.0,
            cached.age
        )
    )
}

// 2. Nearby Wi-Fi networks with Apple's Wi-Fi location service.
if let wifi = wifiLocation() {
    writeLocation(wifi.latitude, wifi.longitude, accuracy: wifi.accuracy, age: 0)
}

// 3. macOS Location Services.
final class Delegate: NSObject, CLLocationManagerDelegate {
    let manager: CLLocationManager
    var started = false

    init(manager: CLLocationManager) {
        self.manager = manager
        super.init()
    }

    private func start() {
        guard !started, !finished else { return }
        started = true
        // Use a recent cached position when the system has one.
        if let cached = manager.location, usable(cached) {
            let age = max(0, -cached.timestamp.timeIntervalSinceNow)
            if age <= 900 {
                writeCoreLocation(cached)
            }
        }
        // Keep listening until a fix arrives. requestLocation gives up after 10 seconds.
        manager.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        switch status {
        case .notDetermined:
            return
        case .denied, .restricted:
            finish("ERR permission denied")
        default:
            start()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !finished, let location = locations.last, usable(location) else { return }
        manager.stopUpdatingLocation()
        writeCoreLocation(location)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard !finished else { return }
        let code = (error as? CLError)?.code
        // Location unknown is temporary. Keep listening until the timeout.
        if code == .locationUnknown {
            return
        }
        finish("ERR \(error.localizedDescription)")
    }
}

func usable(_ location: CLLocation) -> Bool {
    let coordinate = location.coordinate
    return CLLocationCoordinate2DIsValid(coordinate)
        && location.horizontalAccuracy >= 0
        && coordinate.latitude.isFinite
        && coordinate.longitude.isFinite
}

func writeCoreLocation(_ location: CLLocation) -> Never {
    let age = max(0, -location.timestamp.timeIntervalSinceNow)
    writeLocation(
        location.coordinate.latitude,
        location.coordinate.longitude,
        accuracy: location.horizontalAccuracy,
        age: age
    )
}

var finished = false

let manager = CLLocationManager()
let delegate = Delegate(manager: manager)
manager.delegate = delegate
manager.desiredAccuracy = kCLLocationAccuracyHundredMeters

switch manager.authorizationStatus {
case .notDetermined:
    manager.requestAlwaysAuthorization()
case .denied, .restricted:
    // Wi-Fi positioning already failed, so there is no other source.
    finish("ERR permission denied")
default:
    delegate.locationManagerDidChangeAuthorization(manager)
}

let remaining = max(1.0, overallTimeout - Date().timeIntervalSince(startedAt))
DispatchQueue.main.asyncAfter(deadline: .now() + remaining) {
    finish("ERR timeout")
}

RunLoop.main.run()
