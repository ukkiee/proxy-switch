import Foundation
import SystemConfiguration

/// Runs `action` once per burst: the first signal starts a wait of `settle`,
/// signals during the wait join it, and one after the action starts a new wait.
actor ChangeCoalescer {
    private let settle: Duration
    private let clock: any ControlClock
    private let action: @Sendable () async -> Void
    private var waiting = false

    init(settle: Duration, clock: any ControlClock, action: @escaping @Sendable () async -> Void) {
        self.settle = settle
        self.clock = clock
        self.action = action
    }

    func signal() {
        guard !waiting else { return }
        waiting = true
        let clock = clock
        let settle = settle
        Task {
            try? await clock.sleep(for: settle)
            await self.fire()
        }
    }

    private func fire() async {
        waiting = false
        await action()
    }
}

/// SystemConfiguration's change notices for the keys that move when a
/// service appears or goes, traffic takes another interface (a VPN coming
/// up, Wi-Fi to Ethernet), or a service's proxy settings are changed, by
/// another program or in System Settings. Reads only.
public struct SystemConfigurationNetworkMonitor: NetworkChangeMonitor {
    /// The primary interface, the service order, and any service's setup, state or proxy settings.
    static let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6", "Setup:/Network/Global/IPv4"]
    static let patterns = ["Setup:/Network/Service/[^/]+", "Setup:/Network/Service/[^/]+/Proxies", "State:/Network/Service/[^/]+/IPv4", "State:/Network/Service/[^/]+/IPv6"]

    public init() {}

    public func watch(onChange: @escaping @Sendable () -> Void) -> any NetworkWatch {
        DynamicStoreWatch(onChange: onChange)
    }
}

final class DynamicStoreWatch: NetworkWatch, @unchecked Sendable {
    // The store is created, given its queue and released only under `lock`.
    private let lock = NSLock()
    private var store: SCDynamicStore?
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "proxy-switch.network-watch")

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            Unmanaged<DynamicStoreWatch>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        guard let created = SCDynamicStoreCreate(nil, "Proxy Switch" as CFString, callback, &context) else { return }
        SCDynamicStoreSetNotificationKeys(created, SystemConfigurationNetworkMonitor.keys as CFArray,
                                          SystemConfigurationNetworkMonitor.patterns as CFArray)
        SCDynamicStoreSetDispatchQueue(created, queue)
        lock.withLock { store = created }
    }

    /// Must run before this object goes: the store's context points at it unretained.
    func cancel() {
        lock.withLock {
            if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
            store = nil
        }
        // A callback already on the queue finishes before this returns.
        queue.sync {}
    }

    deinit {
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
    }
}
