import Foundation

/// Append-only diagnostic log persisted in UserDefaults so CarPlay scene
/// callbacks can be verified afterwards on the iPhone Settings screen,
/// even if the CarPlay content area renders blank.
enum DiagnosticsLog {
    static let defaultsKey = "carplay_diag_log"
    private static let maxLines = 30
    private static let queue = DispatchQueue(label: "com.local.freecarassistant.diaglog")

    static func log(_ message: String) {
        queue.sync {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss"
            let line = "[\(formatter.string(from: Date()))] \(message)"

            let existing = UserDefaults.standard.string(forKey: defaultsKey) ?? ""
            var lines = existing.isEmpty
                ? []
                : existing.components(separatedBy: "\n")
            lines.append(line)
            if lines.count > maxLines {
                lines = Array(lines.suffix(maxLines))
            }
            UserDefaults.standard.set(
                lines.joined(separator: "\n"),
                forKey: defaultsKey
            )
        }
    }

    static func read() -> String {
        queue.sync {
            UserDefaults.standard.string(forKey: defaultsKey) ?? ""
        }
    }

    static func clear() {
        queue.sync {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
    }
}
