#if DEBUG
import SwiftUI

/// Verification hooks, active only together with `--demo`: `--panel-window` shows the menu bar panel in an ordinary
/// window, `-panelState signedOut|loading|error|stale|empty|many` fakes a state, `-panelKeys down,down,return` types
/// into that window, and `-panelShot name` has the app draw its windows and status item image into PNG files
/// (no screen recording permission needed, but window materials come out flat) and prints their paths.
enum MenuBarDebug {
    private static var ran = false
    private static var window: NSWindow?

    private static var arguments: [String] { ProcessInfo.processInfo.arguments }
    private static var isDemo: Bool { arguments.contains("--demo") }

    static func override(_ snapshot: MenuSnapshot) -> MenuSnapshot {
        guard isDemo, let state = UserDefaults.standard.string(forKey: "panelState") else { return snapshot }
        var result = snapshot
        switch state {
        case "signedOut": result = MenuSnapshot()
        case "loading": result = MenuSnapshot(isSignedIn: true, isLoading: true)
        case "error":
            result = MenuSnapshot(isSignedIn: true, viewer: snapshot.viewer,
                                  error: "The Internet connection appears to be offline.")
        case "stale": result.error = "The Internet connection appears to be offline."
        case "empty": result.lists = [:]
        case "many":
            result.lists[.reviewRequested] = (0..<4).flatMap { copy in
                snapshot.items(in: .review).map { item in
                    var clone = WorkItem(id: "\(item.id)-\(copy)", kind: item.kind,
                                         title: "\(item.title), and a much longer title that has to wrap onto a second line")
                    clone.number = item.number + copy * 1000
                    clone.repo = copy < 2 ? item.repo : "acme/a-repository-with-a-very-long-name-\(copy)"
                    clone.ciStatus = item.ciStatus
                    clone.reviewStatus = item.reviewStatus
                    clone.isDraftPR = copy == 3
                    return clone
                }
            }
        default: break
        }
        return result
    }

    static func run(store: AppStore) {
        guard isDemo, !ran else { return }
        ran = true
        guard arguments.contains("--panel-window") else { return }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            let target = makeWindow(store: store)
            try? await Task.sleep(for: .seconds(1))
            for name in (UserDefaults.standard.string(forKey: "panelKeys") ?? "").split(separator: ",") {
                send(String(name), to: target)
                try? await Task.sleep(for: .seconds(0.4))
            }
            try? await Task.sleep(for: .seconds(1))
            if let name = UserDefaults.standard.string(forKey: "panelShot") {
                for window in NSApp.windows where window.isVisible && window.frame.height > 100 {
                    let kind = window === target ? "panel" : window.identifier?.rawValue.hasPrefix("main") == true ? "main" : "other\(window.windowNumber)"
                    save(window.contentView, as: "\(name)-\(kind)")
                }
                let snapshot = store.menuSnapshot
                saveLabel(MenuBarLabel.image(reviews: snapshot.reviewCount, failing: snapshot.failing.count), as: "\(name)-label")
            }
            print("selection \(store.selection) selected \(String(describing: store.selected).prefix(80))")
            fflush(stdout)
        }
    }

    private static func save(_ view: NSView?, as name: String) {
        guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        write(rep, as: name)
    }

    /// Tints the template image roughly as the menu bar would, on a matching strip.
    private static func saveLabel(_ image: NSImage, as name: String) {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let size = NSSize(width: image.size.width + 20, height: 26)
        let tinted = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            (isDark ? NSColor.white : .black).set()
            rect.fill(using: .sourceAtop)
            return true
        }
        let strip = NSImage(size: size, flipped: false) { rect in
            NSColor(white: isDark ? 0.15 : 0.92, alpha: 1).setFill()
            rect.fill()
            tinted.draw(in: NSRect(x: 10, y: 4, width: image.size.width, height: image.size.height))
            return true
        }
        guard let data = strip.tiffRepresentation, let rep = NSBitmapImageRep(data: data) else { return }
        write(rep, as: name)
    }

    private static func write(_ rep: NSBitmapImageRep, as name: String) {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(name).png")
        guard let data = rep.representation(using: .png, properties: [:]), (try? data.write(to: url)) != nil else { return }
        print("shot \(url.path)")
    }

    private static func makeWindow(store: AppStore) -> NSWindow {
        let controller = NSHostingController(rootView: MenuBarView(store: store).tint(Theme.blue)
            .background(Theme.canvas))
        controller.sizingOptions = .preferredContentSize
        let panel = NSWindow(contentViewController: controller)
        panel.styleMask = [.titled, .closable]
        panel.title = "Menu bar panel (debug)"
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
        window = panel
        return panel
    }

    private static func send(_ name: String, to window: NSWindow) {
        let keys: [String: (code: UInt16, characters: Int, command: Bool)] = [
            "up": (126, NSUpArrowFunctionKey, false), "down": (125, NSDownArrowFunctionKey, false),
            "left": (123, NSLeftArrowFunctionKey, false), "right": (124, NSRightArrowFunctionKey, false),
            "return": (36, 13, false), "escape": (53, 27, false),
            "cmd1": (18, 49, true), "cmd2": (19, 50, true), "cmd3": (20, 51, true), "cmd4": (21, 52, true)
        ]
        guard let key = keys[name], let scalar = UnicodeScalar(key.characters) else { return }
        let characters = String(Character(scalar))
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: key.command ? .command : [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil,
                                            characters: characters, charactersIgnoringModifiers: characters,
                                            isARepeat: false, keyCode: key.code) {
                window.sendEvent(event)
            }
        }
    }
}
#endif
