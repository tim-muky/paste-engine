import SwiftUI

// MARK: - Fill form

/// "Fill in the blanks": one field per user variable, built-ins as read-only chips, and a live preview
/// of the rendered prompt. ↩ moves to the next field and, on the last one, runs the action that opened
/// the form (`controller.fillAction`: Paste, Copy or Open in …), ⇥ cycles fields, ⌘↩ copies,
/// ⌥↩ opens in the default AI, ⎋ returns to the list.
struct QuickPanelFillForm: View {
    let controller: QuickPanelController
    let prompt: Prompt
    var focus: FocusState<QuickPanelFocus?>.Binding

    private var model: AppModel { controller.model }

    var body: some View {
        let variables = PromptTemplate.variables(in: prompt.body)
        let userVariables = variables.filter { !$0.isBuiltin }
        let builtins = variables.filter(\.isBuiltin)
        VStack(spacing: 0) {
            header(total: userVariables.count, filled: filledCount(userVariables))
                .padding(.horizontal, QuickPanelMetrics.previewPadding)
                .padding(.top, 12)
                .padding(.bottom, 10)

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(userVariables) { variable in
                            QuickPanelFillField(controller: controller, variable: variable,
                                                isLast: variable.key == userVariables.last?.key, focus: focus)
                                .id(variable.key)
                        }
                        if !builtins.isEmpty {
                            builtinSection(builtins)
                        }
                        previewSection(variables)
                    }
                    .padding(.horizontal, QuickPanelMetrics.previewPadding)
                    .padding(.top, 2)
                    .padding(.bottom, 14)
                }
                .scrollIndicators(.automatic)
                .mask(QuickPanelBottomFade(height: 14))
                .onChange(of: controller.activeFieldKey) { _, key in
                    // Keep the field being filled in view while tabbing through many blanks.
                    guard let key else { return }
                    controller.animate(Theme.Motion.smooth) { proxy.scrollTo(key, anchor: .center) }
                }
            }

            HairlineDivider()
            actionBar
                .padding(.horizontal, QuickPanelMetrics.previewPadding - 4)
                .frame(height: 44)
        }
        .onAppear { controller.prepareFill(for: prompt, focusFirstField: false) }
    }

    private func filledCount(_ variables: [PromptVariable]) -> Int {
        variables.filter { controller.isFilled($0) }.count
    }

    // MARK: Header

    private func header(total: Int, filled: Int) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Button { controller.cancelFill() } label: {
                Label("Back to Prompts", systemImage: "chevron.left")
            }
            .buttonStyle(.hoverIcon(size: 26))
            .labelStyle(.iconOnly)
            .help("Back  Esc")
            .padding(.leading, -6)

            VStack(alignment: .leading, spacing: 1) {
                Text("Fill in the blanks")
                    .font(.system(size: 15, weight: .semibold))
                Text(prompt.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if total > 0 {
                QuickPanelFillProgress(filled: filled, total: total)
            }
        }
    }

    // MARK: Built-ins

    private func builtinSection(_ builtins: [PromptVariable]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Filled in automatically")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            QuickPanelFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(builtins) { variable in
                    if let builtin = variable.builtin {
                        QuickPanelBuiltinChip(builtin: builtin,
                                              value: controller.fillValues[variable.key] ?? builtin.value(in: controller.fillContext),
                                              withheld: builtin == .clipboard && controller.fillClipboardWithheld)
                    }
                }
            }
        }
    }

    // MARK: Preview

    private func previewSection(_ variables: [PromptVariable]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Preview")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            // Same values as the ones sent: a cleared field shows (and sends) its default.
            Text(QuickPanelRenderedPreview.make(body: prompt.body, values: controller.renderValues,
                                                context: controller.fillContext,
                                                clipboardWithheld: controller.fillClipboardWithheld))
                .font(Theme.Typography.preview)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .cardBackground(cornerRadius: Theme.Radius.row + 2)
        }
    }

    // MARK: Actions

    /// The filled button is the action that opened the form (↩ on the last field runs it); the other
    /// two stay available as quiet buttons to its left.
    private var actionBar: some View {
        let target = model.preferences.defaultAITarget
        let primary = controller.fillAction
        let primaryIsAI = if case .openInAI = primary { true } else { false }
        return HStack(spacing: Theme.Spacing.s) {
            Spacer(minLength: 0)
            if primary != .paste {
                Button { controller.submitFill(.paste) } label: {
                    Label("Paste", systemImage: "arrow.turn.down.left")
                }
                .buttonStyle(.subtle)
                .help("Paste")
            }
            if primary != .copy {
                Button { controller.submitFill(.copy) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .buttonStyle(.subtle)
                    .help("Copy  ⌘↩")
            }
            if !primaryIsAI {
                QuickPanelAIButton(target: target) { item in controller.submitFill(.openInAI(item)) }
                    .help("Open in \(target.title)  ⌥↩")
            }
            Button { controller.submitFill(primary) } label: {
                Label(controller.title(for: primary), systemImage: controller.systemImage(for: primary))
            }
            .buttonStyle(.filledPrompt)
            .help("\(controller.title(for: primary))  ↩ on the last field")
        }
    }
}

// MARK: - Field

private struct QuickPanelFillField: View {
    let controller: QuickPanelController
    let variable: PromptVariable
    let isLast: Bool
    var focus: FocusState<QuickPanelFocus?>.Binding

    private var isActive: Bool { controller.activeFieldKey == variable.key }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(variable.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Spacer(minLength: 0)
                if isActive {
                    hint
                        .transition(.opacity)
                }
            }
            if variable.isChoice {
                choice
            } else {
                textField
            }
        }
        .animation(Theme.Motion.hover, value: isActive)
    }

    @ViewBuilder
    private var hint: some View {
        if variable.isChoice {
            Text("← → to choose").font(.caption2).foregroundStyle(.secondary)
        } else if variable.isMultiline {
            Text("⇧↩ new line").font(.caption2).foregroundStyle(.secondary)
        } else if isLast {
            Text("↩ to \(lastFieldVerb)").font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// "paste", "copy", "open in Claude" — what ↩ on the last field does.
    private var lastFieldVerb: String {
        switch controller.fillAction {
        case .paste: controller.state.hasPasteTarget ? "paste" : "copy"
        case .copy: "copy"
        case let .openInAI(target): "open in \((target ?? controller.model.preferences.defaultAITarget).title)"
        }
    }

    private var textField: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
        return TextField("", text: controller.binding(for: variable.key),
                         prompt: Text(placeholder),
                         axis: variable.isMultiline ? .vertical : .horizontal)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .lineLimit(variable.isMultiline ? 3...6 : 1...1)
            .focused(focus, equals: .field(variable.key))
            .focusEffectDisabled()
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(shape.fill(isActive ? Color.primary.opacity(0.06) : Theme.subtleFill))
            .overlay(shape.strokeBorder(isActive ? Theme.promptAccent.opacity(0.65) : Theme.hairlineStrong,
                                        lineWidth: isActive ? 1 : 0.5))
            .overlay {
                if isActive {
                    shape.strokeBorder(Theme.promptAccent.opacity(0.18), lineWidth: 3).padding(-2)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(Text(variable.displayName))
    }

    private var placeholder: String {
        if let fallback = variable.defaultValue, !fallback.isEmpty { return fallback }
        return variable.isMultiline ? "Type or paste \(variable.displayName.lowercased())…"
            : "\(variable.displayName)…"
    }

    private var choice: some View {
        let selected = controller.fillValues[variable.key]
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.chip + 2, style: .continuous)
        return QuickPanelFlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(variable.options, id: \.self) { option in
                FilterChip(title: option, isSelected: option == selected, tint: Theme.promptAccent) {
                    controller.animate(Theme.Motion.snappy) { controller.fillValues[variable.key] = option }
                    controller.activateField(variable.key)
                }
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(isActive ? Color.primary.opacity(0.04) : .clear))
        .overlay(shape.strokeBorder(isActive ? Theme.promptAccent.opacity(0.5) : .clear, lineWidth: 1))
        .padding(-4)
        .focusable()
        .focused(focus, equals: .field(variable.key))
        .focusEffectDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(variable.displayName))
    }
}

// MARK: - Pieces

/// "2 of 3" with a tiny progress ring.
private struct QuickPanelFillProgress: View {
    let filled: Int
    let total: Int

    var body: some View {
        HStack(spacing: 5) {
            ZStack {
                Circle().stroke(Theme.promptAccent.opacity(0.18), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: total == 0 ? 0 : CGFloat(filled) / CGFloat(total))
                    .stroke(Theme.promptAccent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 12, height: 12)
            Text("\(filled) of \(total)")
                .font(Theme.Typography.numeric)
                .foregroundStyle(.secondary)
        }
        .animation(Theme.Motion.snappy, value: filled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(filled) of \(total) blanks filled"))
    }
}

/// Read-only chip for an automatically filled variable: symbol, name, resolved value. A clipboard
/// that holds a secret (or a concealed / excluded copy) is shown masked and is not inserted.
private struct QuickPanelBuiltinChip: View {
    let builtin: BuiltinVariable
    let value: String
    var withheld = false

    var body: some View {
        let collapsed = value.split(whereSeparator: \.isNewline).joined(separator: " ")
        let shown = withheld ? "Holds a secret — not inserted"
            : collapsed.isEmpty ? "Empty" : String(collapsed.prefix(60)) + (collapsed.count > 60 ? "…" : "")
        HStack(spacing: 5) {
            Image(systemName: withheld ? "eye.slash" : builtin.systemImage)
                .font(.system(size: 10, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
            Text(builtin.displayName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(shown)
                .font(.system(size: 11))
                .foregroundStyle(withheld ? AnyShapeStyle(Theme.warning)
                                 : collapsed.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(Capsule(style: .continuous).fill(Theme.subtleFill))
        .overlay(Capsule(style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .help(withheld ? "The clipboard looks like a password, key or card number, or came from an app you excluded. It is left out of the prompt."
                       : builtin.explanation)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rendered preview

/// The prompt rendered with the current values; substituted values are tinted, empty blanks show
/// their name as a quiet placeholder. Long values are shortened for display only.
@MainActor
enum QuickPanelRenderedPreview {
    static func make(body: String, values: [String: String], context: TemplateContext,
                     clipboardWithheld: Bool = false) -> AttributedString {
        var result = AttributedString()
        var cursor = body.startIndex
        var budget = 3_000
        for range in PromptTemplate.tokenRanges(in: body) {
            guard budget > 0 else { break }
            let literal = String(body[cursor..<range.lowerBound])
            result.append(AttributedString(String(literal.prefix(budget))))
            budget -= literal.count
            let token = String(body[range])
            let rendered = PromptTemplate.render(token, values: values, context: context)
            if rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let variable = PromptTemplate.variables(in: token).first
                let name = variable?.displayName ?? "blank"
                let masked = clipboardWithheld && variable?.builtin == .clipboard
                var placeholder = AttributedString(masked ? "‹secret left out›" : "‹\(name)›")
                placeholder.foregroundColor = Theme.promptAccent.opacity(0.75)
                placeholder.backgroundColor = Theme.promptAccent.opacity(0.10)
                result.append(placeholder)
            } else {
                let shown = rendered.count > 240 ? String(rendered.prefix(240)) + "…" : rendered
                var value = AttributedString(shown)
                value.foregroundColor = Theme.promptAccent
                result.append(value)
                budget -= shown.count
            }
            cursor = range.upperBound
        }
        if budget > 0, cursor < body.endIndex {
            result.append(AttributedString(String(body[cursor...].prefix(budget))))
        } else if budget <= 0 {
            result.append(AttributedString("…"))
        }
        return result
    }
}
