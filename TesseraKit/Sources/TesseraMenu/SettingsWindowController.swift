import AppKit
import TesseraUI
import TesseraKit

/// Modal-ish settings window editing `~/.config/tessera/config.json`.
/// On save it writes the file and tells the daemon to reload via IPC.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let settings: ConfigSettings
    private let daemonControl: DaemonControl

    private let gapSizeField = NSTextField(string: "")
    private let outerGapField = NSTextField(string: "")
    private let newWindowFocusCheck = NSButton(checkboxWithTitle: "Focus the newly added window", target: nil, action: nil)
    private let animationEnabledCheck = NSButton(checkboxWithTitle: "Animate window movement", target: nil, action: nil)
    private let animationStepsField = NSTextField(string: "")
    private let animationDurationField = NSTextField(string: "")
    private let animationStaggerField = NSTextField(string: "")
    private let animationCurveButton = NSPopUpButton()

    private let rulesStack = FlippedStackView()
    private var ruleRows: [(field: NSTextField, popup: NSPopUpButton)] = []

    enum Pane: Int, CaseIterable {
        case general, apps, shortcuts

        var title: String {
            switch self {
            case .general: "General"
            case .apps: "Apps"
            case .shortcuts: "Shortcuts"
            }
        }
    }

    private let paneControl = NSSegmentedControl(labels: Pane.allCases.map(\.title), trackingMode: .selectOne,
                                                 target: nil, action: nil)
    private var paneViews: [NSView] = []
    private let shortcuts: ShortcutsPane

    private let statusLabel = NSTextField(labelWithString: "")
    private var appPicker: AppPickerWindowController?

    private let allRules: [AppTilingRule] = [.normal, .ignore, .float, .sticky]

    /// Width of every row; the window adds 20 pt on each side.
    static let contentWidth: CGFloat = 500

    init(settings: ConfigSettings, daemonControl: DaemonControl) {
        self.settings = settings
        self.daemonControl = daemonControl
        self.shortcuts = ShortcutsPane(settings: settings, daemonControl: daemonControl)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth + 40, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Tessera Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        window.contentView = buildContentView()
        window.delegate = self
        shortcuts.onStatus = { [weak self] in self?.statusLabel.stringValue = $0 }
        loadValues()
        show(.general)
    }

    func windowWillClose(_ notification: Notification) {
        shortcuts.cancelRecording()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func showSettings(_ pane: Pane? = nil) {
        // Keep unsaved edits if the window is already open.
        if window?.isVisible != true {
            window?.center()
            settings.reload()
            loadValues()
        }
        if let pane { show(pane) }
        window?.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func show(_ pane: Pane) {
        shortcuts.cancelRecording()
        paneControl.selectedSegment = pane.rawValue
        for (index, view) in paneViews.enumerated() { view.isHidden = index != pane.rawValue }
    }

    @objc private func paneChanged() {
        Pane(rawValue: paneControl.selectedSegment).map(show)
    }

    // MARK: - Layout

    private func buildContentView() -> NSView {
        let effect = NSVisualEffectView()
        effect.material = .underWindowBackground
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.translatesAutoresizingMaskIntoConstraints = false

        let root = column(spacing: 14)
        root.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)
        effect.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: effect.topAnchor),
            root.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            root.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])

        let title = NSTextField(labelWithString: "Tessera")
        title.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        let subtitle = NSTextField(labelWithString: "Tile your windows — changes apply on Save.")
        subtitle.font = NSFont.systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        let headerText = NSStackView(views: [title, subtitle])
        headerText.orientation = .vertical
        headerText.alignment = .leading
        headerText.spacing = 2
        let header = NSStackView(views: [NSImageView(image: TesseraMenuIcon.settingsHeaderImage()), headerText])
        header.orientation = .horizontal
        header.spacing = 12
        header.alignment = .centerY
        root.addArrangedSubview(header)

        paneControl.target = self
        paneControl.action = #selector(paneChanged)
        paneControl.segmentDistribution = .fillEqually
        paneControl.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        root.addArrangedSubview(paneControl)

        paneViews = [generalPane(), appsPane(), shortcuts.view]
        let panes = NSView()
        panes.translatesAutoresizingMaskIntoConstraints = false
        for view in paneViews {
            view.translatesAutoresizingMaskIntoConstraints = false
            panes.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: panes.topAnchor),
                view.leadingAnchor.constraint(equalTo: panes.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: panes.trailingAnchor),
                view.bottomAnchor.constraint(lessThanOrEqualTo: panes.bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            shortcuts.view.bottomAnchor.constraint(equalTo: panes.bottomAnchor),
            panes.widthAnchor.constraint(equalToConstant: Self.contentWidth),
        ])
        root.addArrangedSubview(panes)

        let saveButton = NSButton(title: "Save & Reload", target: self, action: #selector(save))
        saveButton.keyEquivalent = "\r"
        saveButton.bezelStyle = .rounded
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        let bottom = NSStackView(views: [saveButton, statusLabel])
        bottom.orientation = .horizontal
        bottom.spacing = 12
        bottom.alignment = .centerY
        root.addArrangedSubview(bottom)

        return effect
    }

    private func column(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func generalPane() -> NSView {
        let root = column(spacing: 10)
        root.addArrangedSubview(sectionHeader("Tiling"))

        root.addArrangedSubview(fieldRow("Gap between windows (px):", gapSizeField))
        let outerGapRow = fieldRow("Outer gap (px):", outerGapField)
        root.addArrangedSubview(outerGapRow)
        root.setCustomSpacing(10, after: outerGapRow)

        newWindowFocusCheck.target = self
        let focusRow = checkboxRow(newWindowFocusCheck)
        root.addArrangedSubview(focusRow)
        root.setCustomSpacing(18, after: focusRow)

        root.addArrangedSubview(sectionHeader("Animation"))

        animationEnabledCheck.target = self
        root.addArrangedSubview(checkboxRow(animationEnabledCheck))
        for curve in AnimationCurve.allCases {
            animationCurveButton.addItem(withTitle: curve.displayName)
        }
        animationCurveButton.controlSize = .small
        let curveRow = popupRow("Curve:", animationCurveButton)
        root.addArrangedSubview(curveRow)
        root.addArrangedSubview(fieldRow("Duration (s):", animationDurationField))
        root.addArrangedSubview(fieldRow("Stagger (ms):", animationStaggerField))
        let stepsRow = fieldRow("Steps:", animationStepsField)
        root.addArrangedSubview(stepsRow)
        return root
    }

    private func appsPane() -> NSView {
        let root = column(spacing: 10)
        root.addArrangedSubview(sectionHeader("Per-app tiling rules"))

        rulesStack.orientation = .vertical
        rulesStack.alignment = .leading
        rulesStack.spacing = 6
        rulesStack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 6, right: 6)
        rulesStack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.documentView = rulesStack
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .bezelBorder
        NSLayoutConstraint.activate([
            rulesStack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            rulesStack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            rulesStack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            // 10 rows at the fixed 22 pt row height + 6 pt spacing, plus the
            // stack's 4/6 pt insets — an exact multiple of the row pitch, so
            // the list never rests on a half-drawn row.
            scroll.heightAnchor.constraint(equalToConstant: 290),
            scroll.widthAnchor.constraint(equalToConstant: Self.contentWidth),
        ])
        root.addArrangedSubview(scroll)

        let addButton = NSButton(title: "+ Add Rule", target: self, action: #selector(addRule))
        addButton.bezelStyle = .rounded
        addButton.controlSize = .small
        let rowButtons = NSStackView(views: [addButton])
        rowButtons.orientation = .horizontal
        rowButtons.spacing = 8
        root.addArrangedSubview(rowButtons)
        return root
    }

    /// Rounded capsule behind a section title.
    private func sectionHeader(_ text: String) -> NSView {
        SectionChip(title: text)
    }

    /// A right-aligned control row (macOS settings style): label left, rounded
    /// input pinned to the content column's right edge.
    private func fieldRow(_ text: String, _ field: NSTextField, width: CGFloat = 120) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 13)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let input = RoundedTextInput(wrapping: field,
                                     font: .monospacedDigitSystemFont(ofSize: 13, weight: .regular))
        input.widthAnchor.constraint(equalToConstant: width).isActive = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [label, spacer, input])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        return row
    }

    /// Same right-aligned row shape as `fieldRow`, for a popup button.
    private func popupRow(_ text: String, _ popup: NSPopUpButton, width: CGFloat = 120) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 13)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        popup.widthAnchor.constraint(equalToConstant: width).isActive = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [label, spacer, popup])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        return row
    }

    /// A full-width checkbox row so its label sits at the left column edge.
    private func checkboxRow(_ check: NSButton) -> NSView {
        check.font = NSFont.systemFont(ofSize: 13)
        check.translatesAutoresizingMaskIntoConstraints = false
        check.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        return check
    }

    // MARK: - Data <-> UI

    private func loadValues() {
        gapSizeField.stringValue = String(format: "%.1f", settings.gapSize)
        outerGapField.stringValue = String(format: "%.1f", settings.outerGap)
        newWindowFocusCheck.state = settings.newWindowFocus ? .on : .off
        animationEnabledCheck.state = settings.animationEnabled ? .on : .off
        animationStepsField.stringValue = "\(settings.animationSteps)"
        animationDurationField.stringValue = String(format: "%.2f", settings.animationDuration)
        animationStaggerField.stringValue = String(format: "%.0f", settings.animationStagger * 1000)
        animationCurveButton.selectItem(withTitle: settings.animationCurve.displayName)

        for view in rulesStack.arrangedSubviews { view.removeFromSuperview() }
        ruleRows = []
        for (bundleID, rule) in settings.appRules.sorted(by: { $0.key < $1.key }) {
            addRuleRow(bundleID: bundleID, rule: rule)
        }
        if ruleRows.isEmpty {
            addRuleRow(bundleID: "", rule: .normal)
        }
        shortcuts.reload()
        statusLabel.stringValue = ""
    }

    private func addRuleRow(bundleID: String, rule: AppTilingRule) {
        let field = NSTextField(string: bundleID)
        field.placeholderString = "com.example.app"
        let input = RoundedTextInput(wrapping: field)
        input.widthAnchor.constraint(equalToConstant: 300).isActive = true

        let popup = NSPopUpButton()
        for r in allRules {
            popup.addItem(withTitle: r.rawValue)
        }
        popup.selectItem(withTitle: rule.rawValue)
        popup.controlSize = .small

        let removeButton = NSButton(title: "–", target: self, action: #selector(removeRule))
        removeButton.bezelStyle = .rounded
        removeButton.tag = ruleRows.count

        let row = NSStackView(views: [input, popup, removeButton])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 22).isActive = true
        rulesStack.addArrangedSubview(row)
        ruleRows.append((field: field, popup: popup))
        for i in 0..<ruleRows.count {
            if let button = rulesStack.arrangedSubviews[i].subviews.compactMap({ $0 as? NSButton }).first {
                button.tag = i
            }
        }
    }

    @objc private func addRule() {
        guard let parent = window else { return }
        if appPicker == nil {
            let picker = AppPickerWindowController()
            picker.onPick = { [weak self] app in
                self?.addRuleRow(bundleID: app.bundleID, rule: .normal)
            }
            appPicker = picker
        }
        appPicker?.present(in: parent)
    }

    @objc private func removeRule(_ sender: NSButton) {
        guard ruleRows.indices.contains(sender.tag) else { return }
        let removed = rulesStack.arrangedSubviews[sender.tag]
        ruleRows.remove(at: sender.tag)
        removed.removeFromSuperview()
        for i in 0..<ruleRows.count {
            if let button = rulesStack.arrangedSubviews[i].subviews.compactMap({ $0 as? NSButton }).first {
                button.tag = i
            }
        }
        if ruleRows.isEmpty { addRuleRow(bundleID: "", rule: .normal) }
    }

    // MARK: - Save

    @objc private func save() {
        shortcuts.cancelRecording()
        guard let gap = Double(gapSizeField.stringValue.trimmingCharacters(in: .whitespaces)),
              let outer = Double(outerGapField.stringValue.trimmingCharacters(in: .whitespaces)),
              let steps = Int(animationStepsField.stringValue.trimmingCharacters(in: .whitespaces)),
              let duration = Double(animationDurationField.stringValue.trimmingCharacters(in: .whitespaces)),
              let staggerMs = Double(animationStaggerField.stringValue.trimmingCharacters(in: .whitespaces)) else {
            statusLabel.stringValue = "Invalid number."
            return
        }

        settings.gapSize = gap
        settings.outerGap = outer
        settings.newWindowFocus = newWindowFocusCheck.state == .on
        settings.animationEnabled = animationEnabledCheck.state == .on
        settings.animationSteps = steps
        settings.animationDuration = duration
        settings.animationStagger = staggerMs / 1000
        for curve in AnimationCurve.allCases where curve.displayName == animationCurveButton.titleOfSelectedItem {
            settings.animationCurve = curve
            break
        }

        var rules: [String: AppTilingRule] = [:]
        for (field, popup) in ruleRows {
            let bundleID = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard !bundleID.isEmpty, let rule = AppTilingRule(rawValue: popup.titleOfSelectedItem ?? "") else { continue }
            rules[bundleID] = rule
        }
        settings.appRules = rules

        guard settings.save() else {
            statusLabel.stringValue = "Write failed — check permissions."
            return
        }
        statusLabel.stringValue = "Saved — daemon reloaded."
        daemonControl.send("reload")
    }
}