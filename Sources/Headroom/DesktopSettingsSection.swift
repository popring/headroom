import AppKit

/// The "Claude Desktop" block in Settings: the two permissions with what they're for and
/// a button each, and Desktop's teams with a short name the menu shows for each.
final class DesktopSettingsSection: NSStackView {
    /// After a permission was given (the menu should refetch).
    var onChange: (() -> Void)?

    private let readStatus = NSTextField(labelWithString: "")
    private let readButton = NSButton(title: L("允许…", "Allow…"), target: nil, action: nil)
    private let switchStatus = NSTextField(labelWithString: "")
    private let switchButton = NSButton(title: L("允许…", "Allow…"), target: nil, action: nil)
    private let teamsStack = NSStackView()
    private var nameFields: [(key: String, field: NSTextField)] = []

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        for (label, button, action) in [(readStatus, readButton, #selector(readClicked)),
                                        (switchStatus, switchButton, #selector(switchClicked))] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.controlSize = .small
            button.target = self
            button.action = action
            let row = NSStackView(views: [label, button])
            row.orientation = .horizontal
            row.spacing = 8
            addArrangedSubview(row)
        }
        teamsStack.orientation = .vertical
        teamsStack.alignment = .leading
        teamsStack.spacing = 4
        addArrangedSubview(teamsStack)
    }

    required init?(coder: NSCoder) { fatalError() }

    func populate() {
        let canRead = DesktopSetup.canRead, canSwitch = DesktopSetup.canSwitch
        readStatus.stringValue = (canRead ? "✓ " : "⚠ ")
            + L("读取桌面端的 Team 和用量（钥匙串）", "Read Desktop's teams and usage (keychain)")
        readStatus.textColor = canRead ? .secondaryLabelColor : .systemOrange
        readButton.isHidden = canRead
        switchStatus.stringValue = (canSwitch ? "✓ " : "⚠ ")
            + L("切换桌面端的 Team（辅助功能）", "Switch Desktop's team (Accessibility)")
        switchStatus.textColor = canSwitch ? .secondaryLabelColor : .systemOrange
        switchButton.isHidden = canSwitch

        teamsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        nameFields = []
        let teams = ProviderRegistry.readAllAccounts().filter { $0.providerID == "claude-desktop" && $0.orgUuid != nil }
        if teams.isEmpty {
            teamsStack.addArrangedSubview(small(canRead
                ? L("还没取到桌面端的 Team，等下一次刷新", "Desktop's teams haven't been fetched yet; wait for the next refresh")
                : L("允许读取后，这里列出桌面端的 Team，可以给每个起短名", "Once reading is allowed, Desktop's teams are listed here to give each a short name")))
            return
        }
        teamsStack.addArrangedSubview(small(L("菜单里的显示名（留空用默认）：", "Name in the menu (empty for the default):")))
        for team in teams {
            let field = NSTextField()
            field.stringValue = Settings.shared.aliases[team.key] ?? ""
            field.placeholderString = team.alias ?? team.org
            field.widthAnchor.constraint(equalToConstant: 120).isActive = true
            let row = NSStackView(views: [field, small(team.org ?? team.label)])
            row.orientation = .horizontal
            row.spacing = 8
            teamsStack.addArrangedSubview(row)
            nameFields.append((team.key, field))
        }
    }

    /// The names typed here, merged into config.json's `aliases` (empty removes one).
    func mergedAliases(into aliases: [String: String]) -> [String: String] {
        var merged = aliases
        for (key, field) in nameFields {
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            merged[key] = name.isEmpty ? nil : name
        }
        return merged
    }

    @objc private func readClicked() {
        DesktopSetup.allowRead { [weak self] ok in
            self?.populate()
            if ok { self?.onChange?() }
        }
    }

    @objc private func switchClicked() {
        DesktopSetup.allowSwitch()
        populate()
    }

    private func small(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        return label
    }
}
