let app = NSApplication.shared
let controller = Teleprompter()
app.delegate = controller
DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
    let panel = app.windows.first(where: { $0 is GlassPanel && $0.title != "Teleprompter Settings" })!
    let settings = app.windows.first(where: { $0.title == "Teleprompter Settings" })!
    func allViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(allViews) }
    let views = allViews(panel.contentView!)
    let buttons = views.compactMap { $0 as? KeyboardButton }
    let play = buttons.first(where: { $0.toolTip?.hasPrefix("Play") == true })!
    let backward = buttons.first(where: { $0.toolTip?.hasPrefix("Backward") == true })!
    let forward = buttons.first(where: { $0.toolTip?.hasPrefix("Forward") == true })!
    let hide = buttons.first(where: { $0.toolTip?.hasPrefix("Hide") == true })!
    let gear = buttons.first(where: { $0.toolTip?.hasPrefix("Settings") == true })!
    let text = views.compactMap { $0 as? PromptTextView }.first!
    let scroll = views.compactMap { $0 as? NSScrollView }.first!
    func key(_ code: Int, _ chars: String, flags: NSEvent.ModifierFlags = [], in window: NSWindow? = nil) {
        let target = window ?? panel
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                    timestamp: 0, windowNumber: target.windowNumber, context: nil,
                                    characters: chars, charactersIgnoringModifiers: chars,
                                    isARepeat: false, keyCode: UInt16(code))!
        target.sendEvent(event)
    }
    precondition(buttons.count == 5 && !views.contains(where: { $0 is NSSlider }))
    precondition(buttons.allSatisfy { $0.focusRingType == .none })
    let originalFrame = panel.frame
    panel.setContentSize(NSSize(width: panel.minSize.width, height: 300))
    panel.contentView?.layoutSubtreeIfNeeded()
    let expectedShortcuts = ["⌃⌥↑", "⌃⌥Space", "⌃⌥↓", "⌃⌥H", "⌃⌥,"]
    let shortcutControls: [NSView] = [backward, play, forward, hide, gear]
    for (control, shortcut) in zip(shortcutControls, expectedShortcuts) {
        let group = control.superview as! NSStackView
        let label = group.arrangedSubviews.compactMap { $0 as? NSTextField }.first!
        precondition(label.stringValue == shortcut && !label.isHidden)
        precondition(label.frame.width >= label.intrinsicContentSize.width - 1, "Shortcut must be fully visible")
        let frame = group.convert(group.bounds, to: panel.contentView)
        precondition(frame.minX >= 0 && frame.maxX <= panel.contentView!.bounds.width,
                     "Shortcut group must fit at minimum window width")
    }
    let controls: [NSView] = [backward, play, forward, hide, gear]
    precondition(panel.makeFirstResponder(backward))
    for expected in controls.dropFirst() + [backward] {
        key(kVK_Tab, "\t")
        precondition(panel.firstResponder === expected)
    }
    key(kVK_Tab, "\t", flags: .shift)
    precondition(panel.firstResponder === gear)

    let originalScript = text.string
    text.string = Array(repeating: "This is a test paragraph for page navigation.", count: 100).joined(separator: "\n")
    panel.contentView?.layoutSubtreeIfNeeded()
    text.layoutManager?.ensureLayout(for: text.textContainer!)
    scroll.contentView.scroll(to: .zero)
    backward.performClick(nil)
    precondition(scroll.contentView.bounds.origin.y == 0)
    let page = scroll.contentView.bounds.height
    forward.performClick(nil)
    precondition(abs(scroll.contentView.bounds.origin.y - page) < 1, "Forward must advance one visible page")
    hotKeyAction?(HotKey.backward.rawValue)
    precondition(scroll.contentView.bounds.origin.y < 1)
    panel.makeFirstResponder(play)
    let readyImage = play.image
    key(kVK_Return, "\r")
    precondition(play.image !== readyImage)
    hotKeyAction?(HotKey.forward.rawValue)
    let afterSeek = scroll.contentView.bounds.origin.y
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
    precondition(scroll.contentView.bounds.origin.y >= afterSeek, "Playback must continue from the seek position")
    key(kVK_Space, " ")
    let end = max(0, text.frame.height - scroll.contentView.bounds.height)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: end))
    forward.performClick(nil)
    precondition(abs(scroll.contentView.bounds.origin.y - end) < 1, "Forward must clamp to the script end")
    text.string = originalScript
    controller.perform(NSSelectorFromString("rewind"))

    gear.performClick(nil)
    precondition(settings.isVisible && settings.sharingType == .none)
    let settingsViews = allViews(settings.contentView!)
    let sliders = settingsViews.compactMap { $0 as? KeyboardSlider }
    let settingsButtons = settingsViews.compactMap { $0 as? KeyboardButton }
    let edit = settingsButtons.first(where: { $0.toolTip?.hasPrefix("Edit") == true })!
    let restart = settingsButtons.first(where: { $0.toolTip?.hasPrefix("Back") == true })!
    let done = settingsButtons.first(where: { $0.toolTip?.hasPrefix("Close") == true })!
    precondition(sliders.count == 3)
    precondition(sliders.allSatisfy { $0.focusRingType == .none })
    precondition(settingsButtons.allSatisfy { $0.focusRingType == .none })
    let settingsControls: [NSView] = [edit] + sliders + [restart, done]
    for expected in settingsControls.dropFirst() + [edit] {
        key(kVK_Tab, "\t", in: settings)
        precondition(settings.firstResponder === expected)
    }
    for slider in sliders {
        let previous = slider.doubleValue
        slider.doubleValue = (slider.minValue + slider.maxValue) / 2
        let baseline = slider.doubleValue
        settings.makeFirstResponder(slider)
        key(kVK_RightArrow, "\u{F703}", in: settings)
        precondition(abs(slider.doubleValue - baseline - slider.keyboardStep) < 0.0001)
        slider.doubleValue = slider.maxValue
        key(kVK_RightArrow, "\u{F703}", in: settings)
        precondition(slider.doubleValue == slider.maxValue)
        slider.doubleValue = previous
        slider.sendAction(slider.action, to: slider.target)
    }
    edit.performClick(nil)
    precondition(!settings.isVisible && text.isEditable && panel.firstResponder === text)
    key(kVK_Tab, "\t")
    precondition(panel.firstResponder === backward)
    key(kVK_Tab, "\t", flags: .shift)
    precondition(panel.firstResponder === text)
    hotKeyAction?(HotKey.toggleEdit.rawValue)
    precondition(!text.isEditable && panel.firstResponder === play)
    hotKeyAction?(HotKey.settings.rawValue)
    precondition(settings.isVisible)
    done.performClick(nil)
    precondition(!settings.isVisible && panel.firstResponder === play)
    key(kVK_Escape, "\u{1B}")
    precondition(!panel.isVisible)
    hotKeyAction?(HotKey.toggleVisible.rawValue)
    precondition(panel.isVisible && panel.firstResponder === play)
    panel.setFrame(originalFrame, display: true)
    print("PASS: visible shortcut labels at minimum width, page movement and bounds, seeking during playback, keyboard loops, Settings controls, editing, hide/show")
    app.terminate(nil)
}
app.run()
