import Foundation

enum MetadataNotificationAdapter {
    static func observe(
        name: Notification.Name,
        object: Any?,
        queue: OperationQueue?,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: name,
            object: object,
            queue: queue,
            using: block
        )
    }

    static func remove(_ token: NSObjectProtocol) {
        NotificationCenter.default.removeObserver(token)
    }
}
