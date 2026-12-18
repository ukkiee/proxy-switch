import Darwin
import Foundation
import ProxySwitchApplication
import ProxySwitchPresentation
import ServiceManagement
import UserNotifications

/// PATH folders as the installer sees them.
public struct LocalLinkFileSystem: LinkFileSystem {
    public init() {}

    public func isWritableDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue && access(path, W_OK) == 0
    }

    public func isExecutableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue && access(path, X_OK) == 0
    }

    public func text(ofFile path: String) -> String? {
        try? String(contentsOfFile: path, encoding: .utf8)
    }

    public func fileNames(inFolder path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    public func entry(at path: String) -> LinkEntry {
        var info = stat()
        guard lstat(path, &info) == 0 else { return errno == ENOENT ? .absent : .other }
        guard info.st_mode & S_IFMT == S_IFLNK else { return .other }
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return .other }
        return .link(to: destination)
    }

    public func createLink(at path: String, to destination: String) -> LinkCreation {
        // symlink(2) refuses an existing name, so nothing is replaced.
        if symlink(destination, path) == 0 { return .created }
        let code = errno
        return code == EEXIST ? .exists : .failed(String(cString: strerror(code)))
    }

    public func removeLink(at path: String) -> Bool {
        guard case .link = entry(at: path) else { return false }
        return unlink(path) == 0
    }

    public func bundleIdentifier(ofBundle bundle: String) -> String? {
        guard let data = FileManager.default.contents(atPath: bundle + "/Contents/Info.plist"),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["CFBundleIdentifier"] as? String
    }
}

public enum UserDatabase {
    /// This user's login shell as the user database records it (what Terminal
    /// starts); nil when it names none.
    public static func loginShell() -> String? {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return nil }
        let path = String(cString: shell)
        return path.isEmpty ? nil : path
    }
}

/// Posts the three notifications, only where the person allowed them.
@MainActor
final class Notifier {
    /// UNUserNotificationCenter needs a bundle; a bare `swift build` binary has none.
    private var available: Bool { Bundle.main.bundleIdentifier != nil }

    func requestPermission() {
        guard available else { return }
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    func post(_ alert: AppAlert) {
        guard available else { return }
        let title = alert.title
        let body = alert.body
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

/// "로그인할 때 열기", off until the person turns it on.
@MainActor
struct LoginItem {
    var isOn: Bool { SMAppService.mainApp.status == .enabled }
    var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            FileHandle.standardError.write(Data("proxy-switch: login item: \(error)\n".utf8))
        }
    }
}
