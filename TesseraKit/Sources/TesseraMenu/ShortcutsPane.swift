import AppKit
import TesseraKit

/// Settings → Shortcuts: pick a preset, search, and edit the keys of each
/// action. Edits go to `ConfigSettings`; the window's Save button writes them.
@MainActor
final class ShortcutsPane: NSObject, NSSearchFieldDelegate {
    let view = NSStackView()
    /// Called with text for the window's status line.
    var onStatus: ((String) -> Void)?

    private let settings: ConfigSettings
    private let daemonControl: DaemonControl
    private let presetPopup = NSPopUpButton()
    private let search = RoundedSearchInput(placeholder: "Search actions or keys")
    private let list = FlippedStackView()

    /// Which combo is being replaced; `index` nil adds a new one.
    private struct Recording: Equatable {
        let action: String
        let mode: HotkeyMode
        let index: Int?
    }
    private var recording: Recording?
    private var keyMonitor: Any?
    private var recordingTimeout: DispatchWorkItem?

    /// A button that belongs to one row, and to one combo of it.
    private final class RowButton: NSButton {
        var entry: Recording?
    }

    init(settings: ConfigSettings, daemonControl: DaemonControl) {
        self.settings = settings
        self.daemonControl = daemonControl
        super.init()
        buildView()
    }

    private func buildView() {
        presetPopup.addItems(withTitles: HotkeyPreset.allCases.map(\.displayName))
        presetPopup.target = self
        presetPopup.action = #selector(presetChanged)
        search.searchField.delegate = self
        let presetLabel = NSTextField(labelWithString: "Preset:")
        let top = NSStackView(views: [presetLabel, presetPopup, search])
        top.spacing = 8
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 5
        list.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 10, right: 10)
        list.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 10
        view.addArrangedSubview(top)
        view.addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            top.widthAnchor.constraint(equalTo: view.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: view.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 340),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
    }

    /// Show what is in `settings`.
    func reload() {
        cancelRecording()
        presetPopup.selectItem(at: HotkeyPreset.allCases.firstIndex(of: settings.hotkeyPreset) ?? 0)
        rebuildRows()
    }

    // MARK: - Rows

    private func specs(_ action: String, _ mode: HotkeyMode, in bindings: [HotkeyBinding]) -> [HotkeySpec] {
        bindings.filter { $0.action == action && $0.mode == mode }
            .sorted { $0.keyCode < $1.keyCode }
            .map(\.spec)
    }

    private func rebuildRows() {
        for row in list.arrangedSubviews { row.removeFromSuperview() }
        let bindings = settings.hotkeyBindings
        let query = search.searchField.stringValue.trimmingCharacters(in: .whitespaces)

        for section in HotkeyCatalog.sections {
            let overrides = settings.hotkeyOverrides(in: section.mode)
            let rows: [NSView] = section.actions.compactMap { action in
                let title = HotkeyCatalog.title(of: action)
                let specs = specs(action, section.mode, in: bindings)
                let searchable = [title, section.title] + specs.flatMap { [$0.display, $0.configString] }
                guard query.isEmpty || searchable.contains(where: { $0.localizedCaseInsensitiveContains(query) }) else { return nil }
                return makeRow(title: title, action: action, mode: section.mode, specs: specs,
                               isOverridden: overrides[action] != nil)
            }
            guard !rows.isEmpty else { continue }
            let header = NSTextField(labelWithString: section.title)
            header.font = .systemFont(ofSize: 11, weight: .semibold)
            header.textColor = .secondaryLabelColor
            if let last = list.arrangedSubviews.last { list.setCustomSpacing(14, after: last) }
            list.addArrangedSubview(header)
            rows.forEach(list.addArrangedSubview)
        }
        if list.arrangedSubviews.isEmpty {
            let empty = NSTextField(labelWithString: "No shortcut matches “\(query)”.")
            empty.textColor = .secondaryLabelColor
            list.addArrangedSubview(empty)
        }
    }

    private func makeRow(title: String, action: String, mode: HotkeyMode, specs: [HotkeySpec],
                         isOverridden: Bool) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        label.widthAnchor.constraint(equalToConstant: 205).isActive = true

        let row = NSStackView(views: [label])
        row.spacing = 6
        for (index, spec) in specs.enumerated() {
            let entry = Recording(action: action, mode: mode, index: index)
            let button = makeButton(recording == entry ? "Press keys…" : spec.display, entry, #selector(record))
            button.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            button.toolTip = "Click to change or remove"
            button.setAccessibilityLabel("\(title): \(spec.configString)")
            row.addArrangedSubview(button)
        }
        let new = Recording(action: action, mode: mode, index: nil)
        let add = makeButton(recording == new ? "Press keys…" : "+", new, #selector(record))
        add.toolTip = "Add a shortcut"
        add.setAccessibilityLabel("Add a shortcut for \(title)")
        row.addArrangedSubview(add)
        if isOverridden {
            let reset = makeButton("Reset", new, #selector(reset))
            reset.bezelStyle = .inline
            reset.toolTip = "Back to the preset’s keys"
            row.addArrangedSubview(reset)
        }
        row.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return row
    }

    private func makeButton(_ title: String, _ entry: Recording, _ action: Selector) -> RowButton {
        let button = RowButton(title: title, target: self, action: action)
        button.entry = entry
        button.bezelStyle = .rounded
        button.controlSize = .small
        return button
    }

    // MARK: - Actions

    func controlTextDidChange(_ notification: Notification) {
        cancelRecording()
        rebuildRows()
    }

    @objc private func presetChanged() {
        cancelRecording()
        settings.hotkeyPreset = HotkeyPreset.allCases[presetPopup.indexOfSelectedItem]
        rebuildRows()
        onStatus?(settings.hotkeyPreset == .aerospace
            ? "⌥ with these keys will no longer type special characters."
            : "")
    }

    @objc private func reset(_ sender: NSButton) {
        guard let entry = (sender as? RowButton)?.entry else { return }
        cancelRecording()
        settings.setHotkeyOverride(nil, for: entry.action, in: entry.mode)
        rebuildRows()
    }

    // MARK: - Recording

    @objc private func record(_ sender: NSButton) {
        guard let entry = (sender as? RowButton)?.entry else { return }
        let wasRecording = recording == entry
        cancelRecording()
        guard !wasRecording else { return }

        recording = entry
        // The daemon sees keys first and would swallow a combo it already uses.
        daemonControl.send("pauseHotkeys")
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording != nil else { return event }
            self.handleKey(event)
            return nil
        }
        let timeout = DispatchWorkItem { [weak self] in self?.cancelRecording() }
        recordingTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + HotkeyRecording.timeout, execute: timeout)
        rebuildRows()
        onStatus?(entry.index == nil ? "Press the new keys. Esc cancels."
                                     : "Press the new keys. ⌫ removes this shortcut, Esc cancels.")
    }

    func cancelRecording() {
        guard recording != nil else { return }
        recording = nil
        recordingTimeout?.cancel()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        daemonControl.send("resumeHotkeys")
        rebuildRows()
        onStatus?("")
    }

    private func handleKey(_ event: NSEvent) {
        guard let entry = recording else { return }
        let spec = HotkeySpec(pressedKeyCode: event.keyCode, flags: flagNames(from: event.modifierFlags))
        cancelRecording()

        var specs = specs(entry.action, entry.mode, in: settings.hotkeyBindings)
        switch (spec.configString, entry.index) {
        case ("esc", _):
            return
        case let ("backspace", index?):
            specs.remove(at: index)
            apply(specs, to: entry)
            return
        default:
            break
        }

        guard HotkeyBindings.isUsable(spec, in: entry.mode) else {
            onStatus?("This shortcut needs ⌘, ⌥, ⌃ or ⇧.")
            return
        }
        let conflict = HotkeyConflicts.check(action: entry.action, keyCode: spec.keyCode, flags: spec.flags,
                                             mode: entry.mode, against: settings.hotkeyBindings)
        if let user = conflict.refusedBy {
            onStatus?("\(spec.display) is used by “\(HotkeyCatalog.title(of: user.action))”. Remove it there first.")
            return
        }
        if let index = entry.index { specs.remove(at: index) }
        if !specs.contains(spec) { specs.append(spec) }
        apply(specs, to: entry)
        if let system = conflict.systemShortcut { onStatus?("Overrides the macOS shortcut \(system).") }
    }

    private func apply(_ specs: [HotkeySpec], to entry: Recording) {
        let defaults = settings.hotkeyPreset.bindings(in: entry.mode).filter { $0.action == entry.action }.map(\.spec)
        settings.setHotkeyOverride(Set(specs) == Set(defaults) ? nil : .exact(specs), for: entry.action, in: entry.mode)
        rebuildRows()
    }

    private func flagNames(from flags: NSEvent.ModifierFlags) -> [String] {
        let names: [(NSEvent.ModifierFlags, String)] = [
            (.command, "cmd"), (.option, "opt"), (.control, "ctrl"), (.shift, "shift"),
            (.function, "fn"), (.capsLock, "caps"),
        ]
        return names.filter { flags.contains($0.0) }.map(\.1)
    }
}
