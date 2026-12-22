import Cocoa
import Carbon.HIToolbox

// MARK: - Small helper views

/// Read-only clicks leave the notch-attached panel in place.
final class PromptTextView: NSTextView {
    override func mouseDown(with event: NSEvent) {
        if isEditable { super.mouseDown(with: event) }
    }
    override var acceptsFirstResponder: Bool { isEditable }
}

/// Borderless panel that floats over everything and can still take keyboard input for editing.
final class GlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == UInt16(kVK_Tab),
               event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                if event.modifierFlags.contains(.shift) { selectPreviousKeyView(nil) }
                else { selectNextKeyView(nil) }
                return
            }
            if event.keyCode == UInt16(kVK_Escape) {
                orderOut(nil)
                return
            }
        }
        super.sendEvent(event)
    }
}

final class KeyboardButton: NSButton {
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { isEnabled && !isHidden }

    override func keyDown(with event: NSEvent) {
        if [UInt16(kVK_Space), UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter)].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            performClick(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}

final class KeyboardSlider: NSSlider {
    var keyboardStep: Double = 1
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { isEnabled && !isHidden }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        let direction: Double
        switch Int(event.keyCode) {
        case kVK_RightArrow, kVK_UpArrow: direction = 1
        case kVK_LeftArrow, kVK_DownArrow: direction = -1
        default: super.keyDown(with: event); return
        }
        doubleValue = min(maxValue, max(minValue, doubleValue + direction * keyboardStep))
        sendAction(action, to: target)
    }
}

// MARK: - Global hotkeys (Carbon; no accessibility permission required)

nonisolated(unsafe) var hotKeyAction: ((UInt32) -> Void)?
nonisolated(unsafe) var hotKeyRefs: [EventHotKeyRef?] = []

func installHotKeys(_ keys: [(id: UInt32, code: Int)]) {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
        var hk = EventHotKeyID()
        GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(0x686B_6964 /* 'hkid' */),
                          nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
        let id = hk.id
        DispatchQueue.main.async { hotKeyAction?(id) }
        return noErr
    }, 1, &spec, nil, nil)
    for key in keys {
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(key.code), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: OSType(0x5450_4D54), id: key.id),
                            GetApplicationEventTarget(), 0, &ref)
        hotKeyRefs.append(ref)
    }
}

// MARK: - Controller

enum HotKey: UInt32 {
    case playPause = 1, backward, forward, moreOpaque, moreTransparent, rewind, toggleVisible
    case toggleEdit, largerText, smallerText, settings
}

final class Teleprompter: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    private let defaults = UserDefaults.standard
    private var panel: GlassPanel!
    private var settingsPanel: GlassPanel!
    private var scrollView: NSScrollView!
    private var textView: PromptTextView!
    private var statusItem: NSStatusItem!
    private var textTopConstraint: NSLayoutConstraint!

    private var playButton: NSButton!
    private var editButton: NSButton!
    private var speedSlider: NSSlider!
    private var fontSlider: NSSlider!
    private var opacitySlider: NSSlider!
    private var keyboardControls: [NSView] = []

    private var timer: Timer?
    private var lastTick: CFTimeInterval = 0
    private var position: CGFloat = 0
    private var isAnchoring = false

    private var speed: Double { didSet { defaults.set(speed, forKey: "speed"); speedSlider?.doubleValue = speed } }
    private var fontSize: Double { didSet { defaults.set(fontSize, forKey: "fontSize"); fontSlider?.doubleValue = fontSize; applyStyle() } }
    private var opacity: Double {
        didSet {
            defaults.set(opacity, forKey: "opacity")
            opacitySlider?.doubleValue = opacity
            panel?.alphaValue = CGFloat(opacity)
        }
    }
    private var isPlaying = false
    private var isEditing = false

    static let sample = """
    Welcome to your teleprompter.

    Press Play to start. Backward and Forward move one visible page at a time. \
    Open Settings to edit your script or change speed, text size and transparency.

    Tab and Shift-Tab move between controls. Enter or Space activates buttons; \
    arrow keys adjust sliders in Settings. Escape hides the focused panel. \
    Control-Option-Space plays or pauses, Control-Option-Up/Down moves backward/forward, \
    and Control-Option-H hides or shows the teleprompter.

    This panel drops from the top edge and surrounds the notch. \
    Resize it from the edges. Test screen sharing before presenting: capture apps may not \
    honor the window's capture exclusion setting.
    """

    override init() {
        let d = UserDefaults.standard
        speed = d.object(forKey: "speed") as? Double ?? 45
        fontSize = d.object(forKey: "fontSize") as? Double ?? 32
        opacity = d.object(forKey: "opacity") as? Double ?? 0.85
        super.init()
    }

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        buildMenus()
        buildPanel()
        buildSettings()
        buildStatusItem()
        applyStyle()
        updateInsets()
        showPanel()

        hotKeyAction = { [weak self] id in self?.handleHotKey(id) }
        installHotKeys([
            (HotKey.playPause.rawValue, kVK_Space),
            (HotKey.backward.rawValue, kVK_UpArrow),
            (HotKey.forward.rawValue, kVK_DownArrow),
            (HotKey.moreOpaque.rawValue, kVK_RightArrow),
            (HotKey.moreTransparent.rawValue, kVK_LeftArrow),
            (HotKey.rewind.rawValue, kVK_ANSI_R),
            (HotKey.toggleVisible.rawValue, kVK_ANSI_H),
            (HotKey.toggleEdit.rawValue, kVK_ANSI_E),
            (HotKey.largerText.rawValue, kVK_ANSI_Equal),
            (HotKey.smallerText.rawValue, kVK_ANSI_Minus),
            (HotKey.settings.rawValue, kVK_ANSI_Comma),
        ])
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Window

    private func buildPanel() {
        panel = GlassPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
                           styleMask: [.borderless, .resizable, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.minSize = NSSize(width: 360, height: 180)
        panel.autorecalculatesKeyViewLoop = false
        // Capture apps may not honor this setting.
        panel.sharingType = .none
        panel.alphaValue = CGFloat(opacity)

        let content = buildContent()
        panel.contentView = makeGlass(wrapping: content)
        updateKeyboardLoop()

        panel.setFrameUsingName("TeleprompterPanel")
        anchorPanel()
        panel.setFrameAutosaveName("TeleprompterPanel")

        NotificationCenter.default.addObserver(self, selector: #selector(panelResized),
                                               name: NSWindow.didResizeNotification, object: panel)
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private var anchorScreen: NSScreen? {
        NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func anchorPanel() {
        guard !isAnchoring, let screen = anchorScreen else { return }
        isAnchoring = true
        defer { isAnchoring = false }
        let top = screen.frame.maxY
        textTopConstraint.constant = screen.safeAreaInsets.top + 8
        let width = min(max(panel.frame.width, panel.minSize.width), screen.frame.width)
        let height = min(max(panel.frame.height, panel.minSize.height), top - screen.visibleFrame.minY)
        panel.setFrame(NSRect(x: screen.frame.midX - width / 2, y: top - height,
                              width: width, height: height), display: panel.isVisible)
    }

    private func showPanel() {
        anchorPanel()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(isEditing ? textView : playButton)
        panel.contentView?.layoutSubtreeIfNeeded()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let background = panel.contentView?.subviews.first else { return }
        background.wantsLayer = true
        let drop = CABasicAnimation(keyPath: "transform.translation.y")
        drop.fromValue = panel.frame.height
        drop.toValue = 0
        drop.duration = 0.32
        drop.timingFunction = CAMediaTimingFunction(name: .easeOut)
        background.layer?.add(drop, forKey: "notchDrop")
    }

    @objc private func screenParametersChanged() {
        anchorPanel()
        updateInsets()
    }

    private func makeGlass(wrapping content: NSView) -> NSView {
        let roundedContainer = NSView()
        roundedContainer.wantsLayer = true
        roundedContainer.layer?.cornerRadius = 24
        roundedContainer.layer?.masksToBounds = true

        let background: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 24
            glass.tintColor = NSColor.black.withAlphaComponent(0.30)
            glass.contentView = content
            background = glass
        } else {
            let blur = NSVisualEffectView()
            blur.material = .hudWindow
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = 24
            blur.layer?.masksToBounds = true
            blur.layer?.borderWidth = 0.5
            blur.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
            content.translatesAutoresizingMaskIntoConstraints = false
            blur.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
                content.topAnchor.constraint(equalTo: blur.topAnchor),
                content.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
            ])
            background = blur
        }

        background.translatesAutoresizingMaskIntoConstraints = false
        roundedContainer.addSubview(background)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: roundedContainer.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: roundedContainer.trailingAnchor),
            background.topAnchor.constraint(equalTo: roundedContainer.topAnchor),
            background.bottomAnchor.constraint(equalTo: roundedContainer.bottomAnchor),
        ])
        return roundedContainer
    }

    private func buildContent() -> NSView {
        let root = NSView()

        textView = PromptTextView()
        textView.delegate = self
        textView.isRichText = false
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = false
        textView.insertionPointColor = .white
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 28, height: 40)
        textView.string = defaults.string(forKey: "script") ?? Self.sample

        scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = textView
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.postsFrameChangedNotifications = true

        let bar = buildControlBar()
        bar.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(scrollView)
        root.addSubview(bar)
        textTopConstraint = scrollView.topAnchor.constraint(equalTo: root.topAnchor, constant: 8)
        NSLayoutConstraint.activate([
            textTopConstraint,
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: 64),
        ])
        return root
    }

    private func buildControlBar() -> NSView {
        playButton = iconButton("play.fill", tip: "Play / Pause  (⌃⌥Space)", action: #selector(togglePlay))
        let backward = iconButton("backward.fill", tip: "Backward one page  (⌃⌥↑)", action: #selector(backwardPage))
        let forward = iconButton("forward.fill", tip: "Forward one page  (⌃⌥↓)", action: #selector(forwardPage))
        let hide = iconButton("xmark", tip: "Hide  (⌃⌥H to show/hide)", action: #selector(hidePanel))
        let settings = iconButton("gearshape", tip: "Settings  (⌃⌥,)", action: #selector(showSettings))
        keyboardControls = [backward, playButton, forward, hide, settings]
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [
            shortcutGroup(backward, shortcut: "⌃⌥↑"),
            shortcutGroup(playButton, shortcut: "⌃⌥Space"),
            shortcutGroup(forward, shortcut: "⌃⌥↓"),
            spacer,
            shortcutGroup(hide, shortcut: "⌃⌥H"),
            shortcutGroup(settings, shortcut: "⌃⌥,"),
        ])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 12
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 6, right: 16)
        bar.setHuggingPriority(.defaultLow, for: .horizontal)
        return bar
    }

    private func shortcutGroup(_ control: NSView, shortcut: String) -> NSView {
        let label = NSTextField(labelWithString: shortcut)
        label.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.85)
        label.alignment = .center
        let stack = NSStackView(views: [control, label])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        return stack
    }

    private func buildSettings() {
        settingsPanel = GlassPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                                   styleMask: [.titled, .closable, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        settingsPanel.title = "Teleprompter Settings"
        settingsPanel.appearance = NSAppearance(named: .darkAqua)
        settingsPanel.level = .screenSaver
        settingsPanel.hidesOnDeactivate = false
        settingsPanel.isReleasedWhenClosed = false
        settingsPanel.sharingType = .none
        settingsPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        settingsPanel.autorecalculatesKeyViewLoop = false

        editButton = settingsButton("Edit script", tip: "Edit script / Done  (⌃⌥E)", action: #selector(toggleEdit))
        let restart = settingsButton("Back to top", tip: "Back to top  (⌃⌥R)", action: #selector(rewind))
        let close = settingsButton("Done", tip: "Close Settings  (Escape)", action: #selector(closeSettings))
        speedSlider = slider(min: 10, max: 200, value: speed, step: 10, tip: "Scroll speed", action: #selector(speedChanged))
        fontSlider = slider(min: 18, max: 96, value: fontSize, step: 2, tip: "Text size  (⌃⌥− / ⌃⌥=)", action: #selector(fontChanged))
        opacitySlider = slider(min: 0.2, max: 1.0, value: opacity, step: 0.1, tip: "Transparency  (⌃⌥← / ⌃⌥→)", action: #selector(opacityChanged))
        let stack = NSStackView(views: [
            editButton, settingsRow("Speed", speedSlider),
            settingsRow("Text size", fontSlider), settingsRow("Opacity", opacitySlider), restart, close,
        ])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16),
        ])
        settingsPanel.contentView = content
        let controls: [NSView] = [editButton, speedSlider, fontSlider, opacitySlider, restart, close]
        for (index, control) in controls.enumerated() {
            control.nextKeyView = controls[(index + 1) % controls.count]
        }
        settingsPanel.initialFirstResponder = editButton
    }

    private func settingsButton(_ title: String, tip: String, action: Selector) -> NSButton {
        let button = KeyboardButton(title: title, target: self, action: action)
        button.focusRingType = .none
        button.bezelStyle = .rounded
        button.toolTip = tip
        button.setAccessibilityLabel(tip)
        return button
    }

    private func updateKeyboardLoop() {
        textView.nextKeyView = nil
        var controls = keyboardControls
        if isEditing { controls.append(textView) }
        for (index, control) in controls.enumerated() {
            control.nextKeyView = controls[(index + 1) % controls.count]
        }
        panel.initialFirstResponder = playButton
    }

    private func iconButton(_ symbol: String, tip: String, action: Selector) -> NSButton {
        let b = KeyboardButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!,
                         target: self, action: action)
        b.isBordered = false
        b.focusRingType = .none
        b.contentTintColor = .white
        b.toolTip = tip
        b.imageScaling = .scaleProportionallyUpOrDown
        b.setAccessibilityLabel(tip)
        b.widthAnchor.constraint(equalToConstant: 28).isActive = true
        b.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return b
    }

    private func slider(min: Double, max: Double, value: Double, step: Double, tip: String, action: Selector) -> NSSlider {
        let s = KeyboardSlider(value: value, minValue: min, maxValue: max, target: self, action: action)
        s.keyboardStep = step
        s.controlSize = .small
        s.focusRingType = .none
        s.toolTip = tip
        s.setAccessibilityLabel(tip)
        s.widthAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        return s
    }

    private func settingsRow(_ title: String, _ slider: NSSlider) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 90).isActive = true
        let g = NSStackView(views: [label, slider])
        g.orientation = .horizontal
        g.alignment = .centerY
        g.spacing = 12
        return g
    }

    // MARK: Status item & menus

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: "Teleprompter")
        let menu = NSMenu()
        menu.addItem(withTitle: "Show / Hide  (⌃⌥H)", action: #selector(toggleVisible), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Play / Pause  (⌃⌥Space)", action: #selector(togglePlay), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Backward One Page  (⌃⌥↑)", action: #selector(backwardPage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Forward One Page  (⌃⌥↓)", action: #selector(forwardPage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…  (⌃⌥,)", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Teleprompter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    private func buildMenus() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Quit Teleprompter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit"); editItem.submenu = edit
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
    }

    // MARK: Actions

    @objc private func togglePlay() { isPlaying ? pause() : play() }
    @objc private func speedChanged(_ s: NSSlider) { speed = s.doubleValue }
    @objc private func fontChanged(_ s: NSSlider) { fontSize = s.doubleValue }
    @objc private func opacityChanged(_ s: NSSlider) { opacity = s.doubleValue }
    @objc private func showSettings() {
        if !settingsPanel.isVisible { settingsPanel.center() }
        settingsPanel.makeKeyAndOrderFront(nil)
        settingsPanel.makeFirstResponder(editButton)
    }
    @objc private func closeSettings() {
        settingsPanel.orderOut(nil)
        if panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(playButton)
        }
    }
    @objc private func backwardPage() { seekPage(-1) }
    @objc private func forwardPage() { seekPage(1) }

    private func seekPage(_ direction: CGFloat) {
        panel.contentView?.layoutSubtreeIfNeeded()
        scrollTo(scrollView.contentView.bounds.origin.y + direction * scrollView.contentView.bounds.height)
        position = scrollView.contentView.bounds.origin.y
    }
    @objc private func hidePanel() {
        panel.contentView?.subviews.first?.layer?.removeAnimation(forKey: "notchDrop")
        panel.orderOut(nil)
    }

    @objc private func toggleVisible() {
        if panel.isVisible { hidePanel() } else { showPanel() }
    }

    @objc private func centerPanel() {
        if panel.isVisible { anchorPanel() } else { showPanel() }
    }

    @objc private func rewind() {
        position = 0
        scrollTo(0)
    }

    @objc private func toggleEdit() {
        isEditing.toggle()
        if isEditing { pause() }
        textView.isEditable = isEditing
        textView.isSelectable = isEditing
        editButton.image = NSImage(systemSymbolName: isEditing ? "checkmark" : "pencil", accessibilityDescription: nil)
        editButton.title = isEditing ? "Done editing" : "Edit script"
        editButton.toolTip = isEditing ? "Done editing  (⌃⌥E)" : "Edit script  (⌃⌥E)"
        editButton.setAccessibilityLabel(editButton.toolTip)
        updateKeyboardLoop()
        if isEditing {
            settingsPanel.orderOut(nil)
            if !panel.isVisible { showPanel() }
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(textView)
        } else {
            panel.makeFirstResponder(playButton)
        }
    }

    private func handleHotKey(_ id: UInt32) {
        guard let key = HotKey(rawValue: id) else { return }
        switch key {
        case .playPause: togglePlay()
        case .backward: backwardPage()
        case .forward: forwardPage()
        case .moreOpaque: opacity = min(1.0, opacity + 0.1)
        case .moreTransparent: opacity = max(0.2, opacity - 0.1)
        case .rewind: rewind()
        case .toggleVisible: toggleVisible()
        case .toggleEdit: toggleEdit()
        case .largerText: fontSize = min(96, fontSize + 2)
        case .smallerText: fontSize = max(18, fontSize - 2)
        case .settings: showSettings()
        }
    }

    // MARK: Scrolling

    private var maxScroll: CGFloat {
        max(0, (textView.frame.height) - scrollView.contentView.bounds.height)
    }

    private func scrollTo(_ y: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), maxScroll)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func play() {
        if isEditing { toggleEdit() }
        isPlaying = true
        position = scrollView.contentView.bounds.origin.y
        if position >= maxScroll - 1 { position = 0 }
        playButton.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: nil)
        lastTick = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func pause() {
        isPlaying = false
        timer?.invalidate()
        timer = nil
        playButton?.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = now - lastTick
        lastTick = now
        position += CGFloat(speed * dt)
        if position >= maxScroll {
            position = maxScroll
            pause()
        }
        scrollTo(position)
    }

    // MARK: Text styling

    private func applyStyle() {
        guard let textView else { return }
        let para = NSMutableParagraphStyle()
        para.lineSpacing = fontSize * 0.25
        para.alignment = .center
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: CGFloat(fontSize), weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: para,
            .shadow: shadow,
        ]
        textView.typingAttributes = attrs
        textView.textStorage?.setAttributes(attrs, range: NSRange(location: 0, length: textView.textStorage?.length ?? 0))
    }

    /// Keeps the first and last lines able to reach the reading area.
    private func updateInsets() {
        let h = scrollView.bounds.height
        guard h > 0 else { return }
        textView.textContainerInset = NSSize(width: 28, height: max(30, h * 0.38))
    }

    @objc private func panelResized() {
        anchorPanel()
        updateInsets()
    }

    func textDidChange(_ notification: Notification) {
        applyStyle()
        defaults.set(textView.string, forKey: "script")
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let controller = Teleprompter()
app.delegate = controller
app.run()
