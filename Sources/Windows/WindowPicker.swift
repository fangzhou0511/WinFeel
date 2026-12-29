import AppKit

/// A pointer click can select a row, but displaying the panel never takes keyboard focus.
final class WindowPicker: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    private let background = NSVisualEffectView()
    private var choose: ((Int) -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .transient, .ignoresCycle]
        background.material = .popover
        background.state = .active
        background.blendingMode = .behindWindow
        background.wantsLayer = true
        background.layer?.cornerRadius = 19
        background.layer?.masksToBounds = true
        contentView = background
    }

    func present(_ choices: [WindowChoice], selected: Int, compact:Bool = false, choose: @escaping (Int) -> Void) {
        let screens = NSScreen.screens
        let originScreen = choices.first?.display.flatMap { screens.indices.contains($0 - 1) ? screens[$0 - 1] : nil }
        guard let visible = (originScreen ?? NSScreen.main ?? screens.first)?.visibleFrame else { return }
        self.choose = choose
        let width = min(compact ? 366 : 474, visible.width - 32)
        let step:CGFloat=compact ? 38 : 58
        let count = min(compact ? 12 : 8, choices.count, max(1, Int((visible.height - 96) / step)))
        let height = 54 + CGFloat(count) * step
        let first = max(0, min(choices.count - count, selected - count / 2))
        setFrame(CGRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded(),
                        width: width, height: height), display: false)
        background.subviews.forEach { $0.removeFromSuperview() }
        let header = NSTextField(labelWithString: "切换窗口")
        header.textColor = .secondaryLabelColor
        header.font = .systemFont(ofSize: 13, weight: .semibold)
        header.frame = CGRect(x: 23, y: height - 32, width: width - 140, height: 18)
        background.addSubview(header)
        let progress = NSTextField(labelWithString: "\(selected + 1) / \(choices.count)")
        progress.alignment = .right
        progress.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        progress.textColor = .secondaryLabelColor
        progress.frame = CGRect(x: width - 113, y: height - 32, width: 90, height: 18)
        background.addSubview(progress)

        for i in first..<(first + count) {
            let choice = choices[i]
            let app = NSRunningApplication(processIdentifier: choice.window.pid)
            let row = WindowPickerButton(frame: CGRect(x: 10, y: height - 40 - CGFloat(i - first + 1) * step,
                                                      width: width - 20, height: step - 3))
            row.title = choice.title
            row.appTitle = (app?.localizedName ?? "应用") + (choice.display.map { "  ·  显示器 \($0)" } ?? "")
            row.appIcon = app?.icon ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
            row.isCurrent = i == selected
            row.setAccessibilityLabel("\(row.appTitle)，\(row.title)")
            row.tag = i
            row.target = self
            row.action = #selector(pick(_:))
            background.addSubview(row)
        }
        orderFrontRegardless()
    }

    @objc private func pick(_ button: NSButton) { choose?(button.tag) }

    func dismiss() {
        orderOut(nil)
        choose = nil
        background.subviews.forEach { $0.removeFromSuperview() }
    }
}

private final class WindowPickerButton: NSButton {
    var appTitle = ""
    var appIcon: NSImage?
    var isCurrent = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = isCurrent || isHighlighted
        if highlighted {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
        }
        if bounds.height<40 {
            appIcon?.draw(in:NSRect(x:8,y:5,width:24,height:24))
            let style=NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            (title as NSString).draw(in:NSRect(x:40,y:8,width:bounds.width-50,height:20),withAttributes:[
                .font:NSFont.systemFont(ofSize:14,weight:.medium),.paragraphStyle:style,
                .foregroundColor:highlighted ? NSColor.selectedMenuItemTextColor : NSColor.labelColor])
            return
        }
        appIcon?.draw(in: NSRect(x: 12, y: 9, width: 37, height: 37), from: .zero, operation: .sourceOver,
                      fraction: 1, respectFlipped: true, hints: nil)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let foreground: NSColor = highlighted ? .selectedMenuItemTextColor : .labelColor
        let secondary: NSColor = highlighted ? foreground.withAlphaComponent(0.88) : .secondaryLabelColor
        (title as NSString).draw(in: NSRect(x: 61, y: 8, width: bounds.width - 76, height: 21),
                                 withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold),
                                                  .foregroundColor: foreground, .paragraphStyle: paragraph])
        (appTitle as NSString).draw(in: NSRect(x: 61, y: 30, width: bounds.width - 76, height: 18),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 12),
                                                     .foregroundColor: secondary, .paragraphStyle: paragraph])
    }
}
