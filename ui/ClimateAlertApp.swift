import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers

// Climate Alert locations window.
// Shows the current Mac location and a saved places list.
// Saved places are stored in ~/Library/Application Support/ClimateAlert/locations.json.
// The Rust alert program reads the same file and skips alerts for places where alerts are off.

// MARK: - Models

struct SavedLocation: Codable, Identifiable, Hashable {
    let name: String
    let region: String?
    let country: String?
    let latitude: Double
    let longitude: Double
    var alerts: Bool?
    /// Alert below this temperature in °C. Missing means the default threshold.
    var threshold_c: Double?
    /// Alert below switch. Missing means on.
    var low_enabled: Bool?
    /// Alert above this temperature in °C. Missing means no high limit set.
    var threshold_high_c: Double?
    /// Alert above switch. Missing means on when a high limit is set.
    var high_enabled: Bool?

    var id: String { "\(name)|\(latitude)|\(longitude)" }
    var alertsOn: Bool { alerts ?? true }
    var lowEnabled: Bool { low_enabled ?? true }
    var highEnabled: Bool { high_enabled ?? (threshold_high_c != nil) }

    var subtitle: String {
        [region, country]
            .compactMap { $0 }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: ", ")
    }
}

struct StoreFile: Codable {
    var threshold_c: Double?
    var low_enabled: Bool?
    var threshold_high_c: Double?
    var high_enabled: Bool?
    var alert_sound: String?
    var telegram_bot_token: String?
    var telegram_chat_id: String?
    var locations: [SavedLocation]
}

func formatThreshold(_ value: Double) -> String {
    if value.rounded() == value {
        return String(format: "%.0f", value)
    }
    return String(format: "%.1f", value)
}

struct GeocodeResult: Identifiable, Hashable {
    let id: Int
    let name: String
    let region: String?
    let country: String?
    let latitude: Double
    let longitude: Double

    var subtitle: String {
        [region, country]
            .compactMap { $0 }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: ", ")
    }

    var savedKey: String { "\(name)|\(latitude)|\(longitude)" }
}

struct PlaceWeather: Equatable {
    var temperature: Double
    var feelsLike: Double?
    var humidity: Double?
    var wind: Double?
    var code: Int?
    var isDay: Bool
    var forecast: [DayForecast] = []
}

struct DayForecast: Identifiable, Equatable {
    let date: String
    let min: Double
    let max: Double
    let code: Int?

    var id: String { date }

    var weekdayLabel: String {
        guard let value = Self.dateFormatter.date(from: date) else { return date }
        if Calendar.current.isDateInToday(value) { return "Today" }
        return Self.weekdayFormatter.string(from: value)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let weekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE"
        return formatter
    }()
}

struct CurrentPlace {
    var name: String
    var subtitle: String
    var source: String
    var weather: PlaceWeather?
}

struct NominatimAddress: Decodable {
    let village: String?
    let town: String?
    let city: String?
    let municipality: String?
    let suburb: String?
    let hamlet: String?
    let county: String?
    let state: String?
    let country: String?
}

struct NominatimPlace: Decodable {
    let placeID: Int
    let name: String?
    let displayName: String
    let lat: String
    let lon: String
    let address: NominatimAddress?

    enum CodingKeys: String, CodingKey {
        case placeID = "place_id"
        case name
        case displayName = "display_name"
        case lat
        case lon
        case address
    }
}

struct OpenMeteoGeocodeResponse: Decodable {
    let results: [OpenMeteoGeocodeResult]?
}

struct OpenMeteoGeocodeResult: Decodable {
    let id: Int
    let name: String
    let latitude: Double
    let longitude: Double
    let country: String?
    let admin1: String?
}

struct CurrentWeather: Decodable {
    let temperature_2m: Double
    let apparent_temperature: Double?
    let relative_humidity_2m: Double?
    let weather_code: Int?
    let is_day: Int?
    let wind_speed_10m: Double?
}

struct DailyWeather: Decodable {
    let time: [String]?
    let temperature_2m_max: [Double?]?
    let temperature_2m_min: [Double?]?
    let weather_code: [Int?]?
}

struct WeatherResponse: Decodable {
    let current: CurrentWeather
    let daily: DailyWeather?
}

struct IpWhoResponse: Decodable {
    let success: Bool?
    let city: String?
    let region: String?
    let country: String?
    let latitude: Double?
    let longitude: Double?
}

struct IpPlace {
    let latitude: Double
    let longitude: Double
    let city: String?
    let region: String?
    let country: String?
}

// MARK: - Look and feel

enum WeatherLook {
    static func condition(code: Int?, isDay: Bool = true) -> (text: String, icon: String, rainy: Bool) {
        switch code ?? 0 {
        case 0:
            return ("Clear", isDay ? "sun.max.fill" : "moon.stars.fill", false)
        case 1:
            return ("Mainly clear", isDay ? "sun.max.fill" : "moon.fill", false)
        case 2:
            return ("Partly cloudy", isDay ? "cloud.sun.fill" : "cloud.moon.fill", false)
        case 3:
            return ("Overcast", "cloud.fill", false)
        case 45, 48:
            return ("Fog", "cloud.fog.fill", false)
        case 51, 53, 55, 56, 57:
            return ("Drizzle", "cloud.drizzle.fill", true)
        case 61, 63, 65, 66, 67:
            return ("Rain", "cloud.rain.fill", true)
        case 71, 73, 75, 77:
            return ("Snow", "cloud.snow.fill", true)
        case 80, 81, 82:
            return ("Rain showers", "cloud.heavyrain.fill", true)
        case 85, 86:
            return ("Snow showers", "cloud.snow.fill", true)
        case 95:
            return ("Thunderstorm", "cloud.bolt.rain.fill", true)
        case 96, 99:
            return ("Thunderstorm with hail", "cloud.bolt.rain.fill", true)
        default:
            return ("Cloudy", "cloud.fill", false)
        }
    }

    static func tempColor(_ temperature: Double) -> Color {
        switch temperature {
        case ..<10:
            return Color(red: 0.42, green: 0.36, blue: 0.86)
        case ..<15:
            return Color(red: 0.20, green: 0.45, blue: 0.86)
        case ..<20:
            return Color(red: 0.09, green: 0.55, blue: 0.76)
        case ..<25:
            return Color(red: 0.11, green: 0.58, blue: 0.41)
        case ..<30:
            return Color(red: 0.88, green: 0.50, blue: 0.12)
        default:
            return Color(red: 0.84, green: 0.23, blue: 0.17)
        }
    }

    static func heroColors(_ weather: PlaceWeather?) -> [Color] {
        let temperature = weather?.temperature ?? 22
        switch temperature {
        case ..<10:
            return [Color(red: 0.28, green: 0.33, blue: 0.62), Color(red: 0.44, green: 0.55, blue: 0.78)]
        case ..<15:
            return [Color(red: 0.14, green: 0.37, blue: 0.68), Color(red: 0.34, green: 0.62, blue: 0.83)]
        case ..<20:
            return [Color(red: 0.12, green: 0.46, blue: 0.68), Color(red: 0.36, green: 0.70, blue: 0.80)]
        case ..<25:
            return [Color(red: 0.12, green: 0.52, blue: 0.43), Color(red: 0.40, green: 0.72, blue: 0.53)]
        case ..<30:
            return [Color(red: 0.80, green: 0.48, blue: 0.13), Color(red: 0.94, green: 0.70, blue: 0.28)]
        default:
            return [Color(red: 0.74, green: 0.24, blue: 0.16), Color(red: 0.93, green: 0.50, blue: 0.22)]
        }
    }
}

// MARK: - Window chrome

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
}

struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: NSView) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = true
            // Old builds saved a tall window frame. Shrink it once to fit the content.
            if window.frame.height > 780 {
                var frame = window.frame
                frame.origin.y += frame.height - 660
                frame.size.height = 660
                window.setFrame(frame, display: true, animate: false)
            }
        }
    }
}

// MARK: - Store

@MainActor
final class LocationStore: ObservableObject {
    @Published var locations: [SavedLocation] = []
    @Published var defaultThreshold: Double = 20
    /// Alert below switch for the current location.
    @Published var defaultLowEnabled: Bool = true
    /// High alert limit for the current location. Kept even while switched off.
    @Published var defaultHighThreshold: Double?
    /// Alert above switch for the current location.
    @Published var defaultHighEnabled: Bool = false
    /// Alert sound: "default", "none", "system:<Name>", or an audio file path.
    @Published var alertSound: String = "default"
    /// Telegram bot token kept in the macOS Keychain. Never written to the JSON file.
    @Published var telegramBotToken: String = ""
    /// Telegram chat ID set in Settings. Empty means not set here.
    @Published var telegramChatID: String = ""
    @Published var query: String = ""
    @Published var results: [GeocodeResult] = []
    @Published var weather: [String: PlaceWeather] = [:]
    @Published var current: CurrentPlace?
    @Published var currentMessage: String?
    @Published var message: String?
    @Published var searching = false
    @Published var lastUpdated: Date?
    @Published var expandedForecast: Set<String> = []

    private var searchTask: Task<Void, Never>?
    private var timer: Timer?

    static var storeURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClimateAlert/locations.json")
    }

    init() {
        load()
        refreshCurrent()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }
    }

    // MARK: Saved list

    func load() {
        do {
            let data = try Data(contentsOf: Self.storeURL)
            let file = try JSONDecoder().decode(StoreFile.self, from: data)
            locations = file.locations
            defaultThreshold = min(max(file.threshold_c ?? 20, -30), 50)
            defaultLowEnabled = file.low_enabled ?? true
            defaultHighThreshold = file.threshold_high_c.map { min(max($0, -30), 50) }
            defaultHighEnabled = file.high_enabled ?? (file.threshold_high_c != nil)
            alertSound = file.alert_sound.flatMap { $0.isEmpty ? nil : $0 } ?? "default"
            telegramChatID = file.telegram_chat_id ?? ""
            let keychainToken = Self.loadKeychainToken()
            if let old = file.telegram_bot_token, !old.isEmpty {
                // Move an old plaintext token from the JSON file into the Keychain.
                if Self.saveKeychainToken(old) {
                    telegramBotToken = old
                    try? JSONEncoder().encode(
                        StoreFile(
                            threshold_c: defaultThreshold,
                            low_enabled: defaultLowEnabled,
                            threshold_high_c: defaultHighThreshold,
                            high_enabled: defaultHighEnabled,
                            alert_sound: alertSound,
                            telegram_bot_token: nil,
                            telegram_chat_id: telegramChatID.isEmpty ? nil : telegramChatID,
                            locations: locations
                        )
                    ).write(to: Self.storeURL, options: .atomic)
                } else {
                    telegramBotToken = old
                }
            } else {
                telegramBotToken = keychainToken
            }
        } catch {
            telegramBotToken = Self.loadKeychainToken()
            locations = []
        }
        refreshTemperatures()
    }

    func save() {
        do {
            let directory = Self.storeURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(
                StoreFile(
                    threshold_c: defaultThreshold,
                    low_enabled: defaultLowEnabled,
                    threshold_high_c: defaultHighThreshold,
                    high_enabled: defaultHighEnabled,
                    alert_sound: alertSound,
                    telegram_bot_token: nil,
                    telegram_chat_id: telegramChatID.isEmpty ? nil : telegramChatID,
                    locations: locations
                )
            )
            try data.write(to: Self.storeURL, options: .atomic)
        } catch {
            message = "Could not save the list: \(error.localizedDescription)"
        }
    }

    func isSaved(_ result: GeocodeResult) -> Bool {
        locations.contains { $0.id == result.savedKey }
    }

    func add(_ result: GeocodeResult) {
        let item = SavedLocation(
            name: result.name,
            region: result.region,
            country: result.country,
            latitude: result.latitude,
            longitude: result.longitude,
            alerts: true,
            threshold_c: defaultThreshold,
            low_enabled: defaultLowEnabled,
            threshold_high_c: defaultHighThreshold,
            high_enabled: defaultHighEnabled
        )
        guard !locations.contains(where: { $0.id == item.id }) else {
            message = "\(item.name) is already in the list."
            return
        }
        locations.append(item)
        save()
        query = ""
        results = []
        message = nil
        refreshTemperature(for: item)
    }

    func remove(_ item: SavedLocation) {
        locations.removeAll { $0.id == item.id }
        weather[item.id] = nil
        save()
    }

    func setAlerts(_ enabled: Bool, for item: SavedLocation) {
        guard let index = locations.firstIndex(where: { $0.id == item.id }) else { return }
        locations[index].alerts = enabled
        save()
        message = enabled ? "Alerts are on for \(item.name)." : "Alerts are off for \(item.name)."
    }

    func threshold(for item: SavedLocation) -> Double {
        item.threshold_c ?? defaultThreshold
    }

    func setDefaultLowEnabled(_ enabled: Bool) {
        defaultLowEnabled = enabled
        save()
        message = enabled
            ? "Current location alerts below \(formatThreshold(defaultThreshold))°C."
            : "Current location low alert is off."
    }

    func setDefaultThreshold(_ value: Double) {
        let clamped = min(max(value, -30), 50)
        defaultThreshold = clamped
        save()
        message = defaultLowEnabled
            ? "Current location alerts below \(formatThreshold(clamped))°C."
            : "Current location low limit is \(formatThreshold(clamped))°C (off)."
    }

    func setDefaultHighEnabled(_ enabled: Bool) {
        if enabled && defaultHighThreshold == nil {
            defaultHighThreshold = 30
        }
        defaultHighEnabled = enabled
        save()
        message = enabled
            ? "Current location alerts above \(formatThreshold(defaultHighThreshold ?? 30))°C."
            : "Current location high alert is off."
    }

    func setDefaultHighThreshold(_ value: Double) {
        let clamped = min(max(value, -30), 50)
        defaultHighThreshold = clamped
        save()
        message = defaultHighEnabled
            ? "Current location alerts above \(formatThreshold(clamped))°C."
            : "Current location high limit is \(formatThreshold(clamped))°C (off)."
    }

    func setThreshold(_ value: Double, for item: SavedLocation) {
        guard let index = locations.firstIndex(where: { $0.id == item.id }) else { return }
        let clamped = min(max(value, -30), 50)
        locations[index].threshold_c = clamped
        save()
        message = locations[index].lowEnabled
            ? "\(item.name) alerts below \(formatThreshold(clamped))°C."
            : "\(item.name) low limit is \(formatThreshold(clamped))°C (off)."
    }

    func setLowEnabled(_ enabled: Bool, for item: SavedLocation) {
        guard let index = locations.firstIndex(where: { $0.id == item.id }) else { return }
        locations[index].low_enabled = enabled
        save()
        message = enabled ? "\(item.name) low alert is on." : "\(item.name) low alert is off."
    }

    func setHighEnabled(_ enabled: Bool, for item: SavedLocation) {
        guard let index = locations.firstIndex(where: { $0.id == item.id }) else { return }
        if enabled && locations[index].threshold_high_c == nil {
            locations[index].threshold_high_c = defaultHighThreshold ?? 30
        }
        locations[index].high_enabled = enabled
        save()
        message = enabled
            ? "\(item.name) alerts above \(formatThreshold(locations[index].threshold_high_c ?? 30))°C."
            : "\(item.name) high alert is off."
    }

    func setHighThreshold(_ value: Double, for item: SavedLocation) {
        guard let index = locations.firstIndex(where: { $0.id == item.id }) else { return }
        let clamped = min(max(value, -30), 50)
        locations[index].threshold_high_c = clamped
        save()
        message = locations[index].highEnabled
            ? "\(item.name) alerts above \(formatThreshold(clamped))°C."
            : "\(item.name) high limit is \(formatThreshold(clamped))°C (off)."
    }

    func toggleForecast(for item: SavedLocation) {
        if expandedForecast.contains(item.id) {
            expandedForecast.remove(item.id)
        } else {
            expandedForecast.insert(item.id)
        }
    }

    // MARK: Alert sound

    nonisolated static let systemSoundNames: [String] = {
        let directory = "/System/Library/Sounds"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return names
            .filter { $0.hasSuffix(".aiff") }
            .map { String($0.dropLast(5)) }
            .sorted()
    }()

    nonisolated static func soundPath(_ spec: String) -> String? {
        if spec.hasPrefix("system:") {
            let name = String(spec.dropFirst("system:".count))
            guard !name.isEmpty, !name.contains("/") else { return nil }
            return "/System/Library/Sounds/\(name).aiff"
        }
        if spec.hasPrefix("/") {
            return spec
        }
        return nil
    }

    func setAlertSound(_ value: String) {
        alertSound = value
        save()
        switch value {
        case "default":
            message = "Alert sound set to the default sound."
        case "none":
            message = "Alert sound is off."
        case let spec where spec.hasPrefix("system:"):
            message = "Alert sound set to \(spec.dropFirst("system:".count))."
        default:
            message = "Alert sound set to \((value as NSString).lastPathComponent)."
        }
    }

    func chooseSoundFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose Alert Sound"
        panel.prompt = "Choose"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio]
        if panel.runModal() == .OK, let url = panel.url {
            setAlertSound(url.path)
        }
    }

    nonisolated static let keychainService = "local.climate-alert.telegram"
    nonisolated static let keychainAccount = "bot-token"

    nonisolated static func runSecurity(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (-1, "")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        return (process.terminationStatus, text)
    }

    nonisolated static func loadKeychainToken() -> String {
        let result = runSecurity([
            "find-generic-password",
            "-s", keychainService,
            "-a", keychainAccount,
            "-w",
        ])
        guard result.status == 0 else { return "" }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Saves the token in the macOS Keychain. An empty token removes the item.
    @discardableResult
    nonisolated static func saveKeychainToken(_ token: String) -> Bool {
        if token.isEmpty {
            _ = runSecurity([
                "delete-generic-password",
                "-s", keychainService,
                "-a", keychainAccount,
            ])
            return true
        }
        let result = runSecurity([
            "add-generic-password",
            "-A",
            "-U",
            "-s", keychainService,
            "-a", keychainAccount,
            "-w", token,
        ])
        return result.status == 0
    }

    func setTelegram(token: String, chatID: String) {
        let newToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let newChatID = chatID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.saveKeychainToken(newToken) else {
            message = "Could not save the bot token in the macOS Keychain."
            return
        }
        telegramBotToken = newToken
        telegramChatID = newChatID
        save()
        message = telegramBotToken.isEmpty && telegramChatID.isEmpty
            ? "Telegram alerts are off."
            : "Telegram settings saved."
    }

    func previewSound() {
        guard let path = Self.soundPath(alertSound),
              FileManager.default.fileExists(atPath: path) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        process.arguments = [path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    func refreshAll() {
        refreshTemperatures()
        refreshCurrent()
    }

    func refreshTemperatures() {
        for item in locations {
            refreshTemperature(for: item)
        }
    }

    func refreshTemperature(for item: SavedLocation) {
        Task {
            if let value = await Self.fetchWeather(latitude: item.latitude, longitude: item.longitude) {
                weather[item.id] = value
                lastUpdated = Date()
            }
        }
    }

    func refreshCurrent() {
        currentMessage = nil
        Task {
            if let place = await Self.locateCurrent() {
                current = place
                currentMessage = nil
                lastUpdated = Date()
            } else if current == nil {
                currentMessage = "Could not get the current location."
            }
        }
    }

    // MARK: Search

    func queryChanged() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()
        message = nil

        guard text.count >= 2 else {
            results = []
            searching = false
            return
        }

        searching = true
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            await runSearch(text)
        }
    }

    func searchNow() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searchTask?.cancel()
        message = nil
        searching = true
        searchTask = Task {
            await runSearch(text)
        }
    }

    private func runSearch(_ text: String) async {
        var places = (try? await Self.searchNominatim(text)) ?? []
        if places.isEmpty {
            places = (try? await Self.searchOpenMeteo(text)) ?? []
        }
        guard !Task.isCancelled else { return }
        guard query.trimmingCharacters(in: .whitespacesAndNewlines) == text else { return }
        results = places
        searching = false
        if places.isEmpty {
            message = "No places found for \"\(text)\"."
        }
    }

    // MARK: Network

    nonisolated static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("ClimateAlert/1.0 (macOS weather alert)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        return request
    }

    nonisolated static func firstNonEmpty(_ values: [String?]) -> String? {
        for value in values {
            if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    nonisolated static func searchNominatim(_ name: String) async throws -> [GeocodeResult] {
        var components = URLComponents(string: "https://nominatim.openstreetmap.org/search")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "q", value: name),
            URLQueryItem(name: "addressdetails", value: "1"),
            URLQueryItem(name: "limit", value: "8"),
        ]
        let (data, response) = try await URLSession.shared.data(for: request(components.url!))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let places = try JSONDecoder().decode([NominatimPlace].self, from: data)

        return places.compactMap { place in
            guard let latitude = Double(place.lat), let longitude = Double(place.lon) else {
                return nil
            }
            let address = place.address
            let displayFirst = place.displayName
                .split(separator: ",")
                .first
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let city = firstNonEmpty([
                address?.village,
                address?.town,
                address?.city,
                address?.municipality,
                address?.suburb,
                address?.hamlet,
                place.name,
                displayFirst,
            ]) ?? "Unknown place"
            let region = firstNonEmpty([address?.state, address?.county])
            let country = firstNonEmpty([address?.country])

            return GeocodeResult(
                id: place.placeID,
                name: city,
                region: region,
                country: country,
                latitude: latitude,
                longitude: longitude
            )
        }
    }

    nonisolated static func searchOpenMeteo(_ name: String) async throws -> [GeocodeResult] {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "count", value: "8"),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "format", value: "json"),
        ]
        let (data, response) = try await URLSession.shared.data(from: components.url!)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let decoded = try JSONDecoder().decode(OpenMeteoGeocodeResponse.self, from: data)
        return (decoded.results ?? []).map { result in
            GeocodeResult(
                id: result.id,
                name: result.name,
                region: result.admin1,
                country: result.country,
                latitude: result.latitude,
                longitude: result.longitude
            )
        }
    }

    nonisolated static func fetchWeather(latitude: Double, longitude: Double) async -> PlaceWeather? {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(latitude)),
            URLQueryItem(name: "longitude", value: String(longitude)),
            URLQueryItem(
                name: "current",
                value: "temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,is_day,wind_speed_10m"
            ),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,weather_code"),
            URLQueryItem(name: "forecast_days", value: "7"),
            URLQueryItem(name: "temperature_unit", value: "celsius"),
            URLQueryItem(name: "timezone", value: "auto"),
        ]
        do {
            let (data, _) = try await URLSession.shared.data(from: components.url!)
            let decoded = try JSONDecoder().decode(WeatherResponse.self, from: data)
            let current = decoded.current
            var forecast: [DayForecast] = []
            if let daily = decoded.daily, let times = daily.time {
                let maxes = daily.temperature_2m_max ?? []
                let mins = daily.temperature_2m_min ?? []
                let codes = daily.weather_code ?? []
                for (index, date) in times.enumerated() where index < maxes.count && index < mins.count {
                    guard let high = maxes[index], let low = mins[index] else { continue }
                    forecast.append(
                        DayForecast(
                            date: date,
                            min: low,
                            max: high,
                            code: index < codes.count ? codes[index] : nil
                        )
                    )
                }
            }
            return PlaceWeather(
                temperature: current.temperature_2m,
                feelsLike: current.apparent_temperature,
                humidity: current.relative_humidity_2m,
                wind: current.wind_speed_10m,
                code: current.weather_code,
                isDay: (current.is_day ?? 1) == 1,
                forecast: forecast
            )
        } catch {
            return nil
        }
    }

    // MARK: Current location

    nonisolated static func locateCurrent() async -> CurrentPlace? {
        var latitude: Double?
        var longitude: Double?
        var city: String?
        var region: String?
        var country: String?
        var source = "This Mac"

        if let coords = macHelperLocation() {
            latitude = coords.0
            longitude = coords.1
        } else if let ip = try? await ipLocation() {
            latitude = ip.latitude
            longitude = ip.longitude
            city = ip.city
            region = ip.region
            country = ip.country
            source = "Network location"
        }

        guard let lat = latitude, let lon = longitude else { return nil }

        if source == "This Mac",
           let names = try? await reverseGeocode(latitude: lat, longitude: lon) {
            city = names.0 ?? city
            region = names.1 ?? region
            country = names.2 ?? country
        }

        let name = firstNonEmpty([city]) ?? "Current Location"
        let subtitle = [region, country]
            .compactMap { $0 }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: ", ")
        let weather = await fetchWeather(latitude: lat, longitude: lon)

        return CurrentPlace(name: name, subtitle: subtitle, source: source, weather: weather)
    }

    nonisolated static func macHelperLocation() -> (Double, Double)? {
        let app = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClimateAlert/ClimateLocation.app")
        guard FileManager.default.fileExists(atPath: app.path) else { return nil }

        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("climate-ui-location-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: out) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-W", "-n", app.path, "--args", out.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()

        guard let text = try? String(contentsOf: out, encoding: .utf8) else { return nil }
        let fields = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        guard fields.count >= 3, fields[0] == "OK",
              let lat = Double(fields[1]), let lon = Double(fields[2]) else {
            return nil
        }
        return (lat, lon)
    }

    nonisolated static func ipLocation() async throws -> IpPlace {
        let url = URL(string: "https://ipwho.is/")!
        let (data, _) = try await URLSession.shared.data(from: url)
        let payload = try JSONDecoder().decode(IpWhoResponse.self, from: data)
        guard let latitude = payload.latitude, let longitude = payload.longitude,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw URLError(.badServerResponse)
        }
        return IpPlace(
            latitude: latitude,
            longitude: longitude,
            city: payload.city,
            region: payload.region,
            country: payload.country
        )
    }

    nonisolated static func reverseGeocode(
        latitude: Double,
        longitude: Double
    ) async throws -> (String?, String?, String?) {
        var components = URLComponents(string: "https://nominatim.openstreetmap.org/reverse")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "lat", value: String(latitude)),
            URLQueryItem(name: "lon", value: String(longitude)),
            URLQueryItem(name: "zoom", value: "14"),
            URLQueryItem(name: "addressdetails", value: "1"),
        ]
        let (data, response) = try await URLSession.shared.data(for: request(components.url!))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let place = try JSONDecoder().decode(NominatimPlace.self, from: data)
        let address = place.address
        let city = firstNonEmpty([
            address?.village,
            address?.town,
            address?.city,
            address?.municipality,
            address?.suburb,
            address?.hamlet,
        ])
        let region = firstNonEmpty([address?.state, address?.county])
        let country = firstNonEmpty([address?.country])
        return (city, region, country)
    }
}

// MARK: - Cards

struct GlassCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

struct SavedPlaceCard: View {
    let item: SavedLocation
    let weather: PlaceWeather?
    let alertsOn: Bool
    let lowEnabled: Bool
    let threshold: Double
    let highEnabled: Bool
    let highThreshold: Double?
    let highStart: Double
    let onToggleAlerts: (Bool) -> Void
    let onSetLowEnabled: (Bool) -> Void
    let onSetThreshold: (Double) -> Void
    let onSetHighEnabled: (Bool) -> Void
    let onSetHighThreshold: (Double) -> Void
    let onRemove: () -> Void
    let forecastExpanded: Bool
    let onToggleForecast: () -> Void

    private var look: (text: String, icon: String, rainy: Bool) {
        WeatherLook.condition(code: weather?.code, isDay: weather?.isDay ?? true)
    }

    private var detail: String {
        var parts: [String] = []
        if let weather = weather {
            parts.append(look.text)
            if let feels = weather.feelsLike {
                parts.append(String(format: "Feels %.0f°", feels))
            }
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: WeatherLook.heroColors(weather),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 48, height: 48)
                    Image(systemName: weather == nil ? "mappin.and.ellipse" : look.icon)
                        .font(.system(size: 21, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.body.weight(.semibold))
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 8) {
                    Button {
                        onRemove()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .opacity(0.7)
                    .help("Remove \(item.name)")

                    if let temperature = weather?.temperature {
                        Text(String(format: "%.1f°C", temperature))
                            .font(.title3.weight(.bold).monospacedDigit())
                            .foregroundStyle(WeatherLook.tempColor(temperature))
                    } else {
                        Text("—")
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 5) {
                        Image(systemName: alertsOn ? "bell.fill" : "bell.slash")
                            .font(.caption)
                            .foregroundStyle(alertsOn ? Color.orange : Color.secondary)
                        Toggle(
                            "Alerts for \(item.name)",
                            isOn: Binding(
                                get: { alertsOn },
                                set: { onToggleAlerts($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .help(alertsOn ? "Alerts are on for \(item.name)" : "Alerts are off for \(item.name)")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                belowRow
                aboveRow
            }
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(alertsOn ? 1 : 0.45)
            .disabled(!alertsOn)

            if let forecast = weather?.forecast, !forecast.isEmpty {
                Divider().opacity(0.5)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { onToggleForecast() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar")
                            .font(.caption2)
                        Text("7-day forecast")
                            .font(.caption)
                        Spacer()
                        Image(systemName: forecastExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show or hide the 7-day forecast for \(item.name)")

                if forecastExpanded {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(forecast.prefix(7)) { day in
                            VStack(spacing: 3) {
                                Text(day.weekdayLabel)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Image(systemName: WeatherLook.condition(code: day.code).icon)
                                    .font(.system(size: 13))
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle(WeatherLook.tempColor(day.max))
                                Text("\(Int(day.max.rounded()))°")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                Text("\(Int(day.min.rounded()))°")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var aboveValue: Double {
        highThreshold ?? highStart
    }

    private var belowRow: some View {
        HStack(spacing: 4) {
            Image(systemName: "bell.badge")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text("Alert below")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if lowEnabled {
                Button {
                    onSetThreshold(threshold - 1)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(threshold <= -30 ? Color.secondary.opacity(0.4) : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(threshold <= -30)
                .help("Lower the low alert limit for \(item.name)")
                Text("\(formatThreshold(threshold))°C")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 34)
                Button {
                    onSetThreshold(threshold + 1)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(threshold >= 50 ? Color.secondary.opacity(0.4) : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(threshold >= 50)
                .help("Raise the low alert limit for \(item.name)")
            } else {
                Text("Off")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: 34)
            }
            Toggle(
                "Low alert for \(item.name)",
                isOn: Binding(
                    get: { lowEnabled },
                    set: { onSetLowEnabled($0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help(lowEnabled ? "Turn off the low alert for \(item.name)" : "Turn on the low alert for \(item.name)")
        }
    }

    private var aboveRow: some View {
        HStack(spacing: 4) {
            Image(systemName: "bell.badge")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text("Alert above")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if highEnabled {
                Button {
                    onSetHighThreshold(aboveValue - 1)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(aboveValue <= -30 ? Color.secondary.opacity(0.4) : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(aboveValue <= -30)
                .help("Lower the high alert limit for \(item.name)")
                Text("\(formatThreshold(aboveValue))°C")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 34)
                Button {
                    onSetHighThreshold(aboveValue + 1)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(aboveValue >= 50 ? Color.secondary.opacity(0.4) : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(aboveValue >= 50)
                .help("Raise the high alert limit for \(item.name)")
            } else {
                Text("Off")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: 34)
            }
            Toggle(
                "High alert for \(item.name)",
                isOn: Binding(
                    get: { highEnabled },
                    set: { onSetHighEnabled($0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help(highEnabled ? "Turn off the high alert for \(item.name)" : "Turn on the high alert for \(item.name)")
        }
    }
}

// MARK: - Settings

struct TelegramChatOption: Identifiable, Hashable {
    let id: String
    let name: String
}

@MainActor
final class TelegramSettingsModel: ObservableObject {
    @Published var token: String = ""
    @Published var chatID: String = ""
    @Published var chats: [TelegramChatOption] = []
    @Published var status: String?
    @Published var busy = false
    @Published var isPresented = false

    var trimmedToken: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedChatID: String {
        chatID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func reset(from store: LocationStore) {
        token = store.telegramBotToken
        chatID = store.telegramChatID
        chats = []
        status = nil
        busy = false
    }

    func save(store: LocationStore) {
        store.setTelegram(token: trimmedToken, chatID: trimmedChatID)
        status = store.telegramBotToken.isEmpty && store.telegramChatID.isEmpty
            ? "Saved. Telegram alerts are off."
            : "Saved. The alert program uses these values on the next check."
    }

    func findChatIDs() {
        busy = true
        status = nil
        chats = []
        let token = trimmedToken
        Task {
            let result = await Self.fetchChats(token: token)
            self.busy = false
            switch result {
            case .success(let found):
                self.chats = found
                self.status = found.isEmpty
                    ? "No chats found. Open your bot in Telegram, send /start, then try again."
                    : nil
            case .failure(let error):
                self.status = error.localizedDescription
            }
        }
    }

    func sendTest() {
        busy = true
        status = nil
        let token = trimmedToken
        let chatID = trimmedChatID
        Task {
            let result = await Self.sendTestMessage(token: token, chatID: chatID)
            self.busy = false
            switch result {
            case .success:
                self.status = "Test message sent. Check Telegram."
            case .failure(let error):
                self.status = error.localizedDescription
            }
        }
    }

    nonisolated static func telegramError(_ payload: [String: Any], fallback: String) -> String {
        if let description = payload["description"] as? String, !description.isEmpty {
            return "Telegram error: \(description)"
        }
        return fallback
    }

    nonisolated static func fetchChats(token: String) async -> Result<[TelegramChatOption], Error> {
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/getUpdates") else {
            return .failure(SettingsError("The bot token has an invalid character."))
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(SettingsError("Telegram returned an unexpected response."))
            }
            guard payload["ok"] as? Bool == true else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                return .failure(SettingsError(telegramError(payload, fallback: "Telegram returned HTTP \(code).")))
            }
            let updates = payload["result"] as? [[String: Any]] ?? []
            var seen = Set<String>()
            var options: [TelegramChatOption] = []
            for update in updates {
                guard let message = (update["message"] as? [String: Any]) ?? (update["channel_post"] as? [String: Any]),
                      let chat = message["chat"] as? [String: Any],
                      let id = chat["id"] as? NSNumber else { continue }
                let idText = id.stringValue
                guard !seen.contains(idText) else { continue }
                seen.insert(idText)
                let sender = message["from"] as? [String: Any]
                let fullName = [
                    chat["first_name"] as? String ?? sender?["first_name"] as? String,
                    chat["last_name"] as? String ?? sender?["last_name"] as? String,
                ]
                .compactMap { $0 }
                .joined(separator: " ")
                let name = [
                    chat["title"] as? String,
                    fullName,
                    chat["username"] as? String ?? sender?["username"] as? String,
                ]
                .compactMap { $0 }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty } ?? "unnamed chat"
                options.append(TelegramChatOption(id: idText, name: name))
            }
            return .success(options)
        } catch {
            return .failure(SettingsError("Could not reach Telegram: \(error.localizedDescription)"))
        }
    }

    nonisolated static func sendTestMessage(token: String, chatID: String) async -> Result<Void, Error> {
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage") else {
            return .failure(SettingsError("The bot token has an invalid character."))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "chat_id": chatID,
            "text": "✅ Climate Alert test\n\nTelegram alerts are ready.",
            "disable_web_page_preview": true,
        ])
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let payload = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            guard payload["ok"] as? Bool == true else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                return .failure(SettingsError(telegramError(payload, fallback: "Telegram returned HTTP \(code).")))
            }
            return .success(())
        } catch {
            return .failure(SettingsError("Could not reach Telegram: \(error.localizedDescription)"))
        }
    }
}

struct SettingsError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct TelegramSettingsView: View {
    @ObservedObject var store: LocationStore
    @ObservedObject var model: TelegramSettingsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "gearshape.fill")
                    .foregroundStyle(.secondary)
                Text("Settings")
                    .font(.title2.weight(.bold))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Telegram Alerts")
                    .font(.headline)
                Text("Get alerts in Telegram too. Leave both fields blank to use Mac alerts only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                TextField("Bot token", text: $model.token)
                    .textFieldStyle(.roundedBorder)
                    .help("Token from @BotFather")

                HStack(spacing: 8) {
                    TextField("Chat ID", text: $model.chatID)
                        .textFieldStyle(.roundedBorder)
                        .help("Chat ID that receives the alerts")
                    Button {
                        model.findChatIDs()
                    } label: {
                        if model.busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Find Chat ID")
                        }
                    }
                    .disabled(model.trimmedToken.isEmpty || model.busy)
                    .help("List chats that sent a message to your bot")
                }

                if !model.chats.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Found chats. Press one to use its ID:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(model.chats) { chat in
                            Button {
                                model.chatID = chat.id
                                model.status = "Chat ID set to \(chat.name) (\(chat.id)). Press Save."
                            } label: {
                                HStack {
                                    Image(systemName: model.chatID == chat.id ? "checkmark.circle.fill" : "person.crop.circle")
                                    Text("\(chat.name) — \(chat.id)")
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 3)
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                }

                if let status = model.status {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Button("Send Test Message") {
                        model.sendTest()
                    }
                    .disabled(model.trimmedToken.isEmpty || model.trimmedChatID.isEmpty || model.busy)
                    Spacer()
                    Button("Save") {
                        model.save(store: store)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy)
                }

                Text("In Telegram, open @BotFather and send /newbot. Copy the token into Bot token. Then open your new bot and send /start. Press Find Chat ID to get your chat ID.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))

            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onAppear {
            model.reset(from: store)
        }
    }
}

// MARK: - Window content

struct ContentView: View {
    @StateObject private var store = LocationStore()
    @StateObject private var settingsModel = TelegramSettingsModel()

    private var queryText: String {
        store.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            VisualEffectView(material: .underWindowBackground)
                .ignoresSafeArea()

            ambientTint
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heroCard
                    forecastPanel
                    if !queryText.isEmpty || store.searching {
                        searchPanel
                    } else {
                        savedPanel
                        soundPanel
                    }
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 20)
            }
        }
        .frame(minWidth: 500, minHeight: 520)
        .background(WindowConfigurator())
        .searchable(text: $store.query, placement: .toolbar, prompt: "Search cities")
        .onSubmit(of: .search) { store.searchNow() }
        .onChange(of: store.query) { _, _ in store.queryChanged() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    settingsModel.isPresented = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Settings")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.refreshAll()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Refresh weather")
            }
        }
        .sheet(isPresented: $settingsModel.isPresented) {
            TelegramSettingsView(store: store, model: settingsModel)
        }
    }

    private var ambientTint: some View {
        let colors = WeatherLook.heroColors(store.current?.weather)
        return LinearGradient(
            colors: [colors[0].opacity(0.30), colors[1].opacity(0.16)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: Hero

    @ViewBuilder
    private var heroCard: some View {
        let weather = store.current?.weather
        let isNight = weather?.isDay == false
        let rainy = weather.map { WeatherLook.condition(code: $0.code, isDay: $0.isDay).rainy } ?? false

        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: WeatherLook.heroColors(weather),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.black.opacity(isNight ? 0.38 : (rainy ? 0.18 : 0)),
                            Color.black.opacity(isNight ? 0.14 : (rainy ? 0.08 : 0)),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Current Location")
                            .font(.caption.weight(.semibold))
                            .textCase(.uppercase)
                            .tracking(0.8)
                            .opacity(0.75)
                        if let current = store.current {
                            Text(current.name)
                                .font(.title.weight(.bold))
                            Text(current.subtitle.isEmpty ? current.source : "\(current.subtitle) · \(current.source)")
                                .font(.subheadline)
                                .opacity(0.88)
                        } else if let error = store.currentMessage {
                            Text("Location unavailable")
                                .font(.title2.weight(.bold))
                            Text(error)
                                .font(.footnote)
                                .opacity(0.88)
                        } else {
                            Text("Locating…")
                                .font(.title2.weight(.bold))
                            Text("Using this Mac's location")
                                .font(.footnote)
                                .opacity(0.88)
                        }
                    }
                    Spacer(minLength: 10)
                    if let weather = weather {
                        Image(systemName: WeatherLook.condition(code: weather.code, isDay: weather.isDay).icon)
                            .font(.system(size: 46, weight: .regular))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.white)
                    } else if store.current == nil && store.currentMessage == nil {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                            .padding(.top, 10)
                    }
                }

                HStack(alignment: .bottom, spacing: 14) {
                    if let temperature = weather?.temperature {
                        Text(String(format: "%.1f°", temperature))
                            .font(.system(size: 62, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(WeatherLook.condition(code: weather?.code, isDay: weather?.isDay ?? true).text)
                                .font(.headline)
                            if let detail = heroDetail(weather) {
                                Text(detail)
                                    .font(.footnote)
                                    .opacity(0.88)
                            }
                        }
                        .padding(.bottom, 12)
                    } else {
                        Text("—")
                            .font(.system(size: 62, weight: .semibold, design: .rounded))
                            .opacity(0.55)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "bell.fill")
                            .font(.caption)
                        Text("Alert below")
                            .font(.footnote.weight(.medium))
                        Spacer(minLength: 8)
                        if store.defaultLowEnabled {
                            Button {
                                store.setDefaultThreshold(store.defaultThreshold - 1)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(.white.opacity(store.defaultThreshold <= -30 ? 0.35 : 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(store.defaultThreshold <= -30)
                            .help("Lower the low alert limit for this location")

                            Text("\(formatThreshold(store.defaultThreshold))°C")
                                .font(.callout.weight(.semibold).monospacedDigit())
                                .frame(minWidth: 42)

                            Button {
                                store.setDefaultThreshold(store.defaultThreshold + 1)
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(.white.opacity(store.defaultThreshold >= 50 ? 0.35 : 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(store.defaultThreshold >= 50)
                            .help("Raise the low alert limit for this location")
                        } else {
                            Text("Off")
                                .font(.callout.weight(.semibold))
                                .frame(minWidth: 42)
                        }
                        Toggle(
                            "Low alert for this location",
                            isOn: Binding(
                                get: { store.defaultLowEnabled },
                                set: { store.setDefaultLowEnabled($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .tint(.white)
                        .help(store.defaultLowEnabled
                            ? "Turn off the low alert for this location"
                            : "Turn on the low alert for this location")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.16), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))

                    HStack(spacing: 6) {
                        Image(systemName: "bell.fill")
                            .font(.caption)
                        Text("Alert above")
                            .font(.footnote.weight(.medium))
                        Spacer(minLength: 8)
                        if store.defaultHighEnabled {
                            let high = store.defaultHighThreshold ?? 30
                            Button {
                                store.setDefaultHighThreshold(high - 1)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(.white.opacity(high <= -30 ? 0.35 : 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(high <= -30)
                            .help("Lower the high alert limit for this location")

                            Text("\(formatThreshold(high))°C")
                                .font(.callout.weight(.semibold).monospacedDigit())
                                .frame(minWidth: 42)

                            Button {
                                store.setDefaultHighThreshold(high + 1)
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(.white.opacity(high >= 50 ? 0.35 : 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(high >= 50)
                            .help("Raise the high alert limit for this location")
                        } else {
                            Text("Off")
                                .font(.callout.weight(.semibold))
                                .frame(minWidth: 42)
                        }
                        Toggle(
                            "High alert for this location",
                            isOn: Binding(
                                get: { store.defaultHighEnabled },
                                set: { store.setDefaultHighEnabled($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .tint(.white)
                        .help(store.defaultHighEnabled
                            ? "Turn off the high alert for this location"
                            : "Turn on the high alert for this location")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.16), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                }
            }
            .foregroundStyle(.white)
            .padding(22)
        }
        .frame(minHeight: 250)
        .shadow(color: Color.black.opacity(0.22), radius: 18, x: 0, y: 10)
    }

    // MARK: Forecast

    @ViewBuilder
    private var forecastPanel: some View {
        if let forecast = store.current?.weather?.forecast, !forecast.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("7-Day Forecast")
                        .font(.headline)
                    Spacer()
                    if let name = store.current?.name {
                        Text(name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 4)

                GlassCard {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(forecast.prefix(7)) { day in
                            VStack(spacing: 5) {
                                Text(day.weekdayLabel)
                                    .font(.caption.weight(.semibold))
                                Image(systemName: WeatherLook.condition(code: day.code).icon)
                                    .font(.system(size: 18))
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle(WeatherLook.tempColor(day.max))
                                Text("\(Int(day.max.rounded()))°")
                                    .font(.callout.weight(.semibold).monospacedDigit())
                                Text("\(Int(day.min.rounded()))°")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .help(
                                "\(WeatherLook.condition(code: day.code).text): "
                                + "high \(Int(day.max.rounded()))°C, low \(Int(day.min.rounded()))°C"
                            )
                        }
                    }
                }
            }
        }
    }

    private func heroDetail(_ weather: PlaceWeather?) -> String? {
        guard let weather = weather else { return nil }
        var parts: [String] = []
        if let feels = weather.feelsLike {
            parts.append(String(format: "Feels like %.1f°C", feels))
        }
        if let humidity = weather.humidity {
            parts.append(String(format: "Humidity %.0f%%", humidity))
        }
        if let wind = weather.wind {
            parts.append(String(format: "Wind %.0f km/h", wind))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Saved places

    @ViewBuilder
    private var savedPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Saved Places")
                    .font(.headline)
                Spacer()
                if !store.locations.isEmpty {
                    Text("\(store.locations.count) \(store.locations.count == 1 ? "place" : "places")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)

            if store.locations.isEmpty {
                GlassCard {
                    HStack(spacing: 12) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("No saved places yet")
                                .font(.body.weight(.medium))
                            Text("Search for a city in the toolbar to add it. Use the bell switch to turn alerts on or off. Use the − and + buttons to set the low alert limit, and the Alert above switch for a high alert limit.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(store.locations) { item in
                        SavedPlaceCard(
                            item: item,
                            weather: store.weather[item.id],
                            alertsOn: item.alertsOn,
                            lowEnabled: item.lowEnabled,
                            threshold: store.threshold(for: item),
                            highEnabled: item.highEnabled,
                            highThreshold: item.threshold_high_c,
                            highStart: store.defaultHighThreshold ?? 30,
                            onToggleAlerts: { store.setAlerts($0, for: item) },
                            onSetLowEnabled: { store.setLowEnabled($0, for: item) },
                            onSetThreshold: { store.setThreshold($0, for: item) },
                            onSetHighEnabled: { store.setHighEnabled($0, for: item) },
                            onSetHighThreshold: { store.setHighThreshold($0, for: item) },
                            onRemove: { store.remove(item) },
                            forecastExpanded: store.expandedForecast.contains(item.id),
                            onToggleForecast: { store.toggleForecast(for: item) }
                        )
                    }
                }
            }
        }
    }

    // MARK: Alert sound

    @ViewBuilder
    private var soundPanel: some View {
        let sounds = LocationStore.systemSoundNames
        let current = store.alertSound
        let isCustomFile = current.hasPrefix("/")
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.wave.2.fill")
                        .foregroundStyle(.secondary)
                    Text("Alert sound")
                        .font(.body.weight(.medium))
                    Spacer(minLength: 8)
                    if LocationStore.soundPath(current) != nil {
                        Button {
                            store.previewSound()
                        } label: {
                            Image(systemName: "play.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Play the selected sound")
                    }
                    Picker(
                        "Alert sound",
                        selection: Binding(
                            get: { store.alertSound },
                            set: { store.setAlertSound($0) }
                        )
                    ) {
                        Text("Default").tag("default")
                        Text("None (silent)").tag("none")
                        Divider()
                        ForEach(sounds, id: \.self) { name in
                            Text(name).tag("system:\(name)")
                        }
                        if isCustomFile {
                            Divider()
                            Text((current as NSString).lastPathComponent).tag(current)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 160)
                    Button("Choose File…") {
                        store.chooseSoundFile()
                    }
                    .controlSize(.small)
                    .help("Use an mp3, m4a, aiff or wav file from your Mac")
                }
                Text(soundCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var soundCaption: String {
        let current = store.alertSound
        if current.hasPrefix("/") {
            return (current as NSString).lastPathComponent
        }
        if current == "none" {
            return "No sound plays with a Mac alert."
        }
        if current == "default" {
            return "Uses the normal Mac notification sound."
        }
        if current.hasPrefix("system:") {
            return "Apple system sound: \(current.dropFirst("system:".count))."
        }
        return ""
    }

    // MARK: Search results

    @ViewBuilder
    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Search Results")
                    .font(.headline)
                Spacer()
                if store.searching {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 4)

            if let message = store.message {
                GlassCard {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if store.results.isEmpty && store.searching {
                GlassCard {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Searching…")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                GlassCard {
                    VStack(spacing: 0) {
                        ForEach(Array(store.results.enumerated()), id: \.element.id) { index, result in
                            searchRow(result)
                            if index < store.results.count - 1 {
                                Divider()
                                    .padding(.vertical, 2)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func searchRow(_ result: GeocodeResult) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "mappin.circle.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.name)
                    .font(.body.weight(.medium))
                if !result.subtitle.isEmpty {
                    Text(result.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if store.isSaved(result) {
                Label("Added", systemImage: "checkmark")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    store.add(result)
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help("Add \(result.name)")
            }
        }
        .padding(.vertical, 7)
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let message = store.message, queryText.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let updated = store.lastUpdated {
                Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
    }
}

@main
struct ClimateAlertApp: App {
    var body: some Scene {
        WindowGroup("Climate Alert") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 540, height: 600)
    }
}
