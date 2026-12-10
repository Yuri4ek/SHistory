import Cocoa
import Carbon

final class Palette: NSPanel {
    var move: (Int) -> Void = { _ in }
    var insert: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, [kVK_UpArrow, kVK_DownArrow, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape].contains(Int(event.keyCode)) {
            keyDown(with: event)
        } else { super.sendEvent(event) }
    }
    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_UpArrow: move(-1)
        case kVK_DownArrow: move(1)
        case kVK_Return, kVK_ANSI_KeypadEnter: if !event.isARepeat { insert() }
        case kVK_Escape: orderOut(nil)
        default: super.keyDown(with: event)
        }
    }
    override func resignKey() { super.resignKey(); orderOut(nil) }
}

final class Card: NSView {
    let caption = NSTextField(labelWithString: "")
    let lineCount = NSTextField(labelWithString: "")
    let body = NSTextField(wrappingLabelWithString: "")
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        caption.alignment = .center
        caption.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        caption.textColor = .secondaryLabelColor
        lineCount.alignment = .right
        lineCount.font = .systemFont(ofSize: 11, weight: .medium)
        lineCount.textColor = .secondaryLabelColor
        body.alignment = .center
        body.font = .systemFont(ofSize: 17, weight: .medium)
        body.maximumNumberOfLines = 3
        body.cell?.usesSingleLineMode = false
        body.cell?.wraps = true
        body.lineBreakMode = .byWordWrapping
        body.cell?.truncatesLastVisibleLine = true
        for view in [caption, lineCount, body] { addSubview(view) }
        caption.frame = NSRect(x: 132, y: 75, width: 108, height: 19)
        lineCount.frame = NSRect(x: 244, y: 77, width: 114, height: 15)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    func setPreview(_ text: String) {
        body.stringValue = text
        let area = NSRect(x: 14, y: 5, width: bounds.width - 28, height: 67)
        let measured = body.cell?.cellSize(forBounds: area).height ?? area.height
        let height = min(area.height, ceil(measured))
        body.frame = NSRect(x: area.minX, y: floor(area.midY - height / 2), width: area.width, height: height)
    }
    required init?(coder: NSCoder) { nil }

}

final class HistoryApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let board = NSPasteboard.general
    let prefs = UserDefaults.standard
    var history: History!
    var releaseTimer: Timer?
    let hint = NSTextField(labelWithString: "")
    var menuIDs: [Int64] = []
    var menuTarget: NSRunningApplication?
    var snapshot: [Int64] = []
    var index = 0
    var stamp = -1
    var timer: Timer?
    var target: NSRunningApplication?
    var hotKey: EventHotKeyRef?
    var handler: EventHandlerRef?
    var shortcut: String { prefs.string(forKey: "shortcut") ?? "⌥⌘V" }
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let openItem = NSMenuItem()
    let panel = Palette(contentRect: NSRect(x: 0,y: 0,width: 400,height: 369),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    var cards: [Card] = []
    let empty = NSTextField(labelWithString: "Скопируйте текст, чтобы начать")
    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let url = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("SHistory/history.sqlite")
            history = try History(url: url, legacy: prefs.stringArray(forKey: "history") ?? [])
            prefs.removeObject(forKey: "history")
        } catch {
            message("Не удалось открыть историю", error.localizedDescription)
            NSApp.terminate(nil)
            return
        }
        if prefs.bool(forKey: "hasStarted") || ((try? history.ids().isEmpty) == false) { stamp = board.changeCount }
        prefs.set(true, forKey: "hasStarted")
        poll()
        timer = Timer(timeInterval: 0.18, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer!, forMode: .common)
        buildPanel()
        status.button?.image = NSImage(systemSymbolName: "list.clipboard", accessibilityDescription: "SHistory")
        let menu = NSMenu()
        openItem.target = self
        openItem.action = #selector(show)
        menu.addItem(openItem)
        let edit = menu.addItem(withTitle: "Изменить сочетание клавиш…", action: #selector(record), keyEquivalent: "")
        edit.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Завершить SHistory", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.delegate = self
        status.menu = menu
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ptr in
            guard let ptr else { return OSStatus(eventNotHandledErr) }
            Unmanaged<HistoryApp>.fromOpaque(ptr).takeUnretainedValue().openPalette(held: true)
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let ok = register(prefs.object(forKey: "key") as? Int ?? kVK_ANSI_V,
                          prefs.object(forKey: "mods") as? Int ?? (cmdKey | optionKey))
        updateMenu()
        if !ok { message("Сочетание недоступно", "Выберите другое сочетание в меню SHistory.") }
    }
    func poll() {
        let now = board.changeCount
        guard now != stamp else { return }
        stamp = now
        let privateTypes = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]
        guard !privateTypes.contains(where: { board.types?.contains(.init($0)) == true }),
              let text = board.string(forType: .string), !text.isEmpty, board.changeCount == now else { return }
        do { try history.add(text) }
        catch { message("Не удалось сохранить копию", error.localizedDescription) }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menuTarget = NSWorkspace.shared.frontmostApplication
        poll()
        while menu.numberOfItems > 4 { menu.removeItem(at: 2) }
        menuIDs = (try? history.ids()) ?? []
        let clear = NSMenuItem(title: "Очистить историю…", action: menuIDs.isEmpty ? nil : #selector(clearHistory), keyEquivalent: "")
        clear.target = self
        menu.insertItem(clear, at: 2)
        menu.insertItem(.separator(), at: 3)
        menu.insertItem(.sectionHeader(title: menuIDs.isEmpty ? "История пуста" : "История · "+String(menuIDs.count)), at: 4)
        for (i, id) in menuIDs.enumerated() {
            let preview = (history.text(id, limit: 64) ?? "").components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            let item = NSMenuItem(title: String(i+1) + ".  " + preview, action: #selector(pasteItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            menu.insertItem(item, at: 5+i)
        }
    }
    @objc func pasteItem(_ sender: NSMenuItem) {
        guard menuIDs.indices.contains(sender.tag), let value = history.text(menuIDs[sender.tag]) else { return }
        target = menuTarget
        insertText(value)
    }
    @objc func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "Очистить всю историю SHistory?"
        alert.informativeText = "Текст в системном буфере останется доступен для вставки."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Очистить")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            try history.clear()
            stamp = board.changeCount
            panel.orderOut(nil)
            snapshot.removeAll()
            menuIDs.removeAll()
            refresh()
        } catch { message("Не удалось очистить историю",error.localizedDescription) }
    }
    func buildPanel() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        let glass = NSVisualEffectView(frame: panel.contentView!.bounds)
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 20
        glass.layer?.masksToBounds = true
        panel.contentView = glass
        for i in 0..<3 {
            let card = Card()
            card.frame = NSRect(x: 14, y: 257 - 106*i, width: 372, height: 98)
            glass.addSubview(card)
            cards.append(card)
        }
        hint.alignment = .center
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 11)
        hint.frame = NSRect(x: 0, y: 11, width: 400, height: 15)
        glass.addSubview(hint)
        empty.alignment = .center
        empty.frame = NSRect(x: 0, y: 192, width: 400, height: 22)
        glass.addSubview(empty)
        panel.move = { [weak self] in self?.step($0) }
        panel.insert = { [weak self] in if self?.releaseTimer == nil { self?.paste() } }
    }
    func step(_ delta: Int) {
        index = wrappedIndex(index, delta: delta, count: snapshot.count)
        refresh()
    }
    func refresh() {
        empty.isHidden = !snapshot.isEmpty
        let start = firstVisible(index, count: snapshot.count)
        for (row, card) in cards.enumerated() {
            let i = start + row
            card.isHidden = i >= snapshot.count
            guard !card.isHidden else { continue }
            let selected = i == index
            let summary = previewSummary(history.text(snapshot[i]) ?? "")
            card.caption.stringValue = String(i + 1)
            card.lineCount.stringValue = "Строк: \(summary.lines)"
            card.setPreview(summary.preview)
            card.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(selected ? 0.14 : 0.045).cgColor
            card.layer?.borderWidth = selected ? 1.5 : 0
            card.layer?.borderColor = NSColor.controlAccentColor.cgColor
            card.setAccessibilityLabel(card.caption.stringValue + ", " + card.lineCount.stringValue + ", " + card.body.stringValue)
            card.setAccessibilityValue(selected ? "Выбрано" : "")
        }
    }
    @objc func show() { openPalette(held: false) }
    func openPalette(held: Bool) {
        guard NSApp.modalWindow == nil else { return }
        if panel.isVisible { return }
        releaseTimer?.invalidate()
        releaseTimer = nil
        target = NSWorkspace.shared.frontmostApplication
        poll()
        snapshot = (try? history.ids()) ?? []
        hint.stringValue = held ? "↑ ↓   Выбрать     Отпустите клавиши для вставки" : "↑ ↓   Выбрать       ↵   Вставить       esc   Закрыть"
        index = snapshot.count > 1 ? 1 : 0
        refresh()
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX-panel.frame.width/2,y: f.midY-panel.frame.height/2))
        }
        panel.makeKeyAndOrderFront(nil)
        guard held else { return }
        let mods = prefs.object(forKey: "mods") as? Int ?? (optionKey | cmdKey)
        var mask = NSEvent.ModifierFlags()
        for (bit, flag) in [(cmdKey,NSEvent.ModifierFlags.command),(optionKey,.option),(controlKey,.control),(shiftKey,.shift)] where mods & bit != 0 {
            mask.insert(flag)
        }
        let timer = Timer(timeInterval: 0.016, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let visible = self.panel.isVisible
            guard !visible || NSEvent.modifierFlags.intersection(mask).isEmpty else { return }
            timer.invalidate()
            self.releaseTimer = nil
            if visible {
                if self.snapshot.isEmpty { self.panel.orderOut(nil) } else { self.paste() }
            }
        }
        releaseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func paste() {
        guard snapshot.indices.contains(index) else { return }
        guard let value = history.text(snapshot[index]) else { return }
        insertText(value)
    }
    func insertText(_ value: String) {
        panel.orderOut(nil)
        poll()
        board.clearContents()
        guard board.setString(value, forType: .string) else { NSSound.beep(); return }
        stamp = board.changeCount
        guard AXIsProcessTrusted() else {
            message("Разрешите автоматическую вставку", "Включите SHistory в Системных настройках → Конфиденциальность и безопасность → Универсальный доступ. Выбранный текст уже в буфере, его можно вставить через ⌘V.")
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            return
        }
        guard let dest = target, !dest.isTerminated else { return }
        let expected = stamp
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            guard dest.isActive, self.board.changeCount == expected,
                  let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else { return }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.postToPid(dest.processIdentifier)
            up.postToPid(dest.processIdentifier)
        }
    }
    func register(_ key: Int, _ mods: Int) -> Bool {
        var next: EventHotKeyRef?
        guard RegisterEventHotKey(UInt32(key),UInt32(mods),EventHotKeyID(signature: 0x53484953,id: 1),GetApplicationEventTarget(),0,&next) == noErr else { return false }
        if let old = hotKey { UnregisterEventHotKey(old) }
        hotKey = next
        return true
    }
    func updateMenu() { openItem.title = hotKey == nil ? "Открыть историю" : "Открыть историю  " + shortcut }
    @objc func record() {
        panel.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Сочетание клавиш"
        alert.informativeText = "Нажмите букву или цифру вместе с ⌘, ⌥ или ⌃. Сейчас " + shortcut
        alert.addButton(withTitle: "Отмена")
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if Int(e.keyCode) == kVK_Escape { NSApp.abortModal(); return nil }
            let flags = e.modifierFlags
            var mods = 0, label = ""
            for (flag, bit, glyph) in [(NSEvent.ModifierFlags.control,controlKey,"⌃"),(.option,optionKey,"⌥"),(.shift,shiftKey,"⇧"),(.command,cmdKey,"⌘")] where flags.contains(flag) {
                mods |= bit; label += glyph
            }
            guard mods & (controlKey | optionKey | cmdKey) != 0, let chars = e.characters(byApplyingModifiers: []), chars.count == 1, chars.allSatisfy({ $0.isLetter || $0.isNumber }) else { NSSound.beep(); return nil }
            if self.hotKey != nil, Int(e.keyCode) == (self.prefs.object(forKey:"key") as? Int ?? kVK_ANSI_V), mods == (self.prefs.object(forKey:"mods") as? Int ?? (optionKey | cmdKey)) { NSApp.abortModal(); return nil }
            guard self.register(Int(e.keyCode),mods) else {
                alert.informativeText = "Сочетание занято. Попробуйте другое."
                return nil
            }
            self.prefs.set(Int(e.keyCode),forKey:"key")
            self.prefs.set(mods,forKey:"mods")
            self.prefs.set(label + chars.uppercased(),forKey:"shortcut")
            self.updateMenu()
            NSApp.abortModal()
            return nil
        }
        alert.runModal()
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
    func message(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}
let app = NSApplication.shared
let delegate = HistoryApp()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
