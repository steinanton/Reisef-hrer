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
    func generateAhead(lat: Double, lon: Double, course: Double?, speedKmh: Double?, refill: Bool = false) async throws -> AheadResult {
        var req = URLRequest(url: baseURL.appending(path: "functions/v1/generate-ahead"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "apikey")
        req.setValue(pipelineToken, forHTTPHeaderField: "x-pipeline-token")
        var body: [String: Any] = ["lat": lat, "lon": lon]
        if let course { body["course"] = course }
        if let speedKmh { body["speed_kmh"] = speedKmh }
        if refill { body["refill"] = true }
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

    /// Daumen hoch (+1) oder runter (−1) für eine Geschichte.
    func submitFeedback(storyId: UUID, vote: Int) async throws {
        var req = URLRequest(url: baseURL.appending(path: "rest/v1/rpc/submit_feedback"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "apikey")
        if key.hasPrefix("eyJ") { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "p_story_id": storyId.uuidString, "p_device_id": DeviceID.value.uuidString, "p_vote": vote])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "Feedback", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: String(data: data.prefix(200), encoding: .utf8) ?? "?"])
        }
    }

    struct ChatTurn: Codable { let role: String; let text: String }
    struct AskResult: Decodable {
        let answer: String?
        let audioB64: String?
        let error: String?
        let playStoryId: UUID?
        enum CodingKeys: String, CodingKey { case answer, audioB64 = "audio_b64", error, playStoryId = "play_story_id" }
    }

    /// Rückfrage im Sprachchat. Antwort als Text und (wenn möglich) als MP3.
    func ask(question: String, storyId: UUID?, lat: Double?, lon: Double?, course: Double? = nil, speedKmh: Double? = nil,
             more: Bool = false, heardIds: [UUID] = [], history: [ChatTurn]) async throws -> (text: String, audio: Data?, playStoryId: UUID?) {
        var req = URLRequest(url: baseURL.appending(path: "functions/v1/ask"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "apikey")
        req.setValue(pipelineToken, forHTTPHeaderField: "x-pipeline-token")
        var body: [String: Any] = ["question": question,
                                   "history": history.map { ["role": $0.role, "text": $0.text] }]
        if let storyId { body["story_id"] = storyId.uuidString }
        if let lat, let lon { body["lat"] = lat; body["lon"] = lon }
        if let course { body["course"] = course }
        if let speedKmh { body["speed_kmh"] = speedKmh }
        if more { body["more"] = true }
        if !heardIds.isEmpty { body["heard_ids"] = heardIds.prefix(500).map(\.uuidString) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 60
        let (data, resp) = try await URLSession.shared.data(for: req)
        let r = try? JSONDecoder().decode(AskResult.self, from: data)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), let text = r?.answer else {
            throw NSError(domain: "Chat", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: r?.error ?? String(data: data.prefix(200), encoding: .utf8) ?? "?"])
        }
        return (text, r?.audioB64.flatMap { Data(base64Encoded: $0) }, r?.playStoryId)
    }

    struct StoryDetails: Decodable {
        let body: String
        let sourceUrl: String?
        enum CodingKeys: String, CodingKey { case body, sourceUrl = "source_url" }
    }

    /// Volltext einer Geschichte (zum Mitlesen) und Quelle.
    func storyDetails(id: UUID) async throws -> StoryDetails {
        var c = URLComponents(url: baseURL.appending(path: "rest/v1/stories"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "id", value: "eq.\(id.uuidString)"),
                        URLQueryItem(name: "select", value: "body,source_url")]
        var req = URLRequest(url: c.url!)
        req.setValue(key, forHTTPHeaderField: "apikey")
        if key.hasPrefix("eyJ") { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let d = try JSONDecoder().decode([StoryDetails].self, from: data).first else { throw URLError(.fileDoesNotExist) }
        return d
    }

    /// Qualitätsurteil (1–10) je Geschichte, für die Häufigkeits-Einstellung.
    func storyScores(ids: [UUID]) async throws -> [UUID: Int] {
        struct Row: Decodable { let id: UUID; let quality_score: Int? }
        var out: [UUID: Int] = [:]
        for chunk in stride(from: 0, to: ids.count, by: 80).map({ Array(ids[$0..<min($0 + 80, ids.count)]) }) {
            var c = URLComponents(url: baseURL.appending(path: "rest/v1/stories"), resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "id", value: "in.(\(chunk.map(\.uuidString).joined(separator: ",")))"),
                            URLQueryItem(name: "select", value: "id,quality_score")]
            var req = URLRequest(url: c.url!)
            req.setValue(key, forHTTPHeaderField: "apikey")
            if key.hasPrefix("eyJ") { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            let (data, _) = try await URLSession.shared.data(for: req)
            for r in try JSONDecoder().decode([Row].self, from: data) { if let q = r.quality_score { out[r.id] = q } }
        }
        return out
    }

    /// Straßennetz-Kachel: zuerst aus dem öffentlichen Speicher, sonst von der Edge Function „roads“ (holt und speichert sie).
    func roadTile(_ tile: String) async throws -> Data {
        let url = baseURL.appending(path: "storage/v1/object/public/roads/v1/\(tile).json")
        if let (data, resp) = try? await URLSession.shared.data(from: url),
           (resp as? HTTPURLResponse)?.statusCode == 200 { return data }
        guard !pipelineToken.isEmpty else { throw URLError(.userAuthenticationRequired) }
        var req = URLRequest(url: baseURL.appending(path: "functions/v1/roads"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "apikey")
        req.setValue(pipelineToken, forHTTPHeaderField: "x-pipeline-token")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["tile": tile])
        req.timeoutInterval = 90
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    func publicAudioURL(path: String) -> URL {
        baseURL.appending(path: "storage/v1/object/public/audio/\(path)")
    }
}
