import Foundation

/// Minimaler Zugriff auf Supabase über REST (kein SDK nötig).
struct SupabaseAPI {
    let baseURL: URL
    let key: String
    /// Schlüssel für die Edge Function `generate-ahead` (leer = Pipeline aus).
    var pipelineToken: String = ""

    static func fromBundle() -> SupabaseAPI? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "SupabaseURL") as? String,
              let url = URL(string: s), url.host != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SupabasePublishableKey") as? String,
              !key.isEmpty else { return nil }
        let token = (Bundle.main.object(forInfoDictionaryKey: "PipelineToken") as? String) ?? ""
        return SupabaseAPI(baseURL: url, key: key, pipelineToken: token)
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

    struct AheadResult: Decodable {
        struct Outcome: Decodable { let title: String; let status: String }
        let newStories: Int?
        let outcomes: [Outcome]?
        let waiting: Int?
        let error: String?
        enum CodingKeys: String, CodingKey { case newStories = "new_stories", outcomes, waiting, error }
    }

    /// Bittet den Server, Geschichten für die Strecke voraus zu erzeugen. Dauert bis zu ~2 Minuten.
    func generateAhead(lat: Double, lon: Double, course: Double?, speedKmh: Double?) async throws -> AheadResult {
        var req = URLRequest(url: baseURL.appending(path: "functions/v1/generate-ahead"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "apikey")
        req.setValue(pipelineToken, forHTTPHeaderField: "x-pipeline-token")
        var body: [String: Any] = ["lat": lat, "lon": lon]
        if let course { body["course"] = course }
        if let speedKmh { body["speed_kmh"] = speedKmh }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 170
        let (data, resp) = try await URLSession.shared.data(for: req)
        let result = try? JSONDecoder().decode(AheadResult.self, from: data)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), let result else {
            throw NSError(domain: "Pipeline", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: result?.error ?? String(data: data.prefix(200), encoding: .utf8) ?? "?"])
        }
        return result
    }

    func publicAudioURL(path: String) -> URL {
        baseURL.appending(path: "storage/v1/object/public/audio/\(path)")
    }
}
