import Foundation
import Combine

@MainActor
final class WorkoutCloud: ObservableObject {
    private struct Credentials: Decodable {
        struct User: Decodable { let id: UUID }
        let access_token: String
        let user: User
    }

    private struct Workout: Encodable {
        let id: String
        let owner_id: String
        let reps: Int
        let duration_sec: Double
        let photo_path: String?
    }

    private struct Upload {
        let workout: Workout
        let photo: Data?
    }

    private enum CloudError: Error { case unauthorized, failed }
    private static let url = "https://vmykvrrcdybtihosajri.supabase.co"
    private static let key = "sb_publishable_Jepa6PjKVC242NSgZhuCjA_sEYbZveJ"
    private static let bucket = "drepy-private-workouts"

    private var credentials: Credentials?
    private var draft: Upload?
    @Published private(set) var ownerID: UUID?
    @Published private(set) var hasWorkout = false
    @Published private(set) var busy = false
    @Published private(set) var status = ""

    func connect(email: String, password: String) async {
        guard !busy, ownerID == nil else { return }
        busy = true
        defer { busy = false }
        do {
            var request = makeRequest("/auth/v1/token?grant_type=password", method: "POST")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["email": email, "password": password])
            let credentials = try JSONDecoder().decode(Credentials.self, from: await send(request))
            self.credentials = credentials
            ownerID = credentials.user.id
            status = "Database connected."
        } catch {
            status = "Couldn’t connect. Check your email, password, and internet connection."
        }
    }

    func disconnect() {
        guard !busy else { return }
        clearConnection()
        status = "Database disconnected."
    }

    func prepare(_ result: SessionResult, for owner: UUID) {
        guard ownerID == owner else { return }
        let id = UUID().uuidString.lowercased()
        let user = owner.uuidString.lowercased()
        let path = result.photo.map { _ in "\(user)/\(id).jpg" }
        draft = Upload(workout: Workout(id: id, owner_id: user, reps: result.reps,
                                        duration_sec: result.duration, photo_path: path),
                       photo: result.photo)
        hasWorkout = true
        status = path == nil ? "Workout stats ready. No squat photo was captured."
                             : "Workout stats and photo ready to upload."
    }

    func discard() {
        guard !busy else { return }
        draft = nil
        hasWorkout = false
        status = "Pending workout discarded."
    }

    func upload() async {
        guard !busy, let draft, let credentials else { return }
        busy = true
        defer { busy = false }
        do {
            if let path = draft.workout.photo_path, let photo = draft.photo {
                var request = makeRequest("/storage/v1/object/\(Self.bucket)/\(path)",
                                          method: "POST", token: credentials.access_token)
                request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
                request.setValue("true", forHTTPHeaderField: "x-upsert")
                request.httpBody = photo
                _ = try await send(request)
            }
            var request = makeRequest("/rest/v1/drepy_workouts?on_conflict=id",
                                      method: "POST", token: credentials.access_token)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("resolution=merge-duplicates,return=minimal", forHTTPHeaderField: "Prefer")
            request.httpBody = try JSONEncoder().encode(draft.workout)
            _ = try await send(request)
            self.draft = nil
            hasWorkout = false
            status = "Workout uploaded."
        } catch CloudError.unauthorized {
            clearConnection()
            status = "Database session expired. Reconnect before your next workout."
        } catch {
            status = "Upload failed. Check your connection and database setup, then retry."
        }
    }

    private func clearConnection() {
        credentials = nil
        ownerID = nil
        draft = nil
        hasWorkout = false
    }

    private func makeRequest(_ path: String, method: String, token: String? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: Self.url + path)!, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue(Self.key, forHTTPHeaderField: "apikey")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CloudError.failed }
        if http.statusCode == 401 { throw CloudError.unauthorized }
        guard (200..<300).contains(http.statusCode) else { throw CloudError.failed }
        return data
    }
}
