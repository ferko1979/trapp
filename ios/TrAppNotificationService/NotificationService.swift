import UserNotifications

/// Notification Service Extension: attaches the picture of a news / promo push to the
/// notification (lock screen, Notification Center and Apple Watch mirroring).
/// FCM puts the APNs image into `fcm_options.image` (news push: `apns.fcm_options.image` +
/// `mutable-content: 1`, see backend/functions/src/newsBroadcasts.ts); the data payload also
/// carries `imageUrl`, used as fallback. No Firebase dependency: a plain download keeps the
/// extension small and inside its ~24 MB memory limit.
final class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttempt: UNMutableNotificationContent?
    private var task: URLSessionDownloadTask?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        let content = request.content.mutableCopy() as? UNMutableNotificationContent
        bestAttempt = content
        guard let content else {
            contentHandler(request.content)
            return
        }
        // M4: capture pushes get the app's "trap_event" category (registered by PushService with a
        // neutral hiddenPreviewsBodyPlaceholder), so a locked screen never shows who caught whom.
        if Self.privateTypes.contains(content.userInfo["type"] as? String ?? "") {
            content.categoryIdentifier = Self.trapCategory
        }
        guard let url = Self.imageURL(content.userInfo) else {
            contentHandler(content)
            return
        }
        task = URLSession.shared.downloadTask(with: url) { [weak self] tmp, response, _ in
            guard let self else { return }
            if let tmp, let attachment = Self.attachment(from: tmp, url: url, mime: response?.mimeType) {
                content.attachments = [attachment]
            }
            self.finish()
        }
        task?.resume()
    }

    /// Called just before the system kills the extension (~30 s): show the text without image.
    override func serviceExtensionTimeWillExpire() {
        task?.cancel()
        finish()
    }

    private func finish() {
        guard let handler = contentHandler, let content = bestAttempt else { return }
        contentHandler = nil
        handler(content)
    }

    /// Same identifier as PushService.trapCategory (the extension cannot import the app target).
    static let trapCategory = "trap_event"
    static let privateTypes: Set<String> = ["trap_captured", "trap_captured_you"]

    static func imageURL(_ info: [AnyHashable: Any]) -> URL? {
        let fcm = (info["fcm_options"] as? [String: Any])?["image"] as? String
        let raw = [fcm, info["imageUrl"] as? String]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let raw, let url = URL(string: raw), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    /// UNNotificationAttachment needs a file with a proper extension, so the downloaded temp
    /// file is moved next to it under a name that keeps the image type.
    private static func attachment(from tmp: URL, url: URL, mime: String?) -> UNNotificationAttachment? {
        let ext: String
        switch mime?.lowercased() {
        case "image/png": ext = "png"
        case "image/gif": ext = "gif"
        case "image/webp": ext = "webp"
        case "image/heic": ext = "heic"
        case "image/jpeg", "image/jpg": ext = "jpg"
        default:
            let e = url.pathExtension.lowercased()
            ext = ["png", "gif", "jpg", "jpeg", "webp", "heic"].contains(e) ? e : "jpg"
        }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        do {
            try FileManager.default.moveItem(at: tmp, to: dest)
            return try UNNotificationAttachment(identifier: "image", url: dest, options: nil)
        } catch {
            return nil
        }
    }
}
