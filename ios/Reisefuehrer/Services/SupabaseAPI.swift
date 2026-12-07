import Foundation

/// Minimaler Zugriff auf Supabase über REST (kein SDK nötig).
struct SupabaseAPI {
    let baseURL: URL
    let key: String

    static func fromBundle() -> SupabaseAPI? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "SupabaseURL") as? String,
              let url = URL(string: s), url.host != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SupabasePublishableKey") as? String,
              !key.isEmpty else { return nil }
        return SupabaseAPI(baseURL: url, key: key)
    }

    func triggersNear(lat: Double, lon: Double, radiusM: Double) async throws -> [StoryTrigger] {
        var req = URLRequest(url: baseURL.appending(path: "rest/v1/rpc/triggers_near"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "apikey")
        if key.hasPrefix("eyJ") { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["p_lat": lat, "p_lon": lon, "p_radius_m": radiusM])
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "SupabaseAPI", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: "Server antwortet: \(body.prefix(200))"])
        }
        return try JSONDecoder().decode([StoryTrigger].self, from: data)
    }

    func publicAudioURL(path: String) -> URL {
        baseURL.appending(path: "storage/v1/object/public/audio/\(path)")
    }
}
