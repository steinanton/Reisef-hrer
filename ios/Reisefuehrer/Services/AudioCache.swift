import Foundation

/// Lädt Audiodateien einmal herunter und hält sie dauerhaft auf dem Gerät.
/// Dateiname = Inhalts-Hash, also nie veraltet.
actor AudioCache {
    private let dir: URL
    private var inFlight: [String: Task<URL, Error>] = [:]

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appending(path: "audio", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var d = dir; try? d.setResourceValues(values)
    }

    func localURL(hash: String) -> URL { dir.appending(path: "\(hash).mp3") }

    func isCached(hash: String) -> Bool { FileManager.default.fileExists(atPath: localURL(hash: hash).path) }

    func file(hash: String, remote: URL) async throws -> URL {
        let dest = localURL(hash: hash)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        if let t = inFlight[hash] { return try await t.value }
        let task = Task<URL, Error> {
            let (tmp, resp) = try await URLSession.shared.download(from: remote)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest
        }
        inFlight[hash] = task
        defer { inFlight[hash] = nil }
        return try await task.value
    }
}
