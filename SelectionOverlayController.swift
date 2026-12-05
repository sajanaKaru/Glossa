import SwiftUI
import AppKit

// MARK: - Non-Activating Floating Selection Overlay Panel
final class SelectionOverlayPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.level = .floating
        self.ignoresMouseEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        self.hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool {
        return false
    }

    override var canBecomeMain: Bool {
        return false
    }
}

// MARK: - Pulsing Selection Highlight View
struct PulsingSelectionHighlightView: View {
    @State private var isPulsing = false

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color.purple.opacity(isPulsing ? 0.38 : 0.16),
                        Color.blue.opacity(isPulsing ? 0.48 : 0.22)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        Color.purple.opacity(isPulsing ? 0.70 : 0.28),
                        lineWidth: 1.5
                    )
            )
            .animation(
                Animation.easeInOut(duration: 0.85).repeatForever(autoreverses: true),
                value: isPulsing
            )
            .onAppear {
                isPulsing = true
            }
    }
}

// MARK: - Transient Floating Error HUD Panel
final class TransientErrorHUDPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 48),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .popUpMenu
        self.ignoresMouseEvents = false
        self.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        self.hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool {
        return false
    }

    override var canBecomeMain: Bool {
        return false
    }
}

// MARK: - Transient Error HUD View
struct TransientErrorHUDView: View {
    static let width: CGFloat = 390
    static let minHeight: CGFloat = 54

    let messages: [String]
    /// True only when the full text is taller than the window may be; it then scrolls. Nothing is ever truncated.
    var scrolls: Bool = false
    var onDismiss: () -> Void

    /// The window height that shows every message in full, measured from the real view, and whether the
    /// list has to scroll because that height is more than `maxHeight`.
    static func layout(messages: [String], maxHeight: CGFloat) -> (height: CGFloat, scrolls: Bool) {
        let probe = NSHostingView(rootView: TransientErrorHUDView(messages: messages, onDismiss: {}).frame(width: width))
        let natural = ceil(probe.fittingSize.height)
        return (min(max(natural, minHeight), maxHeight), natural > maxHeight)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(messages.enumerated()), id: \.offset) { index, message in
                if index > 0 { Divider() }
                Text(message)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .font(.system(size: 13, weight: .semibold))

            VStack(alignment: .leading, spacing: 6) {
                if messages.count > 1 {
                    Text(scrolls ? "\(messages.count) notices · scroll to read all" : "\(messages.count) notices")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                if scrolls {
                    ScrollView(.vertical, showsIndicators: true) { list }
                } else {
                    list
                }
            }

            Spacer(minLength: 4)

            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // A fixed width: with a range, the window's minimum height was computed for the narrowest width and
        // the window grew after it had been placed.
        .frame(width: Self.width)
        .background(
            VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.35), lineWidth: 1)
                )
        )
        .shadow(color: Color.black.opacity(0.25), radius: 8, x: 0, y: 4)
    }
}

// MARK: - Selection Overlay & Error HUD Controller
final class SelectionOverlayController {
    static let shared = SelectionOverlayController()

    private var overlayPanel: SelectionOverlayPanel?
    private var errorHUDPanel: TransientErrorHUDPanel?
    private var errorDismissWorkItem: DispatchWorkItem?

    var isOverlayVisible: Bool {
        overlayPanel?.isVisible ?? false
    }

    var isErrorHUDVisible: Bool {
        errorHUDPanel?.isVisible ?? false
    }

    /// A warning that has no timer and stays until Esc or its close button. A new capture, the overlay and later
    /// messages do not remove it; they are added below it.
    private(set) var isPersistentWarningVisible = false
    private var hudModel = WarningHUDModel()
    private var hudTarget = NSRect.zero
    /// The popover's frame while it is open; the warning window stays off it.
    private var popoverFrame: NSRect?

    /// Called whenever the popover is placed, resized or closed. A visible warning moves out of its way.
    func keepClear(of frame: NSRect?) {
        popoverFrame = frame
        guard frame != nil, let hudPanel = errorHUDPanel else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(hudTarget) }) ?? NSScreen.main
        place(hudPanel, size: hudPanel.frame.size, in: screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
    }

    private func place(_ panel: NSPanel, size: NSSize, in visibleFrame: NSRect) {
        let origin = WarningPlacement.origin(size: size, near: hudTarget, avoiding: popoverFrame, visible: visibleFrame)
        panel.setFrame(NSRect(origin: CGPoint(x: round(origin.x), y: round(origin.y)), size: size), display: true)
    }

    // MARK: - Overlay Management
    func showOverlay(at rect: NSRect) {
        if !hudModel.keepsWarning { hideErrorHUD() }

        // Ensure minimum dimensions and slight padding for aesthetics
        let paddedRect = NSRect(
            x: rect.origin.x - 2,
            y: rect.origin.y - 2,
            width: max(rect.width + 4, 24),
            height: max(rect.height + 4, 16)
        )

        if overlayPanel == nil {
            let panel = SelectionOverlayPanel(contentRect: paddedRect)
            panel.contentView = NSHostingView(rootView: PulsingSelectionHighlightView())
            self.overlayPanel = panel
        } else {
            overlayPanel?.setFrame(paddedRect, display: true, animate: false)
        }

        overlayPanel?.orderFrontRegardless()
    }

    func hideOverlay() {
        overlayPanel?.orderOut(nil)
        overlayPanel = nil
    }

    // MARK: - Error HUD Management
    func showErrorHUD(message: String, near targetRect: NSRect, persistent: Bool = false) {
        hideOverlay()
        errorDismissWorkItem?.cancel()
        errorDismissWorkItem = nil
        hudModel.show(message, persistent: persistent)
        let persistent = hudModel.keepsWarning
        isPersistentWarningVisible = persistent

        if errorHUDPanel == nil {
            errorHUDPanel = TransientErrorHUDPanel()
        }

        guard let hudPanel = errorHUDPanel else { return }

        // Compute positioning anchored near the selection
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(targetRect) }) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 8
        let layout = TransientErrorHUDView.layout(
            messages: hudModel.entries,
            maxHeight: min(WarningHUDModel.maxHeight, visibleFrame.height - 2 * margin)
        )
        let hudSize = NSSize(width: TransientErrorHUDView.width, height: layout.height)
        hudPanel.contentView = NSHostingView(rootView: TransientErrorHUDView(
            messages: hudModel.entries,
            scrolls: layout.scrolls,
            onDismiss: { [weak self] in
                self?.hideErrorHUD()
            }
        ))

        hudTarget = targetRect
        place(hudPanel, size: hudSize, in: visibleFrame)
        hudPanel.orderFrontRegardless()

        if persistent { return }

        // Auto-dismiss, later for longer text
        let workItem = DispatchWorkItem { [weak self] in
            self?.hideErrorHUD()
        }
        self.errorDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + WarningHUDModel.displaySeconds(for: message), execute: workItem)
    }

    func hideErrorHUD() {
        errorDismissWorkItem?.cancel()
        errorDismissWorkItem = nil
        isPersistentWarningVisible = false
        hudModel.hide()
        errorHUDPanel?.orderOut(nil)
        errorHUDPanel = nil
    }
}

extension SelectionOverlayController: ErrorHUDControlling {}
