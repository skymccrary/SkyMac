import AppKit

/// Minimal floating HUD shown briefly when volume keys are intercepted.
final class VolumeHUD {
    private var panel: NSPanel?
    private var iconView: NSImageView?
    private var barFill: NSView?
    private var barTrack: NSView?
    private var percentLabel: NSTextField?
    private var hideWorkItem: DispatchWorkItem?

    func show(level: Double, muted: Bool) {
        DispatchQueue.main.async {
            self.ensurePanel()
            self.update(level: level, muted: muted)
            self.present()
        }
    }

    /// Shows the HUD with a brightness icon.
    func showBrightness(level: Double) {
        DispatchQueue.main.async {
            self.ensurePanel()
            self.update(level: level, muted: false)
            let clamped = max(0.0, min(1.0, level))
            let symbol = clamped < 0.5 ? "sun.min.fill" : "sun.max.fill"
            self.iconView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Brightness")
            self.present()
        }
    }

    private func ensurePanel() {
        guard panel == nil else { return }

        let size = NSSize(width: 200, height: 52)
        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        fx.material = .hudWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 14
        fx.layer?.masksToBounds = true

        let icon = NSImageView(frame: NSRect(x: 14, y: 15, width: 22, height: 22))
        icon.contentTintColor = .labelColor
        icon.imageScaling = .scaleProportionallyUpOrDown
        fx.addSubview(icon)

        let track = NSView(frame: NSRect(x: 44, y: 23, width: 108, height: 6))
        track.wantsLayer = true
        track.layer?.cornerRadius = 3
        track.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.2).cgColor
        fx.addSubview(track)

        let fill = NSView(frame: NSRect(x: 0, y: 0, width: 0, height: 6))
        fill.wantsLayer = true
        fill.layer?.cornerRadius = 3
        fill.layer?.backgroundColor = NSColor.labelColor.cgColor
        track.addSubview(fill)

        let label = NSTextField(labelWithString: "100%")
        label.frame = NSRect(x: 156, y: 18, width: 36, height: 16)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.alignment = .right
        label.textColor = .secondaryLabelColor
        fx.addSubview(label)

        p.contentView = fx
        panel = p
        iconView = icon
        barTrack = track
        barFill = fill
        percentLabel = label
    }

    private func update(level: Double, muted: Bool) {
        let clamped = max(0.0, min(1.0, level))
        let symbol: String
        if muted || clamped <= 0.001 {
            symbol = "speaker.slash.fill"
        } else if clamped < 0.34 {
            symbol = "speaker.wave.1.fill"
        } else if clamped < 0.67 {
            symbol = "speaker.wave.2.fill"
        } else {
            symbol = "speaker.wave.3.fill"
        }
        iconView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Volume")

        let trackW = barTrack?.bounds.width ?? 108
        let fillW = muted ? 0 : trackW * CGFloat(clamped)
        barFill?.frame = NSRect(x: 0, y: 0, width: fillW, height: 6)
        percentLabel?.stringValue = muted ? "Mute" : "\(Int((clamped * 100).rounded()))%"
    }

    private func present() {
        guard let panel else { return }
        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let x = frame.midX - panel.frame.width / 2
            let y = frame.minY + 80
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        hideWorkItem?.cancel()
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            guard let panel = self?.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                if panel.alphaValue < 0.01 {
                    panel.orderOut(nil)
                }
            })
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }
}
