import Foundation

/// Current weather for a new entry from Open-Meteo (free, no key). Only the coordinates are sent.
public struct JournalWeatherClient: Sendable {
    let transport: any HTTPTransport

    public init(transport: any HTTPTransport) {
        self.transport = transport
    }

    public func current(latitude: Double, longitude: Double) async throws -> JournalWeather {
        // Two decimals (about 1 km) are plenty for the weather and say less about where exactly the entry was written.
        let lat = String(format: "%.2f", latitude), lon = String(format: "%.2f", longitude)
        guard let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,weather_code")
        else { throw APIError.decoding("Bad coordinates") }
        let response = try await transport.send(HTTPRequest(method: "GET", url: url, maxBytes: 100_000))
        guard (200..<300).contains(response.status) else { throw APIError.server(status: response.status) }
        struct Body: Decodable {
            struct Current: Decodable {
                let temperature_2m: Double
                let weather_code: Int
            }
            let current: Current
        }
        do {
            let body = try JSONDecoder().decode(Body.self, from: response.body)
            return JournalWeather(temperatureC: body.current.temperature_2m, code: body.current.weather_code)
        } catch {
            throw APIError.decoding("Unexpected weather reply")
        }
    }
}
