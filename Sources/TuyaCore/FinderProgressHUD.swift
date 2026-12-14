import AppKit

/// Native, non-activating fallback. Never reserves screen space or simulates
/// system Live Activities. No mouse interception, Dock window or success toast.
@MainActor
public final class ProgressHUD {
    public init() {}
    private let indicator = NSProgressIndicator()
    private let title = NSTextField(labelWithString: ZipicL10n.string("compressing"))
    private let count = NSTextField(labelWithString: "")
    private lazy var panel = makePanel()

    private func makePanel() -> NSPanel {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 230, height: 44),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle, .transient]
        let surface = NSVisualEffectView(frame: NSRect(origin: .zero, size: window.frame.size))
        surface.material = .popover
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 15
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        window.contentView = surface
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isIndeterminate = true
        count.textColor = .secondaryLabelColor
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for component: NSView in [indicator, title, count] {
            component.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(component)
            component.centerYAnchor.constraint(equalTo: surface.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            indicator.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 15),
            title.leadingAnchor.constraint(equalTo: indicator.trailingAnchor, constant: 10),
            count.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            count.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -15)
        ])
        return window
    }

    public func show(total: Int) {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        panel.setFrameTopLeftPoint(NSPoint(x: floor(frame.midX - panel.frame.width / 2), y: frame.maxY - 8))
        advance(0, total: total)
        indicator.startAnimation(nil)
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
    }

    public func advance(_ completed: Int, total: Int) {
        count.stringValue = "\(completed) / \(total)"
    }

    public func dismiss() {
        indicator.stopAnimation(nil)
        panel.orderOut(nil)
    }
}
