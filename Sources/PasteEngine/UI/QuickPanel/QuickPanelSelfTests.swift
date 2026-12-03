import Foundation

/// Self tests for the Quick Panel's decision logic (pure: no windows, no pasteboard, no vault).
/// Registered in `SelfTestRunner.runAll()`.
@MainActor
enum QuickPanelSelfTests {
    private static let module = "QuickPanel"

    static func run() async -> [SelfTestResult] {
        pasteTests() + promptRoutingTests() + fillValueTests() + filterCycleTests()
    }

    private static func result(_ name: String, _ passed: Bool, _ detail: String = "") -> SelfTestResult {
        SelfTestResult(module: module, name: name, passed: passed, detail: detail)
    }

    // MARK: ↩ / ⇧↩ on clips

    private static func pasteTests() -> [SelfTestResult] {
        let plain = ClipItem(contentType: .text, category: .plain, text: "hi", contentHash: "qp-plain")
        let rich = ClipItem(contentType: .text, category: .richText, text: "hi", rtfData: Data([1]), contentHash: "qp-rich")
        let file = ClipItem(contentType: .file, category: .file, text: "/tmp/a", filePaths: ["/tmp/a"], contentHash: "qp-file")
        let image = ClipItem(contentType: .image, category: .image, contentHash: "qp-image")
        var scanned = image
        scanned.ocrText = "Invoice 42"
        let paste = QuickPanelController.pastesPlainText
        return [
            result("↩ keeps formatting, ⇧↩ pastes plain (default off)",
                   !paste(rich, false, false) && paste(rich, true, false)),
            result("Plain-text default: ↩ plain, ⇧↩ with formatting",
                   paste(rich, false, true) && !paste(rich, true, true)),
            result("Plain-text default never turns files or images into text on ↩",
                   !paste(file, false, true) && !paste(image, false, true) && !paste(scanned, false, true)),
            result("⇧↩ on a file pastes its paths, on a scanned image its text",
                   paste(file, true, true) && paste(scanned, true, false)),
            result("⇧↩ is offered only when it differs from ↩",
                   QuickPanelController.hasAlternatePaste(rich) && QuickPanelController.hasAlternatePaste(file)
                       && QuickPanelController.hasAlternatePaste(scanned)
                       && !QuickPanelController.hasAlternatePaste(plain)
                       && !QuickPanelController.hasAlternatePaste(image)),
        ]
    }

    // MARK: Prompt actions never send blank variables

    private static func promptRoutingTests() -> [SelfTestResult] {
        let decision = Prompt(title: "Decide", body: "Help me make this decision: {{decision}}")
        let builtinOnly = Prompt(title: "Summarize", body: "Summarize:\n{{clipboard}}")
        let plain = Prompt(title: "Plain", body: "Say hi")
        let route = QuickPanelController.route
        return [
            result("⌥↩ on a prompt with variables opens the form, Open in AI preset",
                   route(.openInAI(nil), decision) == .fill(.openInAI(nil))),
            result("⌘↩ on a prompt with variables opens the form, Copy preset",
                   route(.copy, decision) == .fill(.copy)),
            result("Prompts with nothing to type run right away",
                   route(.openInAI(.chatgpt), plain) == .run(.openInAI(.chatgpt))
                       && route(.copy, builtinOnly) == .run(.copy) && route(.paste, plain) == .run(.paste)),
        ]
    }

    // MARK: Cleared fields fall back to their default

    private static func fillValueTests() -> [SelfTestResult] {
        let body = "Goal: {{goal:Ship it}}. Tone: {{tone|Warm|Formal}}. Hi {{name}}!"
        let variables = PromptTemplate.variables(in: body)
        let context = TemplateContext()
        func rendered(_ values: [String: String]) -> String {
            PromptTemplate.render(body, values: QuickPanelController.effectiveValues(values, variables: variables),
                                  context: context)
        }
        let cleared = rendered(["goal": "  ", "tone": "Formal", "name": ""])
        let typed = rendered(["goal": "Launch", "tone": "Warm", "name": "Ada"])
        return [
            result("A cleared field with a default renders the default", cleared == "Goal: Ship it. Tone: Formal. Hi !",
                   cleared),
            result("Typed values win over defaults", typed == "Goal: Launch. Tone: Warm. Hi Ada!", typed),
        ]
    }

    // MARK: ← / → filter cycling

    private static func filterCycleTests() -> [SelfTestResult] {
        let filters: [ClipFilter] = [.all, .pinned, .text]
        func cycled(_ items: [ClipFilter], _ current: ClipFilter, _ delta: Int) -> ClipFilter? {
            QuickPanelController.cycled(items, from: current, by: delta)
        }
        return [
            result("→ steps forward, ← back, both wrap",
                   cycled(filters, .all, 1) == .pinned && cycled(filters, .text, 1) == .all
                       && cycled(filters, .all, -1) == .text),
            result("An unknown current filter starts from the first chip", cycled(filters, .images, 1) == .pinned),
        ]
    }
}
