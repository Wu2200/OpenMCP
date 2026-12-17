import Foundation
import UIKit

/// 将图片与 PDF 二进制数据存储在 `Application Support/OpenMCP/Media/<conversationId>/` 目录，
/// 避免大体积 Base64 内联膨胀会话 JSON。
final class MediaStorageManager {
    static let shared = MediaStorageManager()

    private let cache = NSCache<NSString, NSData>()
    private let fileQueue = DispatchQueue(label: "OpenMCP.MediaStorageManager.io", qos: .utility)

    private init() {
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    private static var mediaRootURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("OpenMCP/Media", isDirectory: true)
    }

    private static func sanitizedScope(_ conversationId: String?) -> String {
        guard let raw = conversationId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return "shared"
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return cleaned.isEmpty ? "shared" : cleaned
    }

    private static func fileExtension(for mimeType: String, fallback: String = "bin") -> String {
        let lower = mimeType.lowercased()
        if lower.contains("png") { return "png" }
        if lower.contains("webp") { return "webp" }
        if lower.contains("gif") { return "gif" }
        if lower.contains("pdf") { return "pdf" }
        if lower.contains("jpeg") || lower.contains("jpg") { return "jpg" }
        return fallback
    }

    private static func resolveURL(for relativeKey: String) -> URL? {
        let normalized = relativeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              !normalized.contains(".."),
              !normalized.hasPrefix("/") else {
            return nil
        }
        return mediaRootURL.appendingPathComponent(normalized, isDirectory: false)
    }

    func saveData(
        _ data: Data,
        mimeType: String,
        conversationId: String?,
        attachmentId: String = UUID().uuidString
    ) -> String? {
        guard !data.isEmpty else { return nil }
        let scope = Self.sanitizedScope(conversationId)
        let ext = Self.fileExtension(for: mimeType)
        let safeId = Self.sanitizedScope(attachmentId)
        let relativeKey = "\(scope)/\(safeId).\(ext)"
        guard let fileURL = Self.resolveURL(for: relativeKey) else { return nil }

        let dirURL = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            cache.setObject(data as NSData, forKey: relativeKey as NSString, cost: data.count)
            return relativeKey
        } catch {
            return nil
        }
    }

    func loadData(for relativeKey: String?) -> Data? {
        guard let relativeKey, !relativeKey.isEmpty else { return nil }
        if let cached = cache.object(forKey: relativeKey as NSString) {
            return cached as Data
        }
        guard let fileURL = Self.resolveURL(for: relativeKey),
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        cache.setObject(data as NSData, forKey: relativeKey as NSString, cost: data.count)
        return data
    }

    func loadBase64(for relativeKey: String?) -> String? {
        loadData(for: relativeKey)?.base64EncodedString()
    }

    func deleteMedia(for relativeKey: String?) {
        guard let relativeKey, !relativeKey.isEmpty else { return }
        cache.removeObject(forKey: relativeKey as NSString)
        guard let fileURL = Self.resolveURL(for: relativeKey) else { return }
        fileQueue.async {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func deleteMediaForConversation(_ conversationId: String) {
        let scope = Self.sanitizedScope(conversationId)
        let dirURL = Self.mediaRootURL.appendingPathComponent(scope, isDirectory: true)
        cache.removeAllObjects()
        fileQueue.async {
            try? FileManager.default.removeItem(at: dirURL)
        }
    }

    @discardableResult
    func externalizeAttachment(_ attachment: inout ChatAttachment, conversationId: String?) -> Bool {
        if let existingKey = attachment.localMediaFileName, !existingKey.isEmpty {
            if attachment.imageDataBase64 != nil {
                attachment.imageDataBase64 = nil
                return true
            }
            return false
        }
        guard let b64 = attachment.imageDataBase64,
              !b64.isEmpty,
              let rawData = Data(base64Encoded: b64) else {
            return false
        }
        guard let savedKey = saveData(
            rawData,
            mimeType: attachment.mimeType,
            conversationId: conversationId ?? attachment.workspaceConversationId,
            attachmentId: attachment.id
        ) else {
            return false
        }
        attachment.localMediaFileName = savedKey
        attachment.imageDataBase64 = nil
        attachment.fileSize = rawData.count
        return true
    }
}
