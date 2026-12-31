import AppKit
import notify

// Hides macOS 27.3's "System & App Protection Override" indicator: the Live Activity shown when an
// app reads the screen or controls other apps, and the menu bar icon macOS shows in its place.
//
// How to do it (which settings to change, and that MenuBarAgent only obeys an allowed → not allowed
// change made after it creates the icon) was worked out by Disbar, https://github.com/stuible/disbar,
// and some of this file is adapted from it:
//   MIT License. Copyright (c) 2026 Josh Stuible. Full text in LICENSE-Disbar.
//
// Unlike Disbar there's no log stream and no timer, so nothing runs until macOS changes something:
//  • AXVisualSupportAgent, which draws the indicator, saves the apps using Protection Override in
//    `DisplayInUseState` and deletes it when it takes the icon away (at screen lock, for example).
//  • It un-hides its own menu bar item each time it adds the icon. Keeping that item marked hidden
//    makes every new icon a settings change, which arrives a few milliseconds after it's added.
//    macOS deletes the mark whenever it takes the icon away, without a notification, so it's checked
//    each time `DisplayInUseState` is saved.
// Both are watched with key-value observing. While the indicator is set to Show, not even that runs.
//
// It never touches macOS's record of which apps used Protection Override, or their permissions.

final class ProtectionIndicator: NSObject {
    static let shared = ProtectionIndicator()

    enum Mode: String, CaseIterable {
        case show, icon, hide

        var title: String {
            switch self {
            case .show: return "Show"
            case .icon: return "Menu Bar Icon Only"
            case .hide: return "Hide"
            }
        }
    }

    struct App: Equatable { let id: String, name: String }

    /// The indicator arrived in macOS 27.3.
    static let isSupported = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))

    // MARK: Settings

    private static let store = UserDefaults.standard

    private(set) static var mode: Mode {
        get { Mode(rawValue: store.string(forKey: "indicatorMode") ?? "") ?? .show }
        set { store.set(newValue.rawValue, forKey: "indicatorMode") }
    }
    /// Trusted apps never show an indicator; others show the Live Activity (Hide) or the icon (Icon Only).
    private(set) static var trustedOnly: Bool {
        get { store.bool(forKey: "indicatorTrustedOnly") }
        set { store.set(newValue, forKey: "indicatorTrustedOnly") }
    }
    private(set) static var trusted: Set<String> {
        get { Set(store.stringArray(forKey: "indicatorTrusted") ?? []) }
        set { store.set(newValue.sorted(), forKey: "indicatorTrusted") }
    }
    /// Apps that have used Protection Override, most recent first.
    private(set) static var seenApps: [App] {
        get {
            (store.array(forKey: "indicatorSeen") as? [[String]] ?? []).compactMap {
                $0.count == 2 ? App(id: $0[0], name: $0[1]) : nil
            }
        }
        set { store.set(newValue.map { [$0.id, $0.name] }, forKey: "indicatorSeen") }
    }
    /// Apps whose Live Activity this app hid, so Show brings back only those.
    private static var hiddenHere: Set<String> {
        get { Set(store.stringArray(forKey: "indicatorHiddenHere") ?? []) }
        set { store.set(newValue.sorted(), forKey: "indicatorHiddenHere") }
    }
    /// macOS refused a change, so access needs to be allowed (again).
    private(set) static var needsAccess: Bool {
        get { store.bool(forKey: "indicatorNeedsAccess") }
        set { if newValue != needsAccess { store.set(newValue, forKey: "indicatorNeedsAccess") } }
    }

    private static func hidesLiveActivity(_ id: String) -> Bool {
        switch mode {
        case .show: return false
        case .icon: return true
        case .hide: return !trustedOnly || trusted.contains(id)
        }
    }

    /// Whether the icon is ever hidden with these settings.
    private static var managesIcon: Bool { mode == .hide || (mode == .icon && trustedOnly) }

    private static func hidesIcon(for ids: Set<String>?) -> Bool {
        guard managesIcon else { return false }
        guard trustedOnly else { return true }
        guard let ids, !ids.isEmpty else { return false }   // not known yet: show it
        return ids.isSubset(of: trusted)
    }

    // MARK: Watching (settings are read and written on `queue`, one change at a time)

    private let queue = DispatchQueue(label: "io.github.tobyadams87.calendarclock.indicator", qos: .userInitiated)
    private var usage: UserDefaults?         // where macOS saves who's using Protection Override
    private var agent: UserDefaults?         // the settings of the agent that draws the indicator
    private var activity: NSObjectProtocol?
    private var iconIsUp = false             // only on `queue`
    private var lastIDs: Set<String>??       // only on `queue`

    /// Called at launch and after each change of settings. Does nothing while the indicator is shown.
    func start() {
        guard Self.isSupported, Self.mode != .show else { return }
        let starting = usage == nil
        if starting {
            Access.restoreBookmarks()
            // Without this, App Nap can delay the notifications by longer than the icon takes to draw.
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Hiding the Protection Override indicator")
            usage = UserDefaults(suiteName: LiveActivityList.domain)
            agent = UserDefaults(suiteName: IconEntry.agentID)
            usage?.addObserver(self, forKeyPath: Self.usageKey, options: [], context: nil)
            agent?.addObserver(self, forKeyPath: IconEntry.shownKey, options: [], context: nil)
        }
        queue.async { [self] in
            if starting { iconIsUp = currentApps() != nil }   // the icon may already be showing
            if Self.managesIcon { IconEntry.setMarkedHidden(true) }
            lastIDs = nil
            usageChanged(starting: starting)
        }
    }

    /// Back to macOS's own behaviour.
    private func stopAndRestore() {
        if usage != nil {
            usage?.removeObserver(self, forKeyPath: Self.usageKey)
            agent?.removeObserver(self, forKeyPath: IconEntry.shownKey)
            usage = nil
            agent = nil
        }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        queue.async {
            LiveActivityList.update(hide: [], show: Self.hiddenHere)
            if IconEntry.isAllowed == false { IconEntry.setAllowed(true) }   // brings back a hidden icon
            IconEntry.setMarkedHidden(false)
            // Starting afresh leaves nothing of this in memory.
            DispatchQueue.main.async { Self.relaunch() }
        }
    }

    private static let usageKey = "DisplayInUseState"

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        if keyPath == Self.usageKey {
            queue.async { [self] in usageChanged() }
        } else if keyPath == IconEntry.shownKey, (object as? UserDefaults)?.bool(forKey: IconEntry.shownKey) == true {
            let addedAt = Date()
            queue.async { [self] in iconAdded(at: addedAt) }
        }
    }

    /// The apps using Protection Override now or since the screen was last locked; nil if there are none,
    /// in which case macOS has taken the icon away.
    private func currentApps() -> [App]? {
        guard let data = UserDefaults(suiteName: LiveActivityList.domain)?.data(forKey: Self.usageKey) else { return nil }
        return Self.apps(in: data)
    }

    static func apps(in data: Data) -> [App] {
        guard let state = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return [] }
        let clients = (state["clients"] as? [[String: Any]] ?? []).compactMap { $0["client"] as? [String: Any] }
        let sources = (state["usage"] as? [[String: Any]] ?? []).compactMap { $0["source"] as? [String: Any] }
        var apps: [App] = []
        for entry in clients + sources {
            guard var id = entry["identityKey"] as? String else { continue }
            for prefix in ["bundle:", "path:"] where id.hasPrefix(prefix) { id.removeFirst(prefix.count) }
            if apps.contains(where: { $0.id == id }) { continue }
            apps.append(App(id: id, name: entry["displayName"] as? String ?? id))
        }
        return apps
    }

    /// macOS saves this every few seconds while an app is using Protection Override: only act when the
    /// apps themselves change.
    private func usageChanged(starting: Bool = false) {
        guard Self.mode != .show else { return }
        let apps = currentApps()
        let ids = apps.map { Set($0.map(\.id)) }
        // The icon went away while apps were still using Protection Override: macOS swaps it for a Live
        // Activity when another app starts. It comes back once that's hidden, so get ready first.
        let iconWentAway = ids != nil && Self.managesIcon && !IconEntry.isMarked
        if iconWentAway {
            iconIsUp = false
            getReadyForNextIcon()
            queue.asyncAfter(deadline: .now() + 2) { [self] in iconMayBeBack() }
        }
        if let lastIDs, lastIDs == ids { return }
        lastIDs = .some(ids)

        if let apps, !apps.isEmpty {
            let seen = Self.seenApps
            let updated = apps + seen.filter { old in !apps.contains { $0.id == old.id } }
            if updated != seen { Self.seenApps = updated }
        }
        syncLiveActivities()

        guard Self.managesIcon else {
            if IconEntry.isAllowed == false { IconEntry.setAllowed(true) }
            return
        }
        if ids == nil {
            // Allowing the entry before the old icon has quite gone would bring it back.
            queue.asyncAfter(deadline: .now() + 0.5) { [self] in
                guard Self.managesIcon, currentApps() == nil else { return }
                iconIsUp = false
                getReadyForNextIcon()
            }
        } else if iconIsUp {
            // Already on screen: at launch, or because the apps using it changed.
            let allowed = IconEntry.isAllowed
            if !Self.hidesIcon(for: ids) {
                if allowed == false { IconEntry.setAllowed(true) }
            } else if starting || allowed == nil {
                flip()
            } else if allowed == true {
                IconEntry.setAllowed(false)
            }
        }
    }

    private func syncLiveActivities() {
        let want = Set(Self.seenApps.map(\.id).filter(Self.hidesLiveActivity))
        LiveActivityList.update(hide: want, show: Self.hiddenHere.subtracting(want))
    }

    /// There's no icon. The next one is only hidden by a change made after it's created, so until then
    /// its entry stays allowed.
    private func getReadyForNextIcon() {
        IconEntry.setAllowed(true)
        IconEntry.setMarkedHidden(true)
    }

    /// The icon can also come back before the mark does, if the Live Activity ended by itself. Nothing
    /// reports that, but its entry has been allowed for long enough by now for this change to hide it.
    private func iconMayBeBack() {
        guard Self.managesIcon, !iconIsUp, let apps = currentApps() else { return }
        iconIsUp = true
        if Self.hidesIcon(for: Set(apps.map(\.id))) { IconEntry.setAllowed(false) }
    }

    /// The agent has just added its icon. MenuBarAgent creates the item within about 25 ms and takes
    /// about a quarter of a second to draw it.
    private func iconAdded(at addedAt: Date) {
        guard Self.managesIcon else { return }
        iconIsUp = true
        let ids = currentApps().map { Set($0.map(\.id)) }
        if Self.hidesIcon(for: ids) {
            if IconEntry.isAllowed == false {
                flip()   // came back without going away first
            } else {
                Thread.sleep(until: addedAt.addingTimeInterval(0.1))
                IconEntry.setAllowed(false)
            }
        } else if IconEntry.isAllowed == false {
            IconEntry.setAllowed(true)
        }
        // So the agent adding it again is noticed too.
        queue.asyncAfter(deadline: .now() + 1) { if Self.managesIcon { IconEntry.setMarkedHidden(true) } }
    }

    /// Hides an icon that's already showing. It can miss a quicker change.
    private func flip() {
        IconEntry.setAllowed(true)
        Thread.sleep(forTimeInterval: 1.5)
        IconEntry.setAllowed(false)
    }

    // MARK: Choosing (main thread)

    static func choose(_ newMode: Mode) {
        guard newMode != mode else { return }
        change(turningOn: mode == .show) { mode = newMode }
    }

    static func chooseTrustedOnly(_ on: Bool) {
        guard on != trustedOnly else { return }
        change(turningOn: false) { trustedOnly = on }
    }

    static func toggleTrust(_ id: String) {
        var ids = trusted
        if ids.remove(id) == nil { ids.insert(id) }
        change(turningOn: false) { trusted = ids }
    }

    static func allowAccessAgain() { change(turningOn: false) {} }

    private static func change(turningOn: Bool, _ apply: () -> Void) {
        let old = (mode, trustedOnly, trusted)
        if turningOn, !confirmTurningOn() { return }
        apply()
        guard mode != .show else { shared.stopAndRestore(); return }

        let missing = Access.missing(menuBar: managesIcon)
        if !missing.isEmpty, !missing.allSatisfy({ $0.request() }) || !Access.missing(menuBar: managesIcon).isEmpty {
            (mode, trustedOnly, trusted) = old
            let alert = NSAlert()
            alert.messageText = "The indicator wasn’t changed"
            alert.informativeText = "Calendar Clock needs access to macOS’s settings files to change it. Choose the option again to retry."
            alert.runModal()
            return
        }
        needsAccess = false
        // Alerts and Open panels load frameworks that never unload: start afresh without them.
        if turningOn || !missing.isEmpty { relaunch() } else { shared.start() }
    }

    private static func confirmTurningOn() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Hide the Protection Override indicator?"
        alert.informativeText = """
            macOS shows this indicator when an app reads your screen or controls other apps, including AI \
            tools such as Claude. With it hidden, you won’t be told when that happens. You can still check \
            which apps have permission in System Settings › Privacy & Security.

            If macOS asks, allow Calendar Clock to use its settings files. Nothing else is changed, and \
            choosing Show puts everything back.
            """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func relaunch() {
        store.synchronize()
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done; open \"$1\"",
                           String(getpid()), Bundle.main.bundlePath]
        do { try shell.run() } catch { shared.start(); return }
        NSApp.terminate(nil)
    }

    // MARK: macOS's settings

    /// The apps whose Live Activity macOS hides.
    private enum LiveActivityList {
        static let domain = "com.apple.universalaccess"
        private static let key = "APIUsageLiveActivityHiddenClients"

        /// nil if it can't be read or isn't a list of apps, so it's never overwritten blindly.
        private static func read() -> [String]? {
            CFPreferencesAppSynchronize(domain as CFString)
            guard let value = CFPreferencesCopyAppValue(key as CFString, domain as CFString) else { return [] }
            return value as? [String]
        }

        /// Written by `defaults`, not this process: macOS can refuse the change, and this process's own
        /// copy of the settings would then still show it as saved.
        static func update(hide: Set<String>, show: Set<String>) {
            guard let before = read() else { return }
            let adding = hide.subtracting(before).sorted()
            guard !adding.isEmpty || before.contains(where: show.contains) else {
                hiddenHere = hiddenHere.subtracting(show)
                return
            }
            let list = before.filter { !show.contains($0) } + adding
            _ = run("/usr/bin/defaults", ["write", domain, key, "-array"] + list)
            // The agent re-reads the list when it hears this.
            notify_post("com.apple.accessibility.api-usage.live-activity-hidden-clients.changed")
            guard let after = read(), Set(after) == Set(list) else {
                NSLog("CalendarClock: macOS didn't save the Live Activity change")
                needsAccess = true
                return
            }
            hiddenHere = hiddenHere.subtracting(show).union(adding)
        }

        /// Anyone can read these settings, but only a test change shows whether they can be saved.
        static var isWritable: Bool {
            let probe = "CalendarClockAccessCheck"
            guard run("/usr/bin/defaults", ["write", domain, probe, "-bool", "true"]) != nil else { return false }
            _ = run("/usr/bin/defaults", ["delete", domain, probe])
            return true
        }
    }

    /// The icon's entry in Control Center's list of menu bar items, and the agent's own mark on it.
    private enum IconEntry {
        static let agentID = "com.apple.accessibility.AXVisualSupportAgent"
        static let shownKey = "NSStatusItem VisibleCC Item-0"
        private static let listKey = "trackedApplications" as CFString
        private static let domain = Access.menuBar.url
            .appendingPathComponent("group.com.apple.controlcenter").path as CFString

        /// Alternating app and settings, for every app in the menu bar. nil if it can't be read or isn't
        /// in the format expected, so other apps' settings are never lost.
        private static func read() -> [Any]? {
            guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
                  let data = CFPreferencesCopyValue(listKey, domain, kCFPreferencesCurrentUser,
                                                    kCFPreferencesAnyHost) as? Data,
                  let list = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [Any],
                  list.count.isMultiple(of: 2) else { return nil }
            return list
        }

        private static func positions(in list: [Any]) -> [Int] {
            stride(from: 0, to: list.count, by: 2).filter {
                ((list[$0] as? [String: Any])?["bundle"] as? [String: Any])?["_0"] as? String == agentID
            }
        }

        /// nil if there's no entry (which means allowed) or it can't be read.
        static var isAllowed: Bool? {
            guard let list = read(), let first = positions(in: list).first else { return nil }
            return (list[first + 1] as? [String: Any])?["isAllowed"] as? Bool
        }

        /// Changes only this entry's `isAllowed`, adding the entry if there isn't one.
        static func setAllowed(_ allowed: Bool) {
            guard let list = read(), let updated = setting(allowed, in: list),
                  let data = try? PropertyListSerialization.data(fromPropertyList: updated, format: .binary, options: 0)
            else { needsAccess = true; return }
            CFPreferencesSetValue(listKey, data as CFData, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            if !CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) {
                NSLog("CalendarClock: macOS didn't save the menu bar icon change")
                needsAccess = true
            }
        }

        static func setting(_ allowed: Bool, in list: [Any]) -> [Any]? {
            var list = list
            let found = positions(in: list)
            for i in found {
                guard var settings = list[i + 1] as? [String: Any] else { return nil }
                settings["isAllowed"] = allowed
                list[i + 1] = settings
            }
            if found.isEmpty {
                let app = ["bundle": ["_0": agentID]]
                list += [app, ["isAllowed": allowed, "location": app, "menuItemLocations": [app]] as [String: Any]]
            }
            return list
        }

        /// Whether the agent's settings mention the item at all: macOS deletes this when it removes the icon.
        static var isMarked: Bool {
            CFPreferencesSynchronize(agentID as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            return CFPreferencesCopyValue(shownKey as CFString, agentID as CFString,
                                          kCFPreferencesCurrentUser, kCFPreferencesAnyHost) != nil
        }

        /// Marks the item hidden in the agent's own settings (it shows the icon regardless, and un-marks
        /// it), or removes the mark.
        static func setMarkedHidden(_ hidden: Bool) {
            CFPreferencesSetValue(shownKey as CFString, hidden ? kCFBooleanFalse : nil, agentID as CFString,
                                  kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesSynchronize(agentID as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
    }

    /// Runs a command and returns its output, or nil if it failed.
    private static func run(_ path: String, _ arguments: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? output : nil
    }

    // MARK: Access

    /// The two protected places. Choosing one in an Open panel gives the app access to just that place,
    /// which macOS remembers, so Full Disk Access isn't needed.
    private enum Access: String {
        case menuBar, liveActivity

        var url: URL {
            let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
            switch self {
            case .menuBar:
                return library.appendingPathComponent(
                    "Group Containers/group.com.apple.controlcenter/Library/Preferences", isDirectory: true)
            case .liveActivity:
                return library.appendingPathComponent("Preferences/com.apple.universalaccess.plist")
            }
        }

        private var isAllowed: Bool {
            switch self {
            case .menuBar: return (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil
            case .liveActivity: return LiveActivityList.isWritable
            }
        }

        static func missing(menuBar: Bool) -> [Access] {
            ([.liveActivity] + (menuBar ? [.menuBar] : [])).filter { !$0.isAllowed }
        }

        private var bookmarkKey: String { "indicatorAccess.\(rawValue)" }

        /// Asks for this place; true if it was chosen.
        func request() -> Bool {
            NSApp.activate(ignoringOtherApps: true)
            let target = url.standardizedFileURL
            let only = OnlyThis(path: target.path)
            let panel = NSOpenPanel()
            panel.delegate = only
            panel.canChooseFiles = self == .liveActivity
            panel.canChooseDirectories = self == .menuBar
            panel.showsHiddenFiles = true
            panel.directoryURL = target
            panel.prompt = "Allow"
            panel.message = self == .menuBar
                ? "Click Allow to choose this “Preferences” folder. Calendar Clock changes only the indicator’s entry in the menu bar list."
                : "Select “com.apple.universalaccess.plist”, then click Allow. Calendar Clock changes only the list of hidden Live Activities."
            guard panel.runModal() == .OK, let picked = panel.url?.standardizedFileURL,
                  picked.path == target.path else { return false }
            if let bookmark = try? picked.bookmarkData(options: .withSecurityScope) {
                ProtectionIndicator.store.set(bookmark, forKey: bookmarkKey)
            }
            _ = picked.startAccessingSecurityScopedResource()
            return true
        }

        /// macOS remembers the access itself; this is a fallback.
        static func restoreBookmarks() {
            for place in [Access.menuBar, .liveActivity] {
                var stale = false
                guard let data = ProtectionIndicator.store.data(forKey: place.bookmarkKey),
                      let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                         bookmarkDataIsStale: &stale) else { continue }
                _ = url.startAccessingSecurityScopedResource()
            }
        }
    }

    /// Greys out everything in an Open panel except one file or folder.
    private final class OnlyThis: NSObject, NSOpenSavePanelDelegate {
        private let path: String
        init(path: String) { self.path = path }
        func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
            let candidate = url.standardizedFileURL.path
            return candidate == path
        }
    }
}
