//
//  SupabaseConfig.swift
//  drepy
//
//  Created by Vasicek on 19/11/2026.
//


import Foundation
import Combine
import UIKit

// MARK: - Supabase config (fill these in)

enum SupabaseConfig {
    /// Supabase dashboard -> Project Settings -> API -> Project URL
    static let url = "https://vmykvrrcdybtihosajri.supabase.co"
    /// Supabase dashboard -> Project Settings -> API -> anon public key
    static let anonKey = "sb_publishable_Jepa6PjKVC242NSgZhuCjA_sEYbZveJ"
    static let bucket = "squat-photos"

    static var isConfigured: Bool {
        !url.contains("YOUR-") && !anonKey.contains("YOUR-")
    }
}

// MARK: - Models

struct SessionResult {
    let reps: Int
    let duration: Double      // seconds, from the end of the countdown to the finish
    let photo: Data?          // JPEG of the deepest squat of the session
}

struct PendingSession: Codable, Identifiable {
    let id: String            // lowercase UUID, also used as the photo file name
    let day: String           // yyyy-MM-dd in the phone's local time
    let createdAt: Date
    let reps: Int
    let durationSec: Double
    let rotated: Bool         // false = daily limit was already used up, servo did not turn
    var photoFile: String?
}

// MARK: - Store

/// Counts today's rotations (max 3 a day) and uploads finished sessions to Supabase.
/// Sessions that cannot be uploaded (no internet) are kept and retried later.
final class SessionStore: ObservableObject {
    static let dailyLimit = 3

    @Published private(set) var rotationDays: [String]

    private var pending: [PendingSession] = []
    private var uploading = false
    private let defaults = UserDefaults.standard
    private let fm = FileManager.default

    init() {
        rotationDays = UserDefaults.standard.stringArray(forKey: "rotationDays") ?? []
        loadPending()
        flush()
    }

    // MARK: Daily limit

    var todayCount: Int {
        let today = Self.dayString(Date())
        return rotationDays.filter { $0 == today }.count
    }

    var canRotateToday: Bool { todayCount < Self.dailyLimit }

    func recordRotation() {
        rotationDays.append(Self.dayString(Date()))
        rotationDays = Array(rotationDays.suffix(30))
        defaults.set(rotationDays, forKey: "rotationDays")
    }

    // MARK: Saving

    func save(_ result: SessionResult, rotated: Bool) {
        let id = UUID().uuidString.lowercased()
        var file: String?
        if let photo = result.photo {
            try? fm.createDirectory(at: photoDir, withIntermediateDirectories: true)
            let name = "\(id).jpg"
            if (try? photo.write(to: photoDir.appendingPathComponent(name))) != nil {
                file = name
            }
        }
        pending.append(PendingSession(id: id,
                                      day: Self.dayString(Date()),
                                      createdAt: Date(),
                                      reps: result.reps,
                                      durationSec: (result.duration * 10).rounded() / 10,
                                      rotated: rotated,
                                      photoFile: file))
        savePending()
        flush()
    }

    /// Tries to upload everything that is waiting. Safe to call any time.
    func flush() {
        guard !uploading, SupabaseConfig.isConfigured, !pending.isEmpty else { return }
        uploading = true
        let snapshot = pending
        Task { [weak self] in
            for item in snapshot {
                guard let self else { return }
                do {
                    try await self.upload(item)
                    await MainActor.run { self.markUploaded(item) }
                } catch {
                    break   // offline or server problem: keep it, try again next time
                }
            }
            await MainActor.run { self?.uploading = false }
        }
    }

    // MARK: Upload

    private func upload(_ s: PendingSession) async throws {
        var photoURL: String?

        if let file = s.photoFile,
           let data = try? Data(contentsOf: photoDir.appendingPathComponent(file)) {
            let path = "\(s.id).jpg"
            var req = request("/storage/v1/object/\(SupabaseConfig.bucket)/\(path)")
            req.httpMethod = "POST"
            req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
            req.httpBody = data
            try await send(req)
            photoURL = "\(SupabaseConfig.url)/storage/v1/object/public/\(SupabaseConfig.bucket)/\(path)"
        }

        let body: [String: Any] = [
            "id": s.id,
            "day": s.day,
            "created_at": ISO8601DateFormatter().string(from: s.createdAt),
            "reps": s.reps,
            "duration_sec": s.durationSec,
            "rotated": s.rotated,
            "photo_url": photoURL.map { $0 as Any } ?? NSNull()
        ]
        var req = request("/rest/v1/sessions")
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("return=minimal", forHTTPHeaderField: "Prefer")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        try await send(req)
    }

    private func request(_ path: String) -> URLRequest {
        var req = URLRequest(url: URL(string: SupabaseConfig.url + path)!)
        req.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(SupabaseConfig.anonKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 30
        return req
    }

    private func send(_ req: URLRequest) async throws {
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if (200..<300).contains(http.statusCode) || http.statusCode == 409 { return }
        // storage reports an already-uploaded file as 400 "Duplicate" -> treat as done
        if http.statusCode == 400, String(data: data, encoding: .utf8)?.contains("Duplicate") == true { return }
        throw URLError(.badServerResponse)
    }

    private func markUploaded(_ s: PendingSession) {
        pending.removeAll { $0.id == s.id }
        if let f = s.photoFile { try? fm.removeItem(at: photoDir.appendingPathComponent(f)) }
        savePending()
    }

    // MARK: Persistence

    private var docs: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private var photoDir: URL { docs.appendingPathComponent("pending_photos") }
    private var pendingFile: URL { docs.appendingPathComponent("pending_sessions.json") }

    private func loadPending() {
        guard let data = try? Data(contentsOf: pendingFile) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        pending = (try? dec.decode([PendingSession].self, from: data)) ?? []
    }

    private func savePending() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(pending) {
            try? data.write(to: pendingFile)
        }
    }

    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar.current
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
