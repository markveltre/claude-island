import AppKit
import Carbon.HIToolbox
import SwiftUI
import IslandCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?
    let model = AppModel()
    private var controller: IslandController?
    private var statusItem: NSStatusItem?
    private let quick = HotKey(keyCode: QuickKey.keyCode, modifiers: QuickKey.modifiers, id: 2)

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        let c = IslandController(model: model)
        controller = c
        c.show()
        quick.onPress = { [weak self] in self?.model.quickKey() }
        quick.isEnabled = true
        if quick.lastStatus != noErr {
            model.quickKeyUnavailable = true
            IslandLog.write("quick key \(QuickKey.display) unavailable (RegisterEventHotKey status \(quick.lastStatus))")
        } else {
            IslandLog.write("quick key \(QuickKey.display) registered")
        }
        Updates.shared.start()   // before the menu: it decides whether "Check for Updates…" is enabled
        setUpStatusItem()
        Connect.refreshHookIfNeeded()
        Quiet.requestFocusAccess()
        // Before the tour marks this Mac as onboarded: an install from before 1.0.4 has no last-seen version.
        let existing = AppPaths.defaults.object(forKey: OnboardingGate.shownKey) as? Bool == true
            || Connect.status().hasInstall || OnboardingGate.hasUsageData(support: AppPaths.support)
        model.whatsNewOnLaunch(existingInstall: existing)
        OnboardingWindow.showOnLaunchIfNeeded()
        Updates.shared.gate = { [weak self] in self?.model.updateInstallGate() ?? UpdateInstallGate(
            collapsed: false, windowOpen: false, celebrating: false, secondsSinceBusy: nil, userIdleSeconds: 0) }
        // Scriptable expand/collapse for demos and screenshots:
        //   swift -e 'import Foundation; DistributedNotificationCenter.default().postNotificationName(.init("com.markveltre.ClaudeIsland.expand"), object: nil)'
        let dnc = DistributedNotificationCenter.default()
        // Scriptable mute for tests: object "oneHour" / "untilTomorrow" / "off".
        dnc.addObserver(forName: .init("com.markveltre.ClaudeIsland.mute"), object: nil, queue: .main) { [weak self] n in
            let o = (n.object as? String).flatMap(Mute.Option.init(rawValue:))
            MainActor.assumeIsolated { self?.model.mute(o) }
        }
        for (name, mode) in [("expand", IslandMode.expanded), ("collapse", .collapsed)] {
            dnc.addObserver(forName: .init("com.markveltre.ClaudeIsland.\(name)"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.setMode(mode) }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = item.button {
            b.image = NSImage(systemSymbolName: "circle.hexagongrid.fill", accessibilityDescription: "Claude Island")
            b.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Sessions", action: #selector(showSessions), keyEquivalent: "").target = self
        if model.quickKeyUnavailable {
            let note = menu.addItem(withTitle: "Shortcut \(QuickKey.display) unavailable", action: nil, keyEquivalent: "")
            note.isEnabled = false
        } else {
            // Shows the shortcut natively at the right edge; the hot key itself does the work.
            let jump = menu.addItem(withTitle: "Jump to What Needs You", action: #selector(quickFromMenu), keyEquivalent: " ")
            jump.keyEquivalentModifierMask = [.control, .option]
            jump.target = self
        }
        let muteItem = menu.addItem(withTitle: "Mute", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.delegate = self
        muteItem.submenu = sub
        self.muteItem = muteItem
        menu.delegate = self
        menu.addItem(.separator())
        let trick = menu.addItem(withTitle: "Do a Trick", action: #selector(trickFromMenu), keyEquivalent: "")
        trick.target = self
        trickItem = trick
        menu.addItem(withTitle: "Wardrobe and Moves\u{2026}", action: #selector(wardrobeFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show Tutorial\u{2026}", action: #selector(tutorialFromMenu), keyEquivalent: "").target = self
        let connect = menu.addItem(withTitle: "Connect to Claude Code\u{2026}", action: #selector(connectFromMenu), keyEquivalent: "")
        connect.target = self
        connectItem = connect
        menu.addItem(.separator())
        menu.addItem(withTitle: "What's New\u{2026}", action: #selector(whatsNewFromMenu), keyEquivalent: "").target = self
        let updates = menu.addItem(withTitle: Updates.shared.menuTitle, action: Updates.shared.enabled ? #selector(updatesFromMenu) : nil, keyEquivalent: "")
        updates.target = self
        if !Updates.shared.enabled { updates.toolTip = Updates.shared.disabledHelp }
        if Updates.shared.enabled {   // public builds only: local builds never update
            let auto = menu.addItem(withTitle: "Install Updates Automatically", action: #selector(toggleAutoUpdate), keyEquivalent: "")
            auto.target = self
            autoItem = auto
        }
        menu.addItem(withTitle: "About Claude Island", action: #selector(aboutFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: ShareApp.menuTitle, action: #selector(shareFromMenu), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Claude Island", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func showSessions() { model.setMode(.expanded) }
    @objc private func shareFromMenu() { share() }
    @objc private func wardrobeFromMenu() { WardrobeWindow.show() }
    private var trickItem: NSMenuItem?
    @objc private func trickFromMenu() { model.doTrick() }
    @objc private func quickFromMenu() { model.quickKey() }
    @objc private func tutorialFromMenu() { OnboardingWindow.show() }
    @objc private func updatesFromMenu() { Updates.shared.checkForUpdates() }
    @objc private func whatsNewFromMenu() { model.showWhatsNewFromMenu() }
    private var autoItem: NSMenuItem?
    @objc private func toggleAutoUpdate() { Updates.shared.automatic.toggle() }
    @objc private func aboutFromMenu() { AppDelegate.showAbout() }
    private var connectItem: NSMenuItem?
    @objc private func connectFromMenu() {
        if Connect.status().isConnected { Connect.confirmDisconnect() } else { OnboardingWindow.show(start: .connect) }
    }

    /// Standard About panel with the unofficial disclaimer and the repo link.
    static func showAbout() {
        let credits = NSMutableAttributedString(string: AppInfo.disclaimer + "\n\n", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        credits.append(NSAttributedString(string: "github.com/markveltre/claude-island", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .link: AppInfo.repoURL,
        ]))
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        credits.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: credits.length))
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationName: "Claude Island (unofficial)"])
    }
    private var muteItem: NSMenuItem?
    @objc private func muteHour() { model.mute(.oneHour) }
    @objc private func muteTomorrow() { model.mute(.untilTomorrow) }
    @objc private func unmute() { model.mute(nil) }

    /// Rebuilds the Mute submenu (and its title) each time a menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        autoItem?.state = Updates.shared.automatic ? .on : .off
        // Clawd is on the island only while there are chats, and stays still with Reduce Motion.
        let canTrick = model.layout.showTop && !AppModel.reduceMotion
        trickItem?.action = canTrick ? #selector(trickFromMenu) : nil
        trickItem?.toolTip = canTrick ? nil : AppModel.reduceMotion ? "Reduce Motion is on in System Settings" : "Clawd appears once a chat is open"
        if menu === statusItem?.menu, let c = connectItem {
            let st = Connect.status()
            c.title = st.isConnected ? "Disconnect from Claude Code" : (st.hasInstall ? "Repair Claude Code Connection\u{2026}" : "Connect to Claude Code\u{2026}")
        }
        guard let item = muteItem else { return }
        item.title = model.muteLabel
        guard menu === item.submenu else { return }
        menu.removeAllItems()
        let now = Date()
        menu.addItem(withTitle: Mute.title(.oneHour, now: now), action: #selector(muteHour), keyEquivalent: "").target = self
        menu.addItem(withTitle: Mute.title(.untilTomorrow, now: now), action: #selector(muteTomorrow), keyEquivalent: "").target = self
        let off = menu.addItem(withTitle: Mute.title(nil, now: now), action: model.isMuted ? #selector(unmute) : nil, keyEquivalent: "")
        off.target = self
    }

    func share() {
        ShareApp.shared.share(from: statusItem?.button)
    }
}
