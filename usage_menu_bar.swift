import AppKit
import Foundation

private enum ProgressPalette {
    static let green = NSColor(calibratedRed: 52 / 255, green: 199 / 255, blue: 89 / 255, alpha: 1)
    static let lime = NSColor(calibratedRed: 163 / 255, green: 230 / 255, blue: 53 / 255, alpha: 1)
    static let yellow = NSColor(calibratedRed: 250 / 255, green: 204 / 255, blue: 21 / 255, alpha: 1)
    static let orange = NSColor(calibratedRed: 249 / 255, green: 115 / 255, blue: 22 / 255, alpha: 1)
    static let red = NSColor(calibratedRed: 239 / 255, green: 68 / 255, blue: 68 / 255, alpha: 1)

    static func color(at percentage: Double) -> NSColor {
        let value = min(max(percentage / 100, 0), 1)
        let stops: [(position: Double, color: NSColor)] = [
            (0, green),
            (0.35, lime),
            (0.62, yellow),
            (0.82, orange),
            (1, red),
        ]

        for index in 1..<stops.count where value <= stops[index].position {
            let lower = stops[index - 1]
            let upper = stops[index]
            let fraction = (value - lower.position) / (upper.position - lower.position)
            return lower.color.blended(
                withFraction: CGFloat(fraction),
                of: upper.color
            ) ?? lower.color
        }
        return red
    }
}

private struct LimitItem: Decodable {
    let label: String
    let usedPercent: Double
    let remainingPercent: Double
    let resetsAt: Double?
    let windowMinutes: Int
}

private struct AgentUsage: Decodable {
    let id: String
    let name: String
    let status: String
    let subtitle: String
    let detail: String?
    let limits: [LimitItem]
    let stale: Bool
}

private struct UsagePayload: Decodable {
    let updatedAt: Double
    let agents: [AgentUsage]
}

private func appColor(_ name: NSColor.Name, fallback: NSColor) -> NSColor {
    NSColor(named: name) ?? fallback
}

private func usageColor(_ value: Double) -> NSColor {
    ProgressPalette.color(at: value)
}

private func makeMenuBarIcon() -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18))
    image.lockFocus()
    defer { image.unlockFocus() }

    guard let context = NSGraphicsContext.current?.cgContext else {
        image.isTemplate = true
        return image
    }
    context.setStrokeColor(NSColor.black.cgColor)
    context.setFillColor(NSColor.black.cgColor)
    context.setLineCap(.round)
    context.setLineJoin(.round)

    let center = CGPoint(x: 9, y: 12.1)
    let outerDiamond = NSBezierPath()
    outerDiamond.move(to: NSPoint(x: center.x, y: center.y + 4.0))
    outerDiamond.line(to: NSPoint(x: center.x + 4.0, y: center.y))
    outerDiamond.line(to: NSPoint(x: center.x, y: center.y - 4.0))
    outerDiamond.line(to: NSPoint(x: center.x - 4.0, y: center.y))
    outerDiamond.close()
    outerDiamond.lineWidth = 1.55
    NSColor.black.setStroke()
    outerDiamond.stroke()

    let innerDiamond = NSBezierPath()
    innerDiamond.move(to: NSPoint(x: center.x, y: center.y + 1.65))
    innerDiamond.line(to: NSPoint(x: center.x + 1.65, y: center.y))
    innerDiamond.line(to: NSPoint(x: center.x, y: center.y - 1.65))
    innerDiamond.line(to: NSPoint(x: center.x - 1.65, y: center.y))
    innerDiamond.close()
    NSColor.black.setFill()
    innerDiamond.fill()

    let capsuleRect = NSRect(x: 1.4, y: 1.25, width: 15.2, height: 5.3)
    let capsule = NSBezierPath(
        roundedRect: capsuleRect,
        xRadius: capsuleRect.height / 2,
        yRadius: capsuleRect.height / 2
    )
    capsule.lineWidth = 1.65
    NSColor.black.setStroke()
    capsule.stroke()

    let progressRect = NSRect(x: 3.35, y: 3.05, width: 6.35, height: 1.7)
    let progress = NSBezierPath(
        roundedRect: progressRect,
        xRadius: progressRect.height / 2,
        yRadius: progressRect.height / 2
    )
    NSColor.black.setFill()
    progress.fill()

    image.isTemplate = true
    return image
}

private func resetText(_ timestamp: Double?) -> String {
    guard let timestamp else { return "No reset date" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.dateFormat = "MMM d, HH:mm"
    return "Resets \(formatter.string(from: Date(timeIntervalSince1970: timestamp)))"
}

private final class LiquidProgressView: NSView {
    private let targetValue: Double
    private var displayedValue = 0.0
    private var animationTimer: Timer?
    private var animationStartedAt: TimeInterval?

    init(value: Double) {
        targetValue = max(0, min(100, value))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 16)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            animationTimer?.invalidate()
            animationTimer = nil
            return
        }
        displayedValue = 0
        animationStartedAt = ProcessInfo.processInfo.systemUptime
        needsDisplay = true
        animationTimer?.invalidate()
        animationTimer = Timer.scheduledTimer(
            withTimeInterval: 1.0 / 60.0,
            repeats: true
        ) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            let started = self.animationStartedAt
                ?? ProcessInfo.processInfo.systemUptime
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let progress = min(1, elapsed / 0.72)
            let eased = 1 - pow(1 - progress, 3)
            self.displayedValue = self.targetValue * eased
            self.needsDisplay = true
            if progress >= 1 {
                timer.invalidate()
                self.animationTimer = nil
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard bounds.width > 0, bounds.height > 0 else { return }

        let trackRect = bounds.insetBy(dx: 1.5, dy: 2.5)
        let radius = trackRect.height / 2
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: radius, yRadius: radius)

        NSGraphicsContext.saveGraphicsState()
        let trackShadow = NSShadow()
        trackShadow.shadowColor = NSColor.black.withAlphaComponent(0.85)
        trackShadow.shadowBlurRadius = 5
        trackShadow.shadowOffset = NSSize(width: 0, height: -1)
        trackShadow.set()
        NSColor.black.withAlphaComponent(0.62).setFill()
        trackPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.withAlphaComponent(0.20).setStroke()
        trackPath.lineWidth = 1
        trackPath.stroke()

        let innerRect = trackRect.insetBy(dx: 2.5, dy: 2.5)
        let rawFillWidth = innerRect.width * displayedValue / 100
        if rawFillWidth > 0.5 {
            let fillWidth = min(innerRect.width, max(innerRect.height, rawFillWidth))
            let fillRect = NSRect(
                x: innerRect.minX,
                y: innerRect.minY,
                width: fillWidth,
                height: innerRect.height
            )
            let fillRadius = innerRect.height / 2
            let fillPath = NSBezierPath(
                roundedRect: fillRect,
                xRadius: fillRadius,
                yRadius: fillRadius
            )

            NSGraphicsContext.saveGraphicsState()
            let glow = NSShadow()
            glow.shadowColor = ProgressPalette.color(
                at: displayedValue
            ).withAlphaComponent(0.55)
            glow.shadowBlurRadius = 7
            glow.shadowOffset = .zero
            glow.set()
            fillPath.addClip()
            let gradient = NSGradient(
                colorsAndLocations:
                    (ProgressPalette.green, 0.00),
                    (ProgressPalette.lime, 0.35),
                    (ProgressPalette.yellow, 0.62),
                    (ProgressPalette.orange, 0.82),
                    (ProgressPalette.red, 1.00)
            )
            gradient?.draw(in: innerRect, angle: 0)
            NSGraphicsContext.restoreGraphicsState()

            let highlightRect = NSRect(
                x: fillRect.minX + 1,
                y: fillRect.maxY - 1.5,
                width: max(0, fillRect.width - 2),
                height: 0.7
            )
            let highlight = NSBezierPath(
                roundedRect: highlightRect,
                xRadius: 0.35,
                yRadius: 0.35
            )
            NSColor.white.withAlphaComponent(0.32).setFill()
            highlight.fill()
        }

        let topHighlightRect = NSRect(
            x: trackRect.minX + radius,
            y: trackRect.maxY - 1,
            width: max(0, trackRect.width - radius * 2),
            height: 0.55
        )
        NSColor.white.withAlphaComponent(0.18).setFill()
        NSBezierPath(
            roundedRect: topHighlightRect,
            xRadius: 0.25,
            yRadius: 0.25
        ).fill()
    }
}

private final class ChatGPTMarkView: NSView {
    override var intrinsicContentSize: NSSize {
        NSSize(width: 19, height: 19)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.setStrokeColor(NSColor.labelColor.cgColor)
        context.setLineWidth(1.45)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        // Six interlocking rounded arms form a compact, template-style ChatGPT mark.
        for index in 0..<6 {
            context.saveGState()
            context.rotate(by: CGFloat(index) * .pi / 3)

            let arm = CGMutablePath()
            arm.move(to: CGPoint(x: -1.15, y: 2.15))
            arm.addCurve(
                to: CGPoint(x: 3.55, y: 4.65),
                control1: CGPoint(x: 0.55, y: 2.15),
                control2: CGPoint(x: 2.55, y: 3.05)
            )
            arm.addCurve(
                to: CGPoint(x: 5.35, y: 1.25),
                control1: CGPoint(x: 4.75, y: 4.1),
                control2: CGPoint(x: 5.65, y: 2.7)
            )
            arm.addCurve(
                to: CGPoint(x: 3.35, y: -2.1),
                control1: CGPoint(x: 5.15, y: -0.15),
                control2: CGPoint(x: 4.45, y: -1.35)
            )
            context.addPath(arm)
            context.strokePath()
            context.restoreGState()
        }

        context.restoreGState()
    }
}

private final class LimitRowView: NSView {
    init(limit: LimitItem) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: limit.label)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor

        let percent = NSTextField(labelWithString: "\(Int(limit.usedPercent.rounded()))%")
        percent.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        percent.textColor = usageColor(limit.usedPercent)
        percent.alignment = .right

        let progress = LiquidProgressView(value: limit.usedPercent)

        let reset = NSTextField(labelWithString: resetText(limit.resetsAt))
        reset.font = .systemFont(ofSize: 10.5)
        reset.textColor = .tertiaryLabelColor

        addSubview(label)
        addSubview(percent)
        addSubview(progress)
        addSubview(reset)
        for view in [label, percent, progress, reset] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            percent.trailingAnchor.constraint(equalTo: trailingAnchor),
            percent.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            percent.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
            progress.leadingAnchor.constraint(equalTo: leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: trailingAnchor),
            progress.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
            reset.leadingAnchor.constraint(equalTo: leadingAnchor),
            reset.topAnchor.constraint(equalTo: progress.bottomAnchor, constant: 4),
            reset.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class AgentCardView: NSView {
    init(agent: AgentUsage) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.40).cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 12
        layer?.shadowOffset = NSSize(width: 0, height: -2)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = (
            agent.status == "ok"
                ? NSColor.systemGreen
                : NSColor.systemRed
        ).cgColor
        dot.layer?.shadowColor = (
            agent.status == "ok" ? NSColor.systemGreen : NSColor.systemRed
        ).cgColor
        dot.layer?.shadowOpacity = 0.55
        dot.layer?.shadowRadius = 4
        dot.layer?.shadowOffset = .zero
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 8).isActive = true

        let chatGPTMark = ChatGPTMarkView()
        chatGPTMark.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(labelWithString: agent.subtitle + (agent.stale ? " · stale" : ""))
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = agent.status == "ok" ? .secondaryLabelColor : .systemRed
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let detailLabel = NSTextField(labelWithString: agent.detail ?? "")
        detailLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        detailLabel.textColor = .tertiaryLabelColor
        detailLabel.alignment = .right
        detailLabel.isHidden = agent.detail?.isEmpty ?? true
        detailLabel.setContentHuggingPriority(.required, for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        header.addArrangedSubview(dot)
        header.addArrangedSubview(chatGPTMark)
        header.addArrangedSubview(subtitle)
        header.addArrangedSubview(NSView())
        header.addArrangedSubview(detailLabel)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if agent.status == "ok" {
            for limit in agent.limits {
                let row = LimitRowView(limit: limit)
                stack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
private final class UsageViewController: NSViewController {
    private let contentStack = NSStackView()
    private let updatedLabel = NSTextField(labelWithString: "Updating…")
    private let spinner = NSProgressIndicator()
    var onRefresh: (() -> Void)?
    var onQuit: (() -> Void)?

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        preferredContentSize = NSSize(width: 360, height: 180)

        updatedLabel.font = .systemFont(ofSize: 10.5)
        updatedLabel.textColor = .tertiaryLabelColor

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        let refreshButton = NSButton(
            image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")
                ?? NSImage(),
            target: self,
            action: #selector(refreshPressed)
        )
        refreshButton.bezelStyle = .inline
        refreshButton.isBordered = false
        refreshButton.focusRingType = .none
        refreshButton.contentTintColor = .secondaryLabelColor
        refreshButton.imagePosition = .imageOnly
        refreshButton.toolTip = "Refresh"

        let quitButton = NSButton(
            image: NSImage(
                systemSymbolName: "power",
                accessibilityDescription: "Quit Usage Bar"
            )
                ?? NSImage(),
            target: self,
            action: #selector(quitPressed)
        )
        quitButton.bezelStyle = .inline
        quitButton.isBordered = false
        quitButton.focusRingType = .none
        quitButton.contentTintColor = .secondaryLabelColor
        quitButton.imagePosition = .imageOnly
        quitButton.toolTip = "Quit Usage Bar"

        let header = NSStackView(
            views: [updatedLabel, NSView(), spinner, refreshButton, quitButton]
        )
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 10
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let rootStack = NSStackView(views: [header, contentStack])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 8
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 360),
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            header.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            contentStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
        ])
    }

    func setLoading(_ loading: Bool) {
        loading ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
    }

    func show(payload: UsagePayload) {
        for item in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(item)
            item.removeFromSuperview()
        }
        for agent in payload.agents {
            let card = AgentCardView(agent: agent)
            contentStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = "HH:mm"
        updatedLabel.stringValue = "Updated at \(formatter.string(from: Date(timeIntervalSince1970: payload.updatedAt)))"
        view.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: 360, height: view.fittingSize.height)
    }

    func showError(_ message: String) {
        updatedLabel.stringValue = message
    }

    @objc private func refreshPressed() {
        onRefresh?()
    }

    @objc private func quitPressed() {
        onQuit?()
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private static let refreshInterval: TimeInterval = 5 * 60

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let controller = UsageViewController()
    private var refreshTimer: Timer?
    private var isRefreshing = false
    private var lastPayload: UsagePayload?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let button = statusItem.button {
            button.image = makeMenuBarIcon()
            button.imagePosition = .imageTrailing
            button.imageScaling = .scaleProportionallyDown
            button.title = "— %"
            button.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            button.contentTintColor = nil
            button.target = self
            button.action = #selector(togglePopover)
            button.toolTip = "All Codex limits"
        }

        controller.onRefresh = { [weak self] in self?.refresh() }
        controller.onQuit = { NSApp.terminate(nil) }
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )

        refresh()
        refreshTimer = Timer.scheduledTimer(
            withTimeInterval: Self.refreshInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refreshTimer?.tolerance = 30
        if CommandLine.arguments.contains("--preview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.togglePopover()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func workspaceDidWake() {
        refresh()
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
            refresh()
        }
    }

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        controller.setLoading(true)
        let script = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent("agent_limits.py")
            .path

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let process = Process()
            let python = ProcessInfo.processInfo.environment["PYTHON_EXE"] ?? "/usr/bin/python3"
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = [script, "--json"]
            process.environment = ProcessInfo.processInfo.environment
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            do {
                try process.run()
                process.waitUntilExit()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                guard process.terminationStatus == 0 else {
                    throw NSError(domain: "UsageMenu", code: Int(process.terminationStatus))
                }
                let payload = try JSONDecoder().decode(UsagePayload.self, from: data)
                DispatchQueue.main.async {
                    self?.isRefreshing = false
                    self?.controller.setLoading(false)
                    self?.lastPayload = payload
                    self?.controller.show(payload: payload)
                    self?.updateStatusIcon(payload)
                }
            } catch {
                DispatchQueue.main.async {
                    self?.isRefreshing = false
                    self?.controller.setLoading(false)
                    self?.controller.showError("Unable to update data")
                }
            }
        }
    }

    private func updateStatusIcon(_ payload: UsagePayload) {
        guard let button = statusItem.button else { return }
        button.contentTintColor = nil

        let sevenDayLimits = payload.agents
            .filter { $0.status == "ok" }
            .flatMap(\.limits)
            .filter { $0.windowMinutes == 7 * 24 * 60 }
        let primarySevenDay = sevenDayLimits.first {
            $0.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "7 days"
        } ?? sevenDayLimits.first
        button.title = primarySevenDay.map {
            "\(Int($0.usedPercent.rounded())) %"
        } ?? "— %"

        let summaries = payload.agents.map { agent -> String in
            guard agent.status == "ok" else { return "\(agent.name): error" }
            let value = agent.limits.map(\.usedPercent).max() ?? 0
            return "\(agent.name): \(Int(value.rounded()))% used"
        }
        button.toolTip = summaries.joined(separator: " · ")
    }
}

@main
private struct MenuBarApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.run()
    }
}
