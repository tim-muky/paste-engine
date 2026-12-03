import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// Compact capsule that shows a shortcut as keycaps and records a new one.
///
/// Click → "Type shortcut…" (accent ring, gentle pulse, live modifiers). The next valid combo
/// updates the binding; ⎋, clicking elsewhere or leaving the window cancels; invalid combos shake,
/// flash red with a short reason and keep recording. Global hot keys are suspended while recording
/// so an existing shortcut can be re-recorded instead of firing.
struct HotKeyRecorder: View {
    @Binding private var combo: KeyCombo
    private let defaultCombo: KeyCombo?
    private let validator: ((KeyCombo) -> String?)?

    @State private var model = HotKeyRecorderModel()
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    /// - Parameters:
    ///   - combo: the shortcut being edited.
    ///   - defaultCombo: when set, a small reset button appears whenever `combo` differs from it.
    ///   - validator: extra check after the built-in ones; return nil to accept, or a short reason
    ///     (≤ ~16 characters, e.g. "Already in use") to reject.
    init(combo: Binding<KeyCombo>, defaultCombo: KeyCombo? = nil, validator: ((KeyCombo) -> String?)? = nil) {
        _combo = combo
        self.defaultCombo = defaultCombo
        self.validator = validator
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggleRecording) { field }
                .buttonStyle(.plain)
                .background(HotKeyRecorderAnchor(model: model))
                .accessibilityLabel("Keyboard shortcut")
                .accessibilityValue(model.isRecording ? "Recording" : combo.spokenDescription)
                .accessibilityHint(model.isRecording
                    ? "Type the new shortcut, or press Escape to cancel."
                    : "Click to record a new shortcut.")
                .help(model.isRecording ? "Type a shortcut — ⎋ cancels" : "Click to change")

            if showsReset, let defaultCombo {
                Button {
                    model.cancel()
                    combo = defaultCombo
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .font(.system(size: 13))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Reset to \(defaultCombo.displayString)")
                .accessibilityLabel("Reset shortcut to \(defaultCombo.spokenDescription)")
                .transition(.opacity.combined(with: .scale(scale: 0.7)))
            }
        }
        .animation(.snappy(duration: 0.2), value: showsReset)
        .onDisappear { model.cancel() }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { model.cancel() }
        }
    }

    private var showsReset: Bool {
        guard let defaultCombo else { return false }
        return !model.isRecording && combo != defaultCombo
    }

    // MARK: Field

    private var field: some View {
        HStack(spacing: 3) {
            if model.isRecording {
                recordingContent
            } else {
                ForEach(Array(combo.keyCaps.enumerated()), id: \.offset) { _, cap in
                    RecorderKeyCap(label: cap)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(minWidth: 108, minHeight: 26)
        .background {
            Capsule().fill(fillColor)
        }
        .overlay {
            Capsule().strokeBorder(strokeColor, lineWidth: model.isRecording ? 1.5 : 1)
        }
        .overlay {
            if model.isRecording, model.rejectionMessage == nil, !reduceMotion {
                RecorderPulseRing()
            }
        }
        .contentShape(Capsule())
        .modifier(RecorderShakeEffect(animatableData: CGFloat(model.shakes)))
        .onHover { isHovering = $0 }
        .animation(.snappy(duration: 0.18), value: model.isRecording)
        .animation(.snappy(duration: 0.15), value: model.liveModifiers)
        .animation(.easeOut(duration: 0.2), value: model.rejectionMessage)
    }

    @ViewBuilder
    private var recordingContent: some View {
        if let message = model.rejectionMessage {
            Text(message)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.red)
                .lineLimit(1)
                .padding(.horizontal, 3)
                .transition(.opacity)
        } else if model.liveModifiers != 0 {
            ForEach(KeyCombo.modifierSymbols(for: model.liveModifiers), id: \.self) { symbol in
                RecorderKeyCap(label: symbol, emphasized: true)
            }
            Text("…")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        } else {
            Text("Type shortcut…")
                .font(.system(size: 12, weight: .regular, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 3)
        }
    }

    private var fillColor: Color {
        if model.rejectionMessage != nil { return Color.red.opacity(0.08) }
        if model.isRecording { return Theme.brand.opacity(0.08) }
        return Color.primary.opacity(isHovering && isEnabled ? 0.07 : 0.04)
    }

    private var strokeColor: Color {
        if model.rejectionMessage != nil { return Color.red.opacity(0.85) }
        if model.isRecording { return Theme.brand }
        return Color.primary.opacity(0.1)
    }

    private func toggleRecording() {
        if model.isRecording {
            model.cancel()
        } else {
            let binding = $combo
            model.start(reduceMotion: reduceMotion, validator: validator) { newCombo in
                binding.wrappedValue = newCombo
            }
        }
    }
}

// MARK: - Recording state

@MainActor @Observable
private final class HotKeyRecorderModel {
    private(set) var isRecording = false
    private(set) var liveModifiers: UInt32 = 0
    private(set) var rejectionMessage: String?
    private(set) var shakes = 0

    /// Invisible view behind the field: tells us its window and frame for click-outside detection.
    @ObservationIgnored weak var anchorView: NSView?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var hotKeysSuspended = false
    @ObservationIgnored private var commit: ((KeyCombo) -> Void)?
    @ObservationIgnored private var validator: ((KeyCombo) -> String?)?
    @ObservationIgnored private var reduceMotion = false
    @ObservationIgnored private var clearRejectionTask: Task<Void, Never>?

    func start(reduceMotion: Bool, validator: ((KeyCombo) -> String?)?, commit: @escaping (KeyCombo) -> Void) {
        guard !isRecording else { return }
        self.reduceMotion = reduceMotion
        self.validator = validator
        self.commit = commit
        liveModifiers = 0
        rejectionMessage = nil

        if !hotKeysSuspended {
            HotKeyCenter.shared.suspendAll()
            hotKeysSuspended = true
        }

        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            // Local monitors run on the main thread inside -[NSApplication sendEvent:].
            let passThrough = MainActor.assumeIsolated { self.handle(event) }
            return passThrough ? event : nil
        }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        })
        if let window = anchorView?.window {
            observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            })
        }
        isRecording = true
    }

    /// Stops recording without changing the binding. Safe to call at any time.
    func cancel() {
        guard isRecording || monitor != nil || hotKeysSuspended else { return }
        tearDown()
        isRecording = false
        liveModifiers = 0
        rejectionMessage = nil
    }

    private func tearDown() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if hotKeysSuspended {
            HotKeyCenter.shared.resumeAll()
            hotKeysSuspended = false
        }
        clearRejectionTask?.cancel()
        clearRejectionTask = nil
        commit = nil
        validator = nil
    }

    isolated deinit {
        tearDown()
    }

    /// Returns true when the event should continue to the app, false to swallow it.
    private func handle(_ event: NSEvent) -> Bool {
        guard isRecording else { return true }
        switch event.type {
        case .flagsChanged:
            liveModifiers = KeyCombo.carbonModifierMask(for: event.modifierFlags)
            if liveModifiers != 0, rejectionMessage != nil { clearRejection() }
            return true

        case .keyDown:
            // Swallow every key while recording so nothing (⌘W, ⌘Q, typing…) reaches the window.
            if event.isARepeat { return false }
            let modifiers = KeyCombo.carbonModifierMask(for: event.modifierFlags)
            if Int(event.keyCode) == kVK_Escape, modifiers == 0 {
                cancel()
                return false
            }
            guard let candidate = KeyCombo(event: event) else { return false }
            if let issue = candidate.globalShortcutIssue {
                reject(issue.message)
                return false
            }
            if let reason = validator?(candidate) {
                reject(reason)
                return false
            }
            let commit = self.commit
            cancel()               // resumes hot keys before the new combo gets registered
            commit?(candidate)
            return false

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // Clicks on the field itself toggle via the button action; anything else cancels.
            if !isInsideField(event) { cancel() }
            return true

        default:
            return true
        }
    }

    private func isInsideField(_ event: NSEvent) -> Bool {
        guard let view = anchorView, let window = view.window, event.window === window else { return false }
        return view.convert(view.bounds, to: nil).contains(event.locationInWindow)
    }

    private func reject(_ message: String) {
        rejectionMessage = message
        if !reduceMotion {
            withAnimation(.linear(duration: 0.36)) { shakes &+= 1 }
        }
        clearRejectionTask?.cancel()
        clearRejectionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            self?.clearRejection()
        }
    }

    private func clearRejection() {
        clearRejectionTask?.cancel()
        clearRejectionTask = nil
        rejectionMessage = nil
    }
}

// MARK: - Pieces

/// Zero-size-cost NSView behind the field. Never hit-tests, so it can't steal the button's clicks.
private struct HotKeyRecorderAnchor: NSViewRepresentable {
    let model: HotKeyRecorderModel

    func makeNSView(context: Context) -> NSView {
        let view = HotKeyRecorderAnchorView()
        model.anchorView = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if model.anchorView !== nsView { model.anchorView = nsView }
    }
}

private final class HotKeyRecorderAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}

/// Small keycap: rounded 5 pt, hairline stroke, subtle fill, SF Rounded.
private struct RecorderKeyCap: View {
    let label: String
    var emphasized = false

    var body: some View {
        Text(label)
            .font(.system(size: 11.5, weight: .medium, design: .rounded))
            .foregroundStyle(emphasized ? Theme.brand : Color.primary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, label.count > 1 ? 5 : 3)
            .frame(minWidth: 18, minHeight: 18)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(emphasized ? 0.04 : 0.06))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(emphasized ? Theme.brand.opacity(0.35) : Color.primary.opacity(0.12), lineWidth: 1)
            }
    }
}

/// Soft accent glow that breathes while recording.
private struct RecorderPulseRing: View {
    @State private var bright = false

    var body: some View {
        Capsule()
            .stroke(Theme.brand.opacity(0.45), lineWidth: 3)
            .blur(radius: 1.5)
            .padding(-1.5)
            .opacity(bright ? 0.9 : 0.15)
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { bright = true }
            }
    }
}

/// Horizontal shake; animate `animatableData` by +1 for one shake.
private struct RecorderShakeEffect: GeometryEffect {
    var travel: CGFloat = 5
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: travel * sin(animatableData * .pi * 3), y: 0))
    }
}
