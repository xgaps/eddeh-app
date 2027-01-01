import AppKit
import AVFoundation
import Carbon.HIToolbox
import ImageIO

/// Test hooks for sessions that can't click Eddeh's own windows. Off unless
/// `defaults write app.eddeh.mac EddehDebugHooks -bool true`. Commands arrive
/// as the object string of the distributed notification "app.eddeh.debug",
/// for example "popover menuBar" or "shot /tmp/a.png". Everything still runs
/// through the real code paths (real ⌘-drags and clicks for moves and copies).
@MainActor
enum DebugHooks {
    private static var observer: NSObjectProtocol?

    /// `home under`: the next open is under the menu bar icon, not out of
    /// the notch (StatusItemController.opensInNotch).
    static var underIconOnce = false

    /// With the hooks on, appends a line to ~/Library/Logs/Eddeh-debug.log
    /// (NSLog output isn't readable from a test session).
    static func note(_ line: String) {
        guard UserDefaults.standard.bool(forKey: "EddehDebugHooks") else { return }
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Eddeh-debug.log")
        let text = "\(Date().timeIntervalSince1970) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// `note` from any thread.
    nonisolated static func noteFromAnywhere(_ line: String) {
        Task { @MainActor in note(line) }
    }

    static func install(model: AppModel) {
        guard UserDefaults.standard.bool(forKey: "EddehDebugHooks") else { return }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("app.eddeh.debug"), object: nil, queue: .main
        ) { note in
            guard let command = note.object as? String else { return }
            Task { @MainActor in await run(command, model: model) }
        }
        NSLog("Eddeh: debug hooks on")
    }

    /// "[symbol:<name>|swatch:<r,g,b>|image:<png path>] [words]", for the
    /// hooks that show a confirmation.
    private static func flashParts(_ text: String) -> (message: String, symbol: String, imageURL: URL?, swatch: NSColor?) {
        var words = text.split(separator: " ", maxSplits: 1).map(String.init)
        var symbol = "checkmark"
        var imageURL: URL?
        var swatch: NSColor?
        if let first = words.first, let colon = first.firstIndex(of: ":") {
            let value = String(first[first.index(after: colon)...])
            switch String(first[..<colon]) {
            case "symbol": symbol = value
            case "image": imageURL = URL(fileURLWithPath: value)
            case "swatch":
                let rgb = value.split(separator: ",").compactMap { Double($0) }
                if rgb.count == 3 {
                    swatch = NSColor(srgbRed: rgb[0] / 255, green: rgb[1] / 255, blue: rgb[2] / 255, alpha: 1)
                }
            default: break
            }
            words.removeFirst()
        }
        return (words.joined(separator: " "), symbol, imageURL, swatch)
    }

    private static func sampleCommand(_ text: String) {
        let sample = SpeedSample.shared
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        let word = parts.first ?? ""
        let rest = parts.count > 1 ? parts[1] : ""
        switch word {
        case "on", "off":
            sample.isOn = word == "on"
            note("speed sample: \(word)")
        case "now", "force", "":
            sample.check(now: true, force: word == "force")
        case "state":
            if let data = sample.stateJSON() {
                try? data.write(to: URL(fileURLWithPath: rest.isEmpty ? "/tmp/eddeh-speed-sample.json" : rest))
            }
        case "judge":
            let numbers = rest.split(separator: ",").compactMap { Double($0) }
            guard let mbps = numbers.first else { return }
            let since = numbers.count > 1 ? numbers[1] * 60 : nil
            let rates = sample.baselineRates(interface: sample.entries.last?.interface, before: Date())
            let judgment = SpeedSample.judge(rate: mbps * 1_000_000, usual: rates, sinceTest: since, autoToday: 0)
            note("speed sample judge: \(judgment.summary)")
        default: break
        }
    }

    private static func run(_ command: String, model: AppModel) async {
        let parts = command.split(separator: " ", maxSplits: 2).map(String.init)
        guard let verb = parts.first else { return }
        let arg = parts.count > 1 ? parts[1] : ""
        let arg2 = parts.count > 2 ? parts[2] : ""
        NSLog("Eddeh: debug %@", command)
        switch verb {
        case "popover":
            if arg == "permissions" {
                // Like the hand: the list, not a setup left open.
                Permissions.shared.clearFlags()
                Permissions.shared.setupMode = false
            }
            model.closeEddehBar()
            let routes: [String: AppModel.Route] = [
                "menuBar": .menuBar, "history": .history, "clipboard": .clipboard, "web": .web, "clock": .clock,
                "activity": .activity, "colors": .colors, "awake": .awake, "download": .download,
                "storage": .storage, "battery": .battery, "password": .password, "textActions": .textActions,
                "permissions": .permissions, "about": .about, "send": .send, "windows": .windows, "qr": .qr,
                "convert": .convert, "drop": .drop,
            ]
            model.go(routes[arg] ?? .home)
            model.openPopover()
        case "back":
            // What a panel's title and Esc do.
            model.goBack()
        case "permissions":
            permissionsCommand(arg, arg2, model: model)
        case "bar":
            model.closePopover()
            model.toggleEddehBar()
        case "close":
            model.closePopover()
            model.closeEddehBar()
        case "arrange":
            model.tidy.toggleArrange()
        case "arrow":
            // The menu bar arrow: `arrow click`, and `arrow png <path>` (both
            // states and the dots, drawn by Eddeh; no part of the screen).
            if arg == "click" {
                model.tidy.arrowClicked()
            } else if arg == "png", !arg2.isEmpty, let data = MenuBarIcon.sheet() {
                try? data.write(to: URL(fileURLWithPath: arg2))
            }
            note("arrow: tidy \(model.tidy.isOn ? "on" : "off"), peeking \(model.tidy.isPeeking), arranging \(model.tidy.isArranging)")
        case "showall":
            model.showHiddenIcons()
        case "place":
            guard let item = find(arg, in: model.menuApps.allItems),
                  let place = MenuBarPlacement(rawValue: arg2) else { return }
            await model.menuApps.setPlacement(place, for: item)
        case "click":
            // click <id prefix>: what a click on its copy does (the icon in
            // the menu bar for a minute). click back: put it back now.
            // click seconds <n>: how long it stays out (until relaunch).
            if arg == "back" {
                await ClickThrough.putBackNow(tidy: model.tidy, apps: model.menuApps)
                return
            }
            if arg == "seconds", let seconds = UInt64(arg2) {
                ClickThrough.revealSeconds = seconds
                note("reveal: \(seconds) s")
                return
            }
            guard let item = find(arg, in: model.menuApps.items) else { return }
            model.openMenuBarApp(item)
        case "sysclick":
            // sysclick <id>: an aimed click on a status item that stays in
            // the bar (e.g. com.apple.controlcenter#2), without moving it.
            let items = MenuBarApps.statusItems(onRowOf: model.tidy.dividerWindowFrame)
            let titles = (CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? [])
                .reduce(into: [CGWindowID: String]()) { map, info in
                    if let id = info[kCGWindowNumber as String] as? CGWindowID {
                        map[id] = info[kCGWindowName as String] as? String ?? ""
                    }
                }
            for item in items { note("sysclick: item \(item.id) '\(titles[item.windowID] ?? "")' \(item.frame)") }
            guard let item = items.first(where: { $0.id == arg }) else { return }
            _ = await MenuBarEvents.click(window: item.windowID, pid: item.pid)
        case "tmove":
            // tmove <id prefix> <left|right>:<target id prefix or "divider">
            model.menuApps.refresh()
            let parts2 = arg2.split(separator: ":").map(String.init)
            guard let item = find(arg, in: model.menuApps.allItems), parts2.count == 2,
                  let divider = model.tidy.dividerWindowID else { return }
            let target = parts2[1] == "divider" ? nil : find(parts2[1], in: model.menuApps.allItems)
            let ok = await MenuBarEvents.move(
                window: item.windowID, pid: item.pid, nextTo: target?.windowID ?? divider,
                targetPID: target?.pid ?? ProcessInfo.processInfo.processIdentifier, leftOfTarget: parts2[0] == "left")
            note("tmove \(command) -> \(ok) frame \(String(describing: MenuBarEvents.frame(of: item.windowID)))")
        case "transition":
            // transition <route> <png prefix> <x,y,w,h>: go to a panel and take
            // shots 60, 140 and 240 ms in, to check the animation.
            let words = arg2.split(separator: " ").map(String.init)
            guard words.count == 2 else { return }
            model.go(arg == "menuBar" ? .menuBar : (arg == "history" ? .history
                : (arg == "clipboard" ? .clipboard : (arg == "clock" ? .clock
                : (arg == "activity" ? .activity : (arg == "colors" ? .colors : (arg == "password" ? .password : .home)))))))
            for (index, ms) in [60, 140, 240].enumerated() {
                try? await Task.sleep(nanoseconds: UInt64(ms - (index == 0 ? 0 : [60, 140, 240][index - 1])) * 1_000_000)
                shot(to: "\(words[0])-\(index + 1).png", region: words[1])
            }
        case "uninstall":
            // uninstall plan|open <app path>, state, tick <path>, close; run
            // and undo only for a test app (AppUninstall.debug).
            await AppUninstall.shared.debug(arg, arg2, model: model)
        case "storage", "battery":
            // storage scan|stop, storage open <item id>|off, storage show
            // <json path>|off (a sample result in place of this Mac's, for
            // pictures), storage result <json path> (the whole result),
            // storage inside <path>, storage up, storage state <json path>,
            // battery state <json path>: what the Storage and Battery panels
            // read, for checking against scripts/storage/scan.py, smartctl,
            // ioreg and System Settings.
            let path = arg2.isEmpty ? "/tmp/eddeh-\(verb).json" : arg2
            var out: [String: Any] = [:]
            if verb == "storage" {
                let disk = DiskHealth.shared
                let scan = StorageScan.shared
                if arg == "scan" { scan.scan(); return }
                if arg == "stop" { scan.stop(); return }
                if arg == "open" {
                    scan.openItem = arg2.isEmpty || arg2 == "off" ? nil : arg2
                    return
                }
                if arg == "show" {
                    let shown = scan.show(sample: arg2.isEmpty || arg2 == "off" ? nil : (arg2 as NSString).expandingTildeInPath)
                    Self.note("storage: \(scan.isSample ? "showing a sample result" : "showing this Mac's own result")\(shown ? "" : " (couldn't read the file)")")
                    return
                }
                if arg == "result" {
                    let written = scan.write(to: path)
                    Self.note("storage: result \(written ? "written to \(path)" : "not written (none yet, or the path)")")
                    return
                }
                if arg == "inside" { disk.lookInside((arg2 as NSString).expandingTildeInPath); return }
                if arg == "up" { disk.goUp(); return }
                disk.refresh()
                try? await Task.sleep(nanoseconds: 500_000_000)
                if let space = disk.space {
                    out["space"] = ["name": space.name, "total": space.total, "available": space.available]
                }
                if let ssd = disk.ssd {
                    out["ssd"] = ["model": ssd.model ?? "", "percentUsed": ssd.percentUsed,
                                  "availableSpare": ssd.availableSpare, "criticalWarning": Int(ssd.criticalWarning),
                                  "temperature": ssd.temperature ?? -1, "bytesWritten": ssd.bytesWritten,
                                  "bytesRead": ssd.bytesRead, "powerOnHours": ssd.powerOnHours,
                                  "powerCycles": ssd.powerCycles, "unsafeShutdowns": ssd.unsafeShutdowns,
                                  "mediaErrors": ssd.mediaErrors]
                }
                out["largeFiles"] = disk.largeFiles.map { ["path": $0.path, "size": $0.size, "folder": $0.isFolder, "partial": $0.isPartial] }
                out["scanning"] = disk.scanning
                out["folderStack"] = disk.folderStack
                out["measured"] = "\(disk.scannedCount) of \(disk.itemCount)"
                out["stoppedEarly"] = disk.scanStoppedEarly
                let split = scan.shares(space: disk.space)
                var measure: [String: Any] = ["scanning": scan.scanning, "done": scan.done, "total": scan.total,
                                              "files": scan.files, "fullAccessNow": scan.fullAccess,
                                              "sample": scan.isSample, "open": scan.openItem ?? ""]
                measure["shares"] = split.shares.map { share -> [String: Any] in
                    ["id": share.id, "name": share.name, "bytes": share.bytes]
                }
                measure["free"] = split.totals.free
                measure["purgeable"] = split.totals.purgeable
                measure["notCounted"] = split.totals.notCounted
                if let shown = scan.shown {
                    measure["counted"] = shown.counted
                    measure["safe"] = shown.safe
                    measure["clones"] = shown.clones ?? -1
                    measure["snapshots"] = shown.snapshots?.count ?? -1
                    measure["fullAccess"] = shown.fullAccess
                    measure["folders"] = shown.folders
                    measure["leftOut"] = shown.leftOut
                    measure["places"] = shown.units
                    measure["filesCounted"] = shown.files
                    measure["refused"] = shown.denied
                    measure["seconds"] = shown.seconds
                    measure["items"] = shown.items.count
                    // Sizes by item id only: names of the person's own
                    // folders stay in `storage result`.
                    measure["top"] = shown.items.prefix(12).map { item -> [String: Any] in
                        ["id": item.id, "group": item.group, "bytes": item.bytes, "safe": item.safe,
                         "parts": item.parts.count]
                    }
                }
                out["scan"] = measure
            } else {
                let battery = BatteryHealth.shared
                battery.refresh()
                if let r = battery.reading {
                    var reading: [String: Any] = ["percent": r.percent, "pluggedIn": r.pluggedIn,
                                                  "charging": r.charging, "cycles": r.cycles]
                    reading["designCycles"] = r.designCycles ?? -1
                    reading["fullCapacity"] = r.fullCapacity
                    reading["designCapacity"] = r.designCapacity
                    reading["health"] = r.health
                    reading["condition"] = r.condition
                    reading["temperature"] = r.temperature ?? -1
                    reading["power"] = r.power ?? 0
                    reading["adapterWatts"] = r.adapterWatts ?? -1
                    reading["adapterName"] = r.adapterName ?? ""
                    reading["minutesRemaining"] = r.minutesRemaining ?? -1
                    out["reading"] = reading
                }
                out["history"] = battery.history.map { ["date": "\($0.date)", "health": $0.health, "cycles": $0.cycles] }
            }
            if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        case "awake":
            // awake on|off|<minutes>, awake until <seconds since 1970>, awake app <bundle id>, awake display on|off,
            // awake schedule <days 1-7, e.g. 23456> <HH:MM> <HH:MM>,
            // awake pause|resume|delete <index>, awake state <json path>.
            let awake = KeepAwake.shared
            let words = arg2.split(separator: " ").map(String.init)
            switch arg {
            case "on": awake.start(.indefinitely)
            case "off": awake.stop()
            case "app":
                guard let id = words.first, let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first
                else { note("awake: \(arg2) isn't running"); return }
                awake.start(.whileRunning(bundleID: id, name: app.localizedName ?? id))
            case "display": awake.keepsDisplayOn = words.first == "on"
            case "until":
                // awake until <seconds since 1970>: the `end` of `awake state`,
                // to put a session back after a reinstall.
                guard let end = words.first.flatMap(Double.init), end > Date().timeIntervalSince1970 else { return }
                awake.start(.until(Date(timeIntervalSince1970: end)))
            case "schedule":
                func minutes(_ text: String) -> Int? {
                    let hm = text.split(separator: ":").compactMap { Int($0) }
                    return hm.count == 2 ? hm[0] * 60 + hm[1] : nil
                }
                guard words.count == 3, let start = minutes(words[1]), let end = minutes(words[2]) else { return }
                awake.addSchedule(AwakeSchedule(days: Set(words[0].compactMap { $0.wholeNumberValue }), start: start, end: end))
            case "pause", "resume", "delete":
                guard let index = words.first.flatMap(Int.init), awake.schedules.indices.contains(index) else { return }
                let id = awake.schedules[index].id
                if arg == "delete" { awake.deleteSchedule(id) } else { awake.setPaused(arg == "pause", for: id) }
            case "state":
                let state: [String: Any] = [
                    "on": awake.isOn, "detail": awake.detail(), "display": awake.keepsDisplayOn,
                    "end": awake.endDate.map { $0.timeIntervalSince1970 } ?? 0,
                    "assertions": awake.heldAssertions,
                    "schedules": awake.schedules.map { ["summary": $0.summary, "paused": $0.isPaused] },
                ]
                if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted]) {
                    try? data.write(to: URL(fileURLWithPath: arg2.isEmpty ? "/tmp/eddeh-awake.json" : arg2))
                }
            default:
                if let minutes = Int(arg) { awake.start(minutes: minutes) }
            }
        case "qr":
            // qr scan [x,y,w,h] | qr area | qr file <png> | qr make <png path> <text>
            //   | qr wifi | qr state <json path>: see QRDebug.
            await QRDebug.run(arg, arg2, model: model)
        case "password":
            // password copy (the ⌃⌥G path), password new,
            // password mode characters|words, password length <n>,
            // password state <json path>: options, bits, the password's
            // length (not the password) and the clipboard's types.
            let generator = PasswordGenerator.shared
            switch arg {
            case "copy": model.copyNewPassword()
            case "new": generator.regenerate()
            case "mode": generator.options.mode = PasswordMode(rawValue: arg2) ?? .characters
            case "length": generator.options.length = Int(arg2) ?? 20
            case "state":
                let pasteboard = NSPasteboard.general
                let state: [String: Any] = [
                    "mode": generator.options.mode.rawValue,
                    "length": generator.password.count,
                    "bits": generator.bits,
                    "strength": generator.strength.title,
                    "clipboardTypes": (pasteboard.types ?? []).map(\.rawValue),
                    "clipboardIsPassword": pasteboard.string(forType: .string) == generator.password,
                    "clipboardHistoryHasPassword": model.clips.items.contains { $0.title == generator.password },
                ]
                if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: URL(fileURLWithPath: arg2))
                }
            default: break
            }
        case "activity":
            // activity sort cpu|memory, activity apps on|off,
            // activity unverified on|off, activity ask|quit <name prefix> [force],
            // activity list <json path> (name, cpu, memory, unverified reasons).
            let activity = SystemActivity.shared
            let words = arg2.split(separator: " ").map(String.init)
            switch arg {
            case "sort": activity.sortKey = words.first == "memory" ? .memory : .cpu
            case "apps": activity.appsFirst = words.first != "off"
            case "unverified": activity.onlyUnverified = words.first == "on"
            case "cancel": activity.confirming = nil
            case "ask", "quit":
                guard let name = words.first, let item = activity.process(named: name) else {
                    note("activity \(arg): no process \(words.first ?? "")")
                    return
                }
                let force = words.contains("force")
                if arg == "ask" {
                    activity.confirming = .init(id: item.id, force: force)
                } else {
                    activity.confirmQuit(item, force: force)
                    note("activity quit \(item.name) pids \(item.pids) force \(force)")
                }
            case "list":
                let rows = activity.sortedProcesses.map { item -> [String: Any] in
                    ["name": item.name, "cpu": item.cpu, "memory": item.memory, "app": item.isApp,
                     "path": item.checkPath ?? "", "unverified": activity.issues(of: item) ?? []]
                }
                if let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted]) {
                    try? data.write(to: URL(fileURLWithPath: words.first ?? "/tmp/eddeh-processes.json"))
                }
            default: break
            }
        case "home":
            // home tiles|rows|cards: the home as tiles, as grouped rows, or
            // the module cards from before both (the popover under the icon
            // changes width, so it closes first). home under: see below.
            // home state <json path>: the layout, the width and what the
            // Resources tile shows.
            switch arg {
            case "tiles", "rows", "cards":
                model.closePopover()
                model.homeLayout = AppModel.HomeLayout(rawValue: arg) ?? .tiles
                note("home: \(arg), popover \(Int(model.popoverWidth)) pt wide")
            case "under":
                // The next open is the popover under the menu bar icon, as
                // on a screen without a notch, wherever the icon is.
                model.closePopover()
                underIconOnce = true
            case "state":
                let activity = SystemActivity.shared
                var info: [String: Any] = [:]
                info["layout"] = model.homeLayout.rawValue
                info["popoverWidth"] = Double(model.popoverWidth)
                info["inNotch"] = model.inNotch
                info["cpu"] = ResourcesRow.whole(min(max(activity.cpu, 0), 1))
                let memoryShare = Double(activity.memoryUsed) / Double(max(activity.memoryTotal, 1))
                info["memory"] = ResourcesRow.whole(min(memoryShare, 1))
                info["memoryUsed"] = SystemActivity.bytes(activity.memoryUsed)
                info["memoryTotal"] = SystemActivity.bytes(activity.memoryTotal)
                info["hiddenIcons"] = model.menuApps.items.map(\.name)
                var screens: [String] = []
                for screen in model.brightness.screens {
                    let value = screen.value.map { String(format: "%.2f", $0) } ?? "none"
                    screens.append("\(screen.name)=\(value)")
                }
                info["screens"] = screens
                if let space = DiskHealth.shared.space, space.total > 0 {
                    info["disk"] = ResourcesRow.whole(Double(space.used) / Double(space.total))
                    info["diskFree"] = Storage.bytes(space.available)
                    info["diskTotal"] = Storage.bytes(space.total)
                }
                if let reading = BatteryHealth.shared.reading { info["battery"] = "\(reading.percent)" }
                if let last = SpeedTest.shared.last {
                    let shown = ResourcesRow.rate(last.download)
                    info["internet"] = "\(shown.value) \(shown.unit)"
                }
                if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: URL(fileURLWithPath: arg2.isEmpty ? "/tmp/eddeh-home.json" : arg2))
                }
            default: break
            }
        case "windows":
            windowsCommand(arg, arg2, model: model)
        case "markup":
            markupCommand(arg, arg2, model: model)
        case "draw":
            drawCommand(arg, arg2, model: model)
        case "sound":
            // sound state <json path> | sound volume <0...1> | sound mic <0...1>
            // | sound mute on|off|toggle | sound micmute on|off|toggle: the
            // Sound row's two sliders and their mute buttons, through the
            // same calls.
            let sound = SoundLevels.shared
            switch arg {
            case "volume":
                if let value = Double(arg2) { sound.setVolume(value) }
            case "mic":
                if let value = Double(arg2) { sound.setMicrophone(value) }
            case "mute", "micmute":
                let isInput = arg == "micmute"
                if arg2 == "on" || arg2 == "off" {
                    sound.setMuted(arg2 == "on", input: isInput)
                } else {
                    sound.toggleMute(input: isInput)
                }
            case "state":
                sound.refresh(force: true)
                func side(_ level: SoundLevel) -> [String: Any] {
                    ["name": level.name, "exists": level.exists, "value": level.value ?? -1, "muted": level.muted,
                     "canMute": level.canMute, "muteOn": level.muteOn]
                }
                let info: [String: Any] = ["output": side(sound.output), "input": side(sound.input)]
                if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: URL(fileURLWithPath: arg2.isEmpty ? "/tmp/eddeh-sound.json" : arg2))
                }
            default: break
            }
        case "speed":
            // speed run|cancel (the result goes to the log as "speed:").
            // speed sample [now|force|on|off|state <json path>|judge
            // <Mbps>,<minutes since the full test>]: the daily sample.
            // `now` takes one whatever the time (still skipped on battery,
            // a hotspot, a call...), `force` skips nothing; either may then
            // run the full test by itself. `judge` only logs what a sample
            // of that rate would do against the samples there are.
            if arg == "sample" {
                sampleCommand(arg2)
            } else if arg == "cancel" {
                SpeedTest.shared.cancel()
            } else {
                SpeedTest.shared.run(announce: arg == "hud")
            }
        case "notch":
            // notch hover on|off, notch click, notch clicks <ms apart> [count]
            // [png prefix] [x,y,w,h], notch tap <x,y>, notch flash <text>,
            // notch camera on|off|auto,
            // notch mark drop|bubble|left|both|off, notch state <json path>
            guard let notch = NotchController.shared else {
                note("notch: no notch on any screen")
                return
            }
            switch arg {
            case "hover": notch.setHovering(arg2 != "off")
            case "click": notch.onClick()
            case "press":
                // As a real click on the notch: a confirmation that can be
                // clicked runs its action, else the panel opens or closes.
                let clickable = notch.flashIsClickable
                notch.clicked()
                note("notch: press, \(clickable ? "the confirmation's action" : "the panel")")
            case "clicks":
                // notch clicks <ms apart> [count] [png prefix]: clicks in a
                // row (2 unless told; 1 is a plain click), to cut the opening
                // or the closing short. The log's "notch: morph taken over"
                // and "notch: content fade" lines say where each one took
                // over. With a prefix, shots of the panel's place 20, 60,
                // 120, 220 and 420 ms after the last click; a fourth word
                // x,y,w,h shoots that region instead (the notch's strip).
                let words = arg2.split(separator: " ").map(String.init)
                let gap = UInt64(max(0, Double(words.first ?? "150") ?? 150) * 1_000_000)
                let count = max(1, min(words.count > 1 ? Int(words[1]) ?? 2 : 2, 8))
                for index in 0..<count {
                    if index > 0 { try? await Task.sleep(nanoseconds: gap) }
                    notch.onClick()
                }
                note("notch: \(count) clicks \(gap / 1_000_000) ms apart, panel \(notch.model.panelOpen ? "open" : "closed")")
                if words.count > 2, let g = notch.geometry, let main = NSScreen.screens.first {
                    // The panel's place, in global top-left points.
                    let width = PopoverPanel.notchWidth + 40
                    let region = words.count > 3 ? words[3]
                        : "\(Int(g.rect.midX - width / 2)),\(Int(main.frame.maxY - g.screenFrame.maxY)),\(Int(width)),\(Int(min(760, g.screenFrame.height)))"
                    var before = 0
                    let clicked = Date()
                    var taken: [String] = []
                    for (index, ms) in [20, 60, 120, 220, 420].enumerated() {
                        try? await Task.sleep(nanoseconds: UInt64(ms - before) * 1_000_000)
                        before = ms
                        taken.append("\(Int(Date().timeIntervalSince(clicked) * 1000))")
                        shot(to: "\(words[2])-\(index + 1).png", region: region)
                    }
                    note("notch: shots taken \(taken.joined(separator: ", ")) ms after the last click")
                }
            case "tap":
                // notch tap <x,y>: one real left click at that point (global
                // top-left points), then the pointer goes back. For clicks
                // on the open panel's top row. Needs Accessibility.
                let numbers = arg2.split(separator: ",").compactMap { Double($0) }
                guard numbers.count == 2, AXIsProcessTrusted(),
                      CGEventSource.buttonState(.combinedSessionState, button: .left) == false,
                      let saved = CGEvent(source: nil)?.location else {
                    note("notch: tap not posted (no point, no Accessibility, or a button is down)")
                    return
                }
                let point = CGPoint(x: numbers[0], y: numbers[1])
                let source = CGEventSource(stateID: .combinedSessionState)
                CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
                try? await Task.sleep(nanoseconds: 120_000_000)
                for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                    CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                        .post(tap: .cghidEventTap)
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
                try? await Task.sleep(nanoseconds: 80_000_000)
                CGWarpMouseCursorPosition(saved)
                note("notch: tap at \(Int(point.x)),\(Int(point.y)), panel \(notch.model.panelOpen ? "open" : "closed")")
            case "flash":
                // Straight to the notch: HUD.show only goes there while the
                // pointer is on the notch's screen.
                // notch flash [symbol:<name>|swatch:<r,g,b>|image:<png path>] [words];
                // notch flash text on|off: with the circle, whether the
                // words show right of the notch (kept).
                let words = arg2.split(separator: " ", maxSplits: 1).map(String.init)
                if words.first == "text", words.count == 2 {
                    notch.model.flashText = words[1] != "off"
                    UserDefaults.standard.set(notch.model.flashText, forKey: NotchModel.flashTextKey)
                    note("notch: flash text \(notch.model.flashText ? "on" : "off")")
                    return
                }
                // notch flash click [...]: a confirmation that can be
                // clicked, as a capture's (3 s; `notch press` clicks it).
                if words.first == "click" {
                    let (message, symbol, imageURL, swatch) = flashParts(words.count > 1 ? words[1] : "")
                    notch.flash(message.isEmpty ? "Copied · click to mark up" : message, symbol: symbol,
                                imageURL: imageURL, swatch: swatch, duration: 3,
                                onClick: { note("notch: the confirmation was clicked") })
                    return
                }
                let (message, symbol, imageURL, swatch) = flashParts(arg2)
                notch.flash(message.isEmpty ? "Copied" : message, symbol: symbol, imageURL: imageURL, swatch: swatch,
                            duration: 1.8)
            case "camera":
                CameraWatch.shared.override = arg2 == "on" ? true : (arg2 == "off" ? false : nil)
            case "mark":
                // Where the dimmed mark rests beside the notch (kept).
                if let mark = NotchMark(rawValue: arg2) { notch.setMark(mark) }
                note("notch: mark \(notch.model.mark.rawValue)")
            case "state":
                let g = notch.geometry
                let f = notch.windowFrame ?? .zero
                let state: [String: Any] = [
                    "notch": g.map { [$0.rect.minX, $0.rect.minY, $0.rect.width, $0.rect.height] } ?? [],
                    "screen": g.map { [$0.screenFrame.minX, $0.screenFrame.minY, $0.screenFrame.width, $0.screenFrame.height] } ?? [],
                    "window": [f.minX, f.minY, f.width, f.height],
                    "hovering": notch.model.hovering,
                    "mark": notch.model.mark.rawValue,
                    "ears": [notch.model.ears.left, notch.model.ears.right, notch.model.ears.down],
                    "reach": [notch.model.reach.left, notch.model.reach.right, notch.model.reach.down],
                    "panelOpen": notch.model.panelOpen,
                    "flash": notch.model.flash?.message ?? "",
                    "flashIcon": notch.model.flash?.iconKey ?? "",
                    "flashText": notch.model.flashText,
                    "flashClickable": notch.flashIsClickable,
                    "circle": notch.model.circleShows,
                    "camera": CameraWatch.shared.since != nil,
                    "cameraHardware": CameraWatch.anyCameraRunning(),
                    "camlightMirror": CameraWatch.shared.mirrorHolds,
                    "inNotch": model.inNotch,
                ]
                if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: URL(fileURLWithPath: arg2))
                }
            default: break
            }
        case "hud":
            // The confirmation on a screen without a notch.
            // hud tab [symbol:<name>|swatch:<r,g,b>|image:<png path>] [words]:
            //   the tab on the first screen without a notch (else the main
            //   one), wherever the pointer is;
            // hud style tab|toast (kept); hud state <json path>.
            switch arg {
            case "tab":
                let notchScreen = NotchController.shared?.screen
                guard let screen = NSScreen.screens.first(where: { $0 != notchScreen }) ?? NSScreen.main else { return }
                // hud tab click [...]: a tab that can be clicked, as a
                // capture's (3 s; `hud press` clicks it).
                let tabWords = arg2.split(separator: " ", maxSplits: 1).map(String.init)
                let clickable = tabWords.first == "click"
                let (message, symbol, imageURL, swatch) = flashParts(
                    clickable ? (tabWords.count > 1 ? tabWords[1] : "") : arg2)
                let words = message.isEmpty ? (clickable ? "Copied · click to mark up" : "Copied") : message
                HUD.shared.showTab(NotchFlash(message: words, symbol: symbol, imageURL: imageURL, swatch: swatch),
                                   on: screen, duration: clickable ? 3 : 1.8,
                                   onClick: clickable ? { note("hud: the tab was clicked") } : nil)
                let f = HUD.shared.tabFrame ?? .zero
                note("hud: tab \(Int(f.width))x\(Int(f.height)) at \(Int(f.minX)),\(Int(f.minY)) on \(screen.localizedName)")
            case "press":
                // As a real click on the tab while it can be clicked.
                let clickable = HUD.shared.tabIsClickable
                if clickable { HUD.shared.tabClicked() }
                note("hud: press, \(clickable ? "the tab's action" : "nothing to click")")
            case "style":
                UserDefaults.standard.set(arg2 == "toast" ? "toast" : "tab", forKey: HUD.styleKey)
                note("hud: style \(HUD.shared.usesTab ? "tab" : "toast")")
            case "state":
                let f = HUD.shared.tabFrame ?? .zero
                let state: [String: Any] = [
                    "style": HUD.shared.usesTab ? "tab" : "toast",
                    "tabShown": HUD.shared.tab.shown,
                    "tabWindow": [f.minX, f.minY, f.width, f.height],
                    "tab": HUD.shared.tab.flash?.message ?? "",
                    "tabIcon": HUD.shared.tab.flash?.iconKey ?? "",
                    "tabClickable": HUD.shared.tabIsClickable,
                    "screens": NSScreen.screens.map { [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] },
                ]
                if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: URL(fileURLWithPath: arg2))
                }
            default: break
            }
        case "shot":
            shot(to: arg, region: arg2)
        case "panel":
            // panel draw <png path>: the open panel's views drawn by Eddeh
            //   itself: no blur behind, no shadow, and nothing else on the
            //   screen, so no part of his screen is in it. It works while
            //   the screen is locked or asleep, when `shot` gives an empty
            //   picture.
            // panel shot <png path>: the panel's own window as the window
            //   server has it. Empty too while the screen is locked.
            panelPicture(to: arg2, drawn: arg == "draw")
        case "material":
            // material popover|menu|hudWindow|fullScreenUI|underWindowBackground|sidebar|headerView
            let materials: [String: NSVisualEffectView.Material] = [
                "popover": .popover, "menu": .menu, "hudWindow": .hudWindow, "fullScreenUI": .fullScreenUI,
                "underWindowBackground": .underWindowBackground, "sidebar": .sidebar, "headerView": .headerView,
                "windowBackground": .windowBackground,
            ]
            guard let material = materials[arg] else { return }
            for window in NSApp.windows {
                (window.contentView as? NSVisualEffectView)?.material = material
            }
        case "appearance":
            NSApp.appearance = arg == "light" ? NSAppearance(named: .aqua)
                : (arg == "dark" ? NSAppearance(named: .darkAqua) : nil)
        case "web" where arg == "source":
            // web source address|browser: the panel's Address or Browser.
            model.web.source = WebSource(rawValue: arg2) ?? .address
        case "web" where arg == "match":
            // web match on|off: a browser page by scrolling and matching
            // pictures even where a script could run (until relaunch).
            BrowserPageCapture.forceMatch = arg2 == "on"
            DebugHooks.note("web match: \(BrowserPageCapture.forceMatch)")
        case "web" where arg == "windows":
            // web windows [json path]: the browsers' windows as the panel
            // lists them, without titles (they are his pages).
            model.web.refreshWindows()
            let rows: [[String: Any]] = model.web.windows.map {
                ["id": Int($0.id), "browser": $0.browser.rawValue, "pid": Int($0.pid),
                 "frame": "\(Int($0.bounds.minX)),\(Int($0.bounds.minY)),\(Int($0.bounds.width)),\(Int($0.bounds.height))",
                 "selected": $0.id == model.web.selectedWindowID]
            }
            let path = arg2.isEmpty ? "/tmp/eddeh-web-windows.json" : arg2
            if let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: path))
            }
            DebugHooks.note("web windows: \(rows.count), AX \(AXIsProcessTrusted()), "
                + "screen recording \(CGPreflightScreenCaptureAccess())")
        case "web" where arg == "pick" || arg == "browser":
            // web pick <window id>: picks that window in the list.
            // web browser <window id>: picks it and captures its page (it
            //   comes to the front and scrolls: only on a test window with a
            //   sample page, never one of his).
            model.web.refreshWindows()
            if let id = UInt32(arg2), model.web.windows.contains(where: { $0.id == id }) {
                model.web.selectedWindowID = id
                if arg == "browser" { model.web.startBrowser() }
            } else {
                DebugHooks.note("web \(arg): no browser window \(arg2)")
            }
        case "web" where arg == "cancel":
            model.web.cancel()
        case "web":
            // web desktop|tablet|phone <url>: the real web page capture.
            model.web.device = WebDevice(rawValue: arg) ?? .desktop
            model.web.address = arg2
            model.web.start()
        case "capture" where arg == "link" && !arg2.isEmpty:
            // capture link x,y,w,h: share capture of a region, no dragging.
            model.startShareCapture(rect: arg2)
        case "share" where arg == "key":
            // share key <key>: store the upload key in the Keychain.
            DebugHooks.note("share key saved: \(UploadKey.save(arg2))")
        case "share" where arg == "endpoint":
            UserDefaults.standard.set(arg2, forKey: "ShareEndpoint")
        case "share" where arg == "last":
            // share last: upload the newest capture and copy its link.
            if let shot = model.history.shots.first { await model.share(shot) }
        case "capture" where arg == "text" && !arg2.isEmpty:
            // capture text x,y,w,h: text capture of a region, no dragging.
            model.startTextCapture(rect: arg2)
        case "capture" where arg == "screen":
            // capture screen: the screen under the pointer, as ⌃⌥F.
            // capture screen pick: as the Screen button (with two screens,
            //   the chooser, which waits for a click on a screen).
            // capture screen x,y: the screen at that point (global top-left
            //   points), no chooser and no pointer move.
            let numbers = arg2.split(separator: ",").compactMap { Double($0) }
            if arg2 == "pick" {
                model.perform(.captureScreen)
            } else if numbers.count == 2 {
                var display = CGDirectDisplayID(0)
                var count: UInt32 = 0
                guard CGGetDisplaysWithPoint(CGPoint(x: numbers[0], y: numbers[1]), 1, &display, &count) == .success,
                      count > 0 else {
                    note("capture: no screen at \(arg2)")
                    return
                }
                model.startCapture(.screen, display: display)
            } else {
                model.startCapture(.screen)
            }
        case "record":
            // record: as the Record button (the crosshair, or stop).
            // record x,y,w,h: record that area (global top-left points), no
            //   crosshair. record stop. record state [json path]
            //   (/tmp/eddeh-record.json). record resize x,y,w,h: while
            //   recording, as if the outline were dragged to that area (kept
            //   on the recording's screen). It records his screen: only over a
            //   spare window, never while he's at the Mac, and delete the
            //   test's recordings from history after.
            let recorder = ScreenRecorder.shared
            switch arg {
            case "stop":
                recorder.stop()
            case "resize":
                let n = arg2.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard n.count == 4 else {
                    note("record: resize needs x,y,w,h")
                    return
                }
                recorder.debugResize(to: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]))
            case "state":
                let path = arg2.isEmpty ? "/tmp/eddeh-record.json" : arg2
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(recorder.state()) {
                    try? data.write(to: URL(fileURLWithPath: path))
                }
            case "":
                model.toggleRecording()
            default:
                if recorder.isRecording {
                    note("record: already recording")
                } else {
                    model.toggleRecording(rect: arg)
                }
            }
        case "capture":
            let tools: [String: ToolID] = ["area": .captureArea, "window": .captureWindow, "text": .captureText,
                                          "link": .shareLink]
            model.perform(tools[arg] ?? .captureScreen)
        case "keys":
            // keys lock [seconds] (as the button), keys unlock, keys more
            // (1 more minute), keys test (posts F19, logs if held back),
            // keys state.
            let lock = KeyboardLock.shared
            switch arg {
            case "lock": model.startKeyboardLock(seconds: Double(arg2) ?? KeyboardLock.standard)
            case "unlock": lock.unlock(reason: "hook")
            case "more": lock.addTime()
            case "test": lock.debugTest()
            default: lock.debugState()
            }
        case "ruler":
            // ruler: open or close. ruler x1,y1,x2,y2: open with a finished
            // line between two points in global top-left points. ruler close.
            let numbers = arg.split(separator: ",").compactMap { Double($0) }
            if arg == "close" {
                ScreenRuler.debugClose()
            } else if numbers.count == 4 {
                ScreenRuler.debugMeasure(from: CGPoint(x: numbers[0], y: numbers[1]),
                                         to: CGPoint(x: numbers[2], y: numbers[3]))
            } else {
                model.perform(.screenRuler)
            }
        case "ocr":
            // ocr <png path> <output prefix>: recognize a file the way text
            // capture does; writes <prefix>.md, .html and .json (the lines).
            // "ocr <png> <prefix> copy" also copies it as text capture does.
            let words = arg2.split(separator: " ").map(String.init)
            let prefix = words.first ?? "/tmp/eddeh-ocr"
            guard
                let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arg) as CFURL, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return }
            let lines = await TextRecognizer.lines(in: image)
            let layout = TextLayout(lines: lines)
            try? layout.markdown.write(toFile: prefix + ".md", atomically: true, encoding: .utf8)
            try? layout.html.write(toFile: prefix + ".html", atomically: true, encoding: .utf8)
            let raw = lines.map { ["text": $0.text, "x": $0.x, "top": $0.top, "w": $0.width, "h": $0.height] as [String: Any] }
            if let data = try? JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted]) {
                try? data.write(to: URL(fileURLWithPath: prefix + ".json"))
            }
            if words.contains("copy") { model.copyRecognizedText(lines) }
        case "brightness":
            // brightness get <json path> | brightness set <external|builtin> <0...1>
            //   | brightness keys on|off | brightness key up|down
            await brightnessCommand(arg, arg2, model: model)
        case "clip":
            // clip store <folder>|default | clip state <json path> | clip paste <index> [plain] | clip pin <index>
            //   | clip detect <text> | clip notsecret <index>
            //   | clip clean (as ⌃⌥L) | clip cleanlink <text> (logs the clean text) | clip cleanitem <index>
            //   | clip key down|up|return|esc | clip type <text> | clip cmd <key code>
            clipCommand(arg, arg2, model: model)
        case "color":
            // color pick [x,y] | color input <text> | color select <index> | color fav <index>
            //   | color format hex|rgb|hsl|p3 | color store <json path>|default | color state <json path>
            await colorCommand(arg, arg2, model: model)
        case "convert":
            // convert add <file or folder> | convert clear | convert run
            //   <smaller|small|smallest|jpeg|png|heic|tiff|webp|mp4|mov|sound|gif-small|gif-medium|gif-large>
            //   | convert cancel | convert state <json path> (FileConvert.debugCommand)
            FileConvert.shared.debugCommand(arg, arg2)
        case "send":
            // send add <file or folder> | send clear | send link on|off | send look
            //   | send to <device name prefix> | send accept|decline|cancel
            //   | send visible on|off | send state <json path>
            //   | send network (as if this Mac's address had changed)
            let send = model.send
            switch arg {
            case "add": send.add([URL(fileURLWithPath: arg2)])
            case "clear": send.clearFiles()
            case "link": if arg2 == "off" { send.stopLink() } else { send.startLink() }
            case "look": send.refresh()
            case "to":
                if let peer = send.peers.first(where: { $0.alias.lowercased().hasPrefix(arg2.lowercased()) }) {
                    send.send(to: peer)
                } else {
                    note("send: no device named \(arg2)")
                }
            case "accept": send.accept()
            case "decline": send.decline()
            case "cancel": send.cancelSending()
            case "visible": send.staysVisible = arg2 == "on"
            case "network": send.forgetAddress()
            case "state": send.writeState(to: arg2)
            default: break
            }
        case "download":
            // download tools | download video|audio|transcript <url>
            //   | download height <n> | download format m4a|mp3 | download cancel
            let d = model.download
            switch arg {
            case "tools": d.installTools()
            case "cancel": d.cancel()
            case "height": d.height = Int(arg2) ?? 0
            case "format": d.audioFormat = AudioFormat(rawValue: arg2) ?? .m4a
            default:
                d.kind = DownloadKind(rawValue: arg) ?? .video
                d.address = arg2
                d.start()
            }
        case "select":
            // select read|copy (log what's selected in the app in front, ⌘C
            // allowed with copy) | select now (as ⌃⌥X) | select show <text>
            // (the bar at the pointer) | select translate | select frame
            await selectCommand(arg, arg2, model: model)
        case "textbox":
            // textbox on|off|open|close|pick <n>|keep on|off|voice|password|use
            //   | textbox look (log the focused box) | textbox state [json path]
            TextBoxHelper.shared.debug(arg, arg2)
        case "dictate":
            // dictate down|up (the hotkey) | dictate start|stop|cancel
            //   | dictate file <audio path> (an audio file instead of the
            //   microphone, at real-time pace, then typed) | dictate locale
            //   <id>|default | dictate field (log the focused field) |
            //   dictate clean <text>
            let dictation = Dictation.shared
            switch arg {
            case "down": dictation.hotkeyDown()
            case "up": dictation.hotkeyUp()
            case "start": dictation.start(handsFree: true)
            case "stop": await dictation.stop(insert: true)
            case "cancel": dictation.cancel()
            case "file": dictation.start(handsFree: true, file: URL(fileURLWithPath: arg2))
            case "locale":
                if arg2 == "default" || arg2.isEmpty {
                    UserDefaults.standard.removeObject(forKey: "DictationLocale")
                } else {
                    UserDefaults.standard.set(arg2, forKey: "DictationLocale")
                }
            case "field":
                if let app = NSWorkspace.shared.frontmostApplication {
                    note("dictation: field in \(app.localizedName ?? "?"): \(Dictation.focusedField(pid: app.processIdentifier))")
                }
            case "on": dictation.isOn = true
            case "off": dictation.isOn = false
            case "fn":
                note("dictation: fn key action \(Dictation.fnKeyAction.map(String.init) ?? "unset"), Accessibility \(AXIsProcessTrusted())")
            case "clean":
                note("dictation: clean \"\(Dictation.cleaned(arg2))\"")
            default: break
            }
        case "state":
            state(model: model, to: arg)
        default:
            break
        }
    }

    private static func selectCommand(_ sub: String, _ rest: String, model: AppModel) async {
        let actions = model.textActions
        switch sub {
        case "read", "copy":
            let selection = await actions.debugRead(force: sub == "copy")
            note("select \(sub): \(selection.map { "\($0.text.count) chars, rect \($0.rect.map { "\($0)" } ?? "none"): \($0.text)" } ?? "nothing")")
        case "now":
            actions.showForCurrentSelection()
        case "show":
            actions.debugShow(rest.isEmpty ? "organiza reunión para colocar plazos y revisar detalles" : rest,
                              at: NSEvent.mouseLocation)
        case "translate":
            actions.debugTranslate()
        case "frame":
            note("select frame: \(actions.debugBarFrame.map { "\(TextActions.topLeftRect($0))" } ?? "none")")
        default:
            break
        }
    }

    private static func find(_ prefix: String, in items: [MenuBarApp]) -> MenuBarApp? {
        items.first { $0.id.hasPrefix(prefix) }
    }

    /// The top 420 pt of the main display, with every window on it, or the
    /// region "x,y,w,h" in global top-left coordinates.
    private static func panelPicture(to path: String, drawn: Bool) {
        guard let window = NSApp.windows.filter({ $0 is PopoverPanel && $0.isVisible })
            .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            return note("panel: no panel is open")
        }
        let rep: NSBitmapImageRep
        if drawn {
            guard let view = window.contentView, let made = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: made)
            rep = made
        } else {
            guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber),
                                                      [.boundsIgnoreFraming, .bestResolution]) else {
                return note("panel: the window server gave no picture")
            }
            rep = NSBitmapImageRep(cgImage: image)
        }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        note("panel: \(drawn ? "drawn" : "shot") \(rep.pixelsWide)x\(rep.pixelsHigh)")
    }

    private static func shot(to path: String, region: String) {
        guard let screen = NSScreen.screens.first else { return }
        var rect = CGRect(x: screen.frame.minX, y: 0, width: screen.frame.width, height: 420)
        let numbers = region.split(separator: ",").compactMap { Double($0) }
        if numbers.count == 4 { rect = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]) }
        guard let image = CGWindowListCreateImage(rect, .optionOnScreenOnly, kCGNullWindowID, [.bestResolution])
        else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// windows snap <place> | windows key left|right|up|down|max|center|next|prev
    ///   | windows frame <x,y,w,h> | windows zone <x,y>
    ///   | windows app <bundle id>|front (whose window the hooks move)
    ///   | windows save [name] | windows restore|update|delete <index> | windows rename <index> <name>
    ///   | windows note | windows back | windows auto|keys|drag on|off
    ///   | windows store <folder>|default | windows state <json path>
    /// Places: left, right, top, bottom, max, topleft, topright, bottomleft,
    /// bottomright, left3, center3, right3, left23, right23. Points and
    /// frames are global, from the top left.
    /// Screenshot markup (Tools/Markup), without a click:
    /// markup open <png path> (a sample picture, never one of his captures),
    /// markup last (the newest capture, as the Mark up button: his own),
    /// markup tool arrow|box|text|highlight|blur|crop,
    /// markup color red|yellow|green|blue|white|black,
    /// markup size thin|medium|thick,
    /// markup add arrow|box|highlight|blur <x1,y1,x2,y2>,
    /// markup add text <x,y> <words> (the picture's pixels from its top
    /// left; drawn with the color and size in use),
    /// markup crop <x,y,w,h>|off, markup undo|redo,
    /// markup backdrop off|desktop|sky|dusk|mint|sand|graphite|light|clear,
    /// markup backdrop padding|shadow <0-1>|round on|off|ratio auto|wide|classic|square,
    /// markup save <png path> (the picture as Copy would give it, written
    /// there: no history, no clipboard, no save panel),
    /// markup draw <png path> (the editor's own views drawn by Eddeh),
    /// markup copy|pin|close (the bar's buttons: after a change, copy and
    /// pin add a capture to history, and copy takes the clipboard),
    /// markup pins [close], markup state <json path>.
    private static func markupCommand(_ sub: String, _ rest: String, model: AppModel) {
        switch sub {
        case "open":
            let opened = model.markUp(fileAt: URL(fileURLWithPath: rest), kind: .area)
            note("markup: open \(opened ? "done" : "failed")")
            return
        case "last":
            model.markUpLast()
            note("markup: last, \(MarkupEditor.current == nil ? "nothing open" : "open")")
            return
        case "pins":
            if rest == "close" { MarkupPin.closeAll() }
            note("markup: \(MarkupPin.count) kept on screen")
            return
        case "state":
            var state: [String: Any] = MarkupEditor.current?.state ?? ["open": false]
            state["pins"] = MarkupPin.frames.map { [Int($0.minX), Int($0.minY), Int($0.width), Int($0.height)] }
            state["flashClickable"] = NotchController.shared?.flashIsClickable ?? false
            state["tabClickable"] = HUD.shared.tabIsClickable
            if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: rest.isEmpty ? "/tmp/eddeh-markup.json" : rest))
            }
            return
        default: break
        }
        guard let editor = MarkupEditor.current else {
            note("markup: no picture is open")
            return
        }
        let session = editor.session
        let words = rest.split(separator: " ", maxSplits: 2).map(String.init)
        switch sub {
        case "tool":
            guard let tool = MarkupTool(rawValue: rest) else { return note("markup: no tool named \(rest)") }
            session.tool = tool
        case "color":
            guard let ink = MarkupInk(rawValue: rest) else { return note("markup: no color named \(rest)") }
            session.ink = ink
        case "size":
            guard let weight = MarkupWeight(rawValue: rest) else { return note("markup: no size named \(rest)") }
            session.weight = weight
        case "add":
            guard let shape = markupShape(words, session: session) else {
                return note("markup: add arrow|box|circle|highlight|blur x1,y1,x2,y2, add pen x1,y1,x2,y2,… "
                    + "or add text x,y words")
            }
            session.add(shape)
        case "crop":
            let numbers = rest.split(separator: ",").compactMap { Double($0) }
            session.setCrop(numbers.count == 4
                ? CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]) : nil)
        case "undo": session.undo()
        case "redo": session.redo()
        case "backdrop":
            // markup backdrop off|<style>, padding|shadow <0-1>, round on|off, ratio auto|wide|classic|square
            var next = session.backdrop ?? .saved
            let value = words.count > 1 ? words[1] : ""
            switch words.first ?? "" {
            case "off": session.backdrop = nil
            case "padding": next.padding = CGFloat(Double(value) ?? 0.5); session.backdrop = next
            case "shadow": next.shadow = CGFloat(Double(value) ?? 0.5); session.backdrop = next
            case "round": next.rounded = value != "off"; session.backdrop = next
            case "ratio":
                guard let ratio = MarkupBackdropRatio(rawValue: value) else { return note("markup: no ratio \(value)") }
                next.ratio = ratio
                session.backdrop = next
            default:
                guard let style = MarkupBackdropStyle(rawValue: words.first ?? "") else {
                    return note("markup: backdrop off|<style>|padding|shadow|round|ratio")
                }
                next.style = style
                session.backdrop = next
            }
        case "save":
            guard !rest.isEmpty, let image = editor.flattened() else { return note("markup: save failed") }
            let written = MarkupRenderer.writePNG(image, to: URL(fileURLWithPath: rest), unit: session.unit)
            note("markup: save \(image.width)x\(image.height) px, \(written ? "written" : "not written")")
            return
        case "draw":
            guard !rest.isEmpty, let data = editor.picture() else { return note("markup: draw failed") }
            try? data.write(to: URL(fileURLWithPath: rest))
            note("markup: drawn, \(data.count) bytes")
            return
        case "copy":
            editor.copy()
            return
        case "pin":
            editor.pin()
            return
        case "close":
            editor.close()
            return
        default:
            return note("markup: no command \(sub)")
        }
        editor.refresh()
        let crop = session.crop.map { "\(Int($0.width))x\(Int($0.height))" } ?? "none"
        note("markup: \(sub) \(rest), \(session.shapes.count) drawn, crop \(crop)")
    }

    /// A shape from a hook's words: `<kind> <numbers> [words]`, drawn with
    /// the session's color and size. Nil when the words don't fit.
    private static func markupShape(_ words: [String], session: MarkupSession) -> MarkupShape? {
        let numbers = (words.count > 1 ? words[1] : "").split(separator: ",").compactMap { Double($0) }
        guard let kind = MarkupShape.Kind(rawValue: words.first ?? "") else { return nil }
        let fits: Bool
        switch kind {
        case .text: fits = numbers.count == 2
        case .pen: fits = numbers.count >= 4 && numbers.count % 2 == 0
        case .arrow, .box, .circle, .highlight, .blur: fits = numbers.count == 4
        }
        guard fits else { return nil }
        let start = CGPoint(x: numbers[0], y: numbers[1])
        let end = kind == .text ? start
            : CGPoint(x: numbers[numbers.count - 2], y: numbers[numbers.count - 1])
        var shape = MarkupShape(kind: kind, start: start, end: end, ink: session.ink, weight: session.weight)
        if kind == .text { shape.text = words.count > 2 ? words[2] : "Text" }
        if kind == .pen {
            shape.points = stride(from: 0, to: numbers.count, by: 2).map {
                CGPoint(x: numbers[$0], y: numbers[$0 + 1])
            }
        }
        return shape
    }

    /// Drawing on the live screen (LiveDraw), without a click. It covers
    /// the screen with the pointer and takes its clicks until it ends:
    /// never while he is at the Mac.
    /// draw (as the Draw button: on, or off), draw off,
    /// draw tool pen|arrow|box|circle|text|highlight,
    /// draw color <name>, draw size thin|medium|thick,
    /// draw add arrow|box|circle|highlight <x1,y1,x2,y2>,
    /// draw add pen <x1,y1,x2,y2,…>, draw add text <x,y> <words> (points
    /// from the top left of all the screens together: `draw state` gives
    /// each screen's `origin` in them),
    /// draw fade 0|3|5|10 (seconds before a mark fades; 0 keeps them),
    /// draw clear|undo|redo, draw png <path> (what is drawn on each screen,
    /// on clear, at <path minus .png>-1.png, -2.png… in NSScreen.screens
    /// order, and the bar at -bar.png: Eddeh's own views only),
    /// draw state [json path].
    private static func drawCommand(_ sub: String, _ rest: String, model: AppModel) {
        switch sub {
        case "":
            model.startLiveDraw()
            return
        case "off":
            LiveDraw.current?.close()
            note("draw: off asked")
            return
        case "state":
            let state: [String: Any] = LiveDraw.current?.state ?? ["open": false]
            if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: rest.isEmpty ? "/tmp/eddeh-draw.json" : rest))
            }
            return
        default: break
        }
        guard let live = LiveDraw.current else { return note("draw: not drawing") }
        let session = live.session
        let words = rest.split(separator: " ", maxSplits: 2).map(String.init)
        switch sub {
        case "tool":
            guard let tool = MarkupTool(rawValue: rest), session.tools.contains(tool) else {
                return note("draw: no tool named \(rest)")
            }
            session.tool = tool
        case "color":
            guard let ink = MarkupInk(rawValue: rest) else { return note("draw: no color named \(rest)") }
            session.ink = ink
        case "size":
            guard let weight = MarkupWeight(rawValue: rest) else { return note("draw: no size named \(rest)") }
            session.weight = weight
        case "add":
            guard let shape = markupShape(words, session: session), shape.kind != .blur else {
                return note("draw: add arrow|box|circle|highlight x1,y1,x2,y2, add pen x1,y1,x2,y2,… "
                    + "or add text x,y words")
            }
            session.add(shape)
        case "fade":
            guard let seconds = Int(rest), LiveDraw.fadeChoices.contains(seconds) else {
                return note("draw: fade \(LiveDraw.fadeChoices.map { String($0) }.joined(separator: "|"))")
            }
            session.fadeAfter = seconds
        case "clear": live.clear()
        case "undo": session.undo()
        case "redo": session.redo()
        case "png":
            guard !rest.isEmpty else { return note("draw: png needs a path") }
            let made = live.pictures()
            let url = URL(fileURLWithPath: rest)
            let folder = url.deletingLastPathComponent()
            let name = url.deletingPathExtension().lastPathComponent
            for (index, marks) in made.marks.enumerated() {
                try? marks?.write(to: folder.appendingPathComponent("\(name)-\(index + 1).png"))
            }
            try? made.bar?.write(to: folder.appendingPathComponent(name + "-bar.png"))
            note("draw: png \(made.marks.count) screen(s), bar \(made.bar?.count ?? 0) bytes")
            return
        default:
            return note("draw: no command \(sub)")
        }
        live.refresh()
        note("draw: \(sub) \(rest), \(session.shapes.count) drawn")
    }

    private static func windowsCommand(_ sub: String, _ rest: String, model: AppModel) {
        let snapper = WindowSnapper.shared
        let layouts = WindowLayouts.shared
        let words = rest.split(separator: " ", maxSplits: 1).map(String.init)
        let layout: WindowLayout? = (Int(words.first ?? "")).flatMap { index in
            layouts.layouts.indices.contains(index) ? layouts.layouts[index] : nil
        }
        switch sub {
        case "snap":
            if let place = SnapPlace(word: rest) { snapper.snap(place) } else { note("windows: no place named \(rest)") }
        case "key":
            switch rest {
            case "left", "right", "up", "down":
                if let direction = WindowSnapper.Direction(rawValue: rest) { snapper.move(direction) }
            case "max": snapper.toggleMaximize()
            case "center": snapper.center()
            case "next": snapper.moveToOtherScreen(forward: true)
            case "prev": snapper.moveToOtherScreen(forward: false)
            case "stack": snapper.stack()
            default: note("windows: no key named \(rest)")
            }
        case "frame":
            let numbers = rest.split(separator: ",").compactMap { Double($0) }
            if numbers.count == 4 {
                snapper.debugSetFrame(CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
            }
        case "zone":
            let numbers = rest.split(separator: ",").compactMap { Double($0) }
            if numbers.count == 2 {
                note("windows: zone at \(rest): \(snapper.debugZone(at: CGPoint(x: numbers[0], y: numbers[1])))")
            }
        case "app":
            snapper.debugTarget(bundleID: rest == "front" ? nil : rest)
        case "pick":
            // The panel's app menu: `windows pick <bundle id>|front`.
            if rest == "front" { snapper.pick(nil); return }
            guard let app = snapper.windowApps().first(where: {
                NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier == rest
            }) else { return note("windows: \(rest) has no window to pick") }
            snapper.pick(app)
        case "apps":
            note("windows: apps \(snapper.windowApps().map(\.name).joined(separator: ", "))")
        case "press":
            // One of the panel's place buttons. Only with an app picked, so a
            // test never moves the window Ahmed has in front.
            guard snapper.picked != nil else { return note("windows: press needs `windows pick` first") }
            if rest == "stack" {
                snapper.fromPanel { snapper.stack() }
                return
            }
            guard let place = SnapPlace(word: rest) else { return note("windows: no place named \(rest)") }
            snapper.fromPanel { snapper.snap(place) }
        case "save":
            layouts.saveCurrent(named: rest.isEmpty ? nil : rest)
        case "restore":
            if let layout { layouts.restore(layout) }
        case "update":
            if let layout { layouts.update(layout) }
        case "delete":
            if let layout { layouts.delete(layout) }
        case "rename":
            if let layout, words.count > 1 { layouts.rename(layout, to: words[1]) }
        case "note":
            layouts.debugNoteNow()
        case "back":
            layouts.debugPutBack()
        case "auto":
            layouts.autoOn = rest != "off"
        case "keys":
            snapper.keysOn = rest != "off"
        case "drag":
            snapper.dragOn = rest != "off"
        case "store":
            layouts.useFolder(rest == "default" || rest.isEmpty ? nil : URL(fileURLWithPath: rest, isDirectory: true))
            note("windows: store \(layouts.folder.path), \(layouts.layouts.count) layouts")
        case "state":
            let info: [String: Any] = ["snap": snapper.debugState, "layouts": layouts.debugState]
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: rest.isEmpty ? "/tmp/eddeh-windows.json" : rest))
            }
        default:
            note("windows: no command named \(sub)")
        }
    }

    private static func clipCommand(_ sub: String, _ rest: String, model: AppModel) {
        let clips = model.clips
        let words = rest.split(separator: " ").map(String.init)
        switch sub {
        case "store":
            clips.useFolder(rest == "default" ? nil : URL(fileURLWithPath: rest))
        case "state":
            let list = clips.filtered.map {
                ["kind": $0.kind.rawValue, "title": $0.title, "pinned": $0.pinned, "secret": $0.secret ?? "",
                 "app": $0.appName ?? "", "extras": Array(($0.extras ?? [:]).keys)] as [String: Any]
            }
            let info: [String: Any] = [
                "folder": clips.folder.path, "query": clips.query,
                "selected": clips.selected?.title ?? "", "items": list,
                "keyWindow": NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none",
                "firstResponder": NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "none",
                "frontApp": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
                "fieldText": (NSApp.keyWindow?.firstResponder as? NSTextView)?.string ?? "-",
            ]
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: rest))
            }
        case "detect":
            // clip detect <text>: what SecretText makes of it, in the log (the text isn't logged).
            let started = Date()
            let kind = SecretText.detect(rest)
            let ms = Date().timeIntervalSince(started) * 1000
            note("clip detect: \(kind ?? "not a secret") (\(rest.count) characters, \(String(format: "%.1f", ms)) ms, network \(SecretNet.shared == nil ? "missing" : "loaded"))")
        case "clean":
            model.cleanClipboardLink()
        case "cleanlink":
            // A test link given here, so it may be logged.
            let started = Date()
            let result = LinkCleaner.clean(text: rest)
            let ms = Date().timeIntervalSince(started) * 1000
            note("clip cleanlink: \(result.map { "\($0.removed) parts out: \($0.text)" } ?? "unchanged") (\(String(format: "%.2f", ms)) ms)")
        case "cleanitem":
            let list = clips.filtered
            if let index = Int(rest), list.indices.contains(index) { model.copyCleanLink(list[index]) }
        case "notsecret":
            let list = clips.filtered
            if let index = Int(rest), list.indices.contains(index) { clips.markNotSecret(list[index]) }
        case "pin":
            let list = clips.filtered
            if let index = Int(rest), list.indices.contains(index) { clips.togglePin(list[index]) }
        case "paste":
            let list = clips.filtered
            if let index = Int(words.first ?? ""), list.indices.contains(index) {
                model.pasteClip(list[index], plain: words.count > 1)
            }
        case "cmd":
            // ⌘ plus a key code, e.g. 1 for ⌘S, to save a test document.
            // With the ⌘ key down and up around it, or ⌘ stays held.
            guard let code = Int(rest) else { return }
            ClipboardHistory.postCommand(code)
        case "key":
            let codes: [String: CGKeyCode] = ["down": 125, "up": 126, "return": 36, "esc": 53]
            guard let code = codes[rest] else { return }
            postKey(code)
        case "type":
            // US layout key codes for a-z and space, like real typing.
            let letters: [Character: CGKeyCode] = [
                "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
                "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35,
                "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, " ": 49,
            ]
            for character in rest.lowercased() {
                if let code = letters[character] { postKey(code) }
            }
        default:
            break
        }
    }

    private static func colorCommand(_ sub: String, _ rest: String, model: AppModel) async {
        let colors = ColorLibrary.shared
        switch sub {
        case "pick":
            // With a point (global top-left points), click it once the loupe shows.
            model.pickColor(reopen: rest.hasSuffix("reopen"))
            let numbers = rest.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .letters.union(.whitespaces))) }
            guard numbers.count == 2 else { return }
            try? await Task.sleep(nanoseconds: 900_000_000)
            let point = CGPoint(x: numbers[0], y: numbers[1])
            let source = CGEventSource(stateID: .combinedSessionState)
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            try? await Task.sleep(nanoseconds: 300_000_000)
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
        case "esc":
            postKey(53)
        case "input":
            colors.input = rest
        case "select":
            let all = colors.recent + colors.favorites
            if let index = Int(rest), all.indices.contains(index) {
                colors.input = ""
                colors.selection = all[index].color
            }
        case "fav":
            if let index = Int(rest), colors.recent.indices.contains(index) {
                colors.toggleFavorite(colors.recent[index].color)
            }
        case "add":
            if let value = ColorValue(css: rest) { colors.add(value) }
        case "format":
            if let format = ColorFormat(rawValue: rest) { colors.copyFormat = format }
        case "store":
            colors.useFile(rest == "default" ? nil : URL(fileURLWithPath: rest))
        case "state":
            func describe(_ value: ColorValue?) -> [String: Any] {
                guard let value else { return [:] }
                var info: [String: Any] = ["name": value.name, "outsideSRGB": value.isOutsideSRGB]
                for format in ColorFormat.allCases { info[format.rawValue] = format.string(for: value) }
                return info
            }
            let info: [String: Any] = [
                "input": colors.input, "typed": describe(colors.typed), "current": describe(colors.current),
                "recent": colors.recent.map { $0.color.hex }, "favorites": colors.favorites.map { $0.color.hex },
                "copyFormat": colors.copyFormat.rawValue, "file": colors.fileURL.path,
                "clipboard": NSPasteboard.general.string(forType: .string) ?? "",
            ]
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: rest))
            }
        default:
            break
        }
    }

    private static func postKey(_ code: CGKeyCode) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.setIntegerValueField(.keyboardEventKeyboardType, value: Int64(LMGetKbdType()))
            event?.post(tap: .cghidEventTap)
        }
    }

    private static func brightnessCommand(_ sub: String, _ rest: String, model: AppModel) async {
        let brightness = model.brightness
        let words = rest.split(separator: " ").map(String.init)
        switch sub {
        case "get":
            await brightness.refresh()
            let list = brightness.screens.map {
                ["id": Int($0.id), "name": $0.name, "builtIn": $0.isBuiltIn,
                 "value": $0.value ?? -1, "canControl": $0.canControl] as [String: Any]
            }
            let info: [String: Any] = ["screens": list, "keysOn": brightness.keysOn]
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: rest))
            }
        case "set":
            guard words.count == 2, let value = Double(words[1]) else { return }
            if brightness.screens.isEmpty { await brightness.refresh() }
            let builtIn = words[0] == "builtin"
            if let screen = brightness.screens.first(where: { $0.isBuiltIn == builtIn }) {
                brightness.set(value, for: screen.id)
            }
        case "keys":
            brightness.setKeysOn(rest == "on")
        case "key":
            BrightnessKeys.post(up: rest == "up")
        default:
            break
        }
    }

    /// `permissions reset` (forget the first launch and answers),
    /// `permissions setup` (the first-launch panel), `permissions step <n>`
    /// (0 welcome, 1-5 a permission, 6 the summary), `permissions need
    /// <names,comma separated> [reason]`, `permissions ask <name>` (the real
    /// request), `permissions state <json path>`, `permissions again
    /// [names,comma separated]` (the setup as after macOS turned them off;
    /// all four unless named).
    private static func permissionsCommand(_ sub: String, _ rest: String, model: AppModel) {
        let perms = Permissions.shared
        switch sub {
        case "reset":
            perms.resetForTesting()
        case "setup", "step":
            perms.clearFlags()
            perms.setupStep = sub == "step" ? (Int(rest) ?? 0) : 0
            perms.setupMode = true
            model.closeEddehBar()
            model.go(.permissions)
            model.openPopover()
        case "again":
            let list = rest.split(separator: ",").compactMap { Permission(rawValue: String($0)) }
            perms.clearFlags()
            perms.startSetup(list, again: true)
            model.closeEddehBar()
            model.go(.permissions)
            model.openPopover()
        case "need":
            let words = rest.split(separator: " ", maxSplits: 1).map(String.init)
            let list = (words.first ?? "").split(separator: ",").compactMap { Permission(rawValue: String($0)) }
            model.needs(list, reason: words.count > 1 ? words[1] : "Debug needs these.")
        case "ask":
            if let permission = Permission(rawValue: rest) { perms.request(permission) }
        case "state":
            perms.refresh()
            var info: [String: Any] = [:]
            for permission in Permission.allCases {
                info[permission.rawValue] = "\(perms.state(permission))"
            }
            info["setupMode"] = perms.setupMode
            info["setupStep"] = perms.setupStep
            info["setupDone"] = perms.setupDone
            info["setupList"] = perms.setupList.map(\.rawValue)
            info["setupAgain"] = perms.setupAgain
            info["signatureChanged"] = perms.signatureChanged
            info["flagged"] = perms.flagged.map(\.rawValue).sorted()
            info["route"] = model.route.key
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: rest))
            }
        default:
            break
        }
    }

    private static func state(model: AppModel, to path: String) {
        let apps = model.menuApps
        let info: [String: Any] = [
            "screenRecording": CGPreflightScreenCaptureAccess(),
            "accessibility": ClickThrough.isAllowed,
            "tidyOn": model.tidy.isOn,
            "copies": apps.items.map(\.id),
            "changed": Array(apps.changed),
            "menuBarAppearance": model.tidy.menuBarAppearance,
            "all": apps.allItems.map { "\($0.id) \($0.name)=\(apps.placement(of: $0).rawValue)" },
            "images": Array(apps.images.keys),
            "tools": ToolCatalog.enabled.map(\.id.rawValue),
            "home": model.homeLayout.rawValue,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}
