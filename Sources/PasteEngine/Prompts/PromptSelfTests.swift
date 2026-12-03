import AppKit
import Foundation

/// Self tests for the prompt engine. Pure computation: no pasteboard, files, Keychain or network.
enum PromptSelfTests {
    @MainActor
    static func run() async -> [SelfTestResult] {
        var recorder = PromptTestRecorder()
        templateParsing(&recorder)
        templateRendering(&recorder)
        placeholderNormalization(&recorder)
        promptScores(&recorder)
        titlesTagsCollections(&recorder)
        seedLibrary(&recorder)
        exchange(&recorder)
        return recorder.results
    }

    // MARK: - Template parsing

    private static func templateParsing(_ t: inout PromptTestRecorder) {
        let simple = PromptTemplate.variables(in: "Hello {{name}}, welcome!")
        t.equal("template: single variable", simple.map(\.key), ["name"])

        let spaced = PromptTemplate.variables(in: "Write for {{  Target   Audience  }} please")
        t.equal("template: whitespace tolerated + key normalized", spaced.first?.key, "target audience")
        t.equal("template: displayName from spaced name", spaced.first?.displayName, "Target audience")
        t.equal("template: displayName snake_case", PromptTemplate.displayName(for: "target_audience"), "Target audience")
        t.equal("template: displayName kebab-case", PromptTemplate.displayName(for: "target-audience"), "Target audience")
        t.equal("template: displayName camelCase", PromptTemplate.displayName(for: "targetAudience"), "Target audience")
        t.equal("template: displayName SHOUTING with acronym", PromptTemplate.displayName(for: "API_KEY"), "API key")

        let withDefault = PromptTemplate.variables(in: "Tone: {{tone:friendly and warm}}").first
        t.check("template: default value", withDefault?.defaultValue == "friendly and warm" && withDefault?.options == [],
                "got \(String(describing: withDefault?.defaultValue))")

        let choice = PromptTemplate.variables(in: "{{tone|Formal|Casual|Playful}}").first
        t.check("template: choice options, no default",
                choice?.options == ["Formal", "Casual", "Playful"] && choice?.defaultValue == nil && choice?.isChoice == true,
                "got \(String(describing: choice?.options))")
        t.equal("template: empty options dropped", PromptTemplate.variables(in: "{{x| A || B |}}").first?.options, ["A", "B"])
        t.equal("template: default may contain colons", PromptTemplate.variables(in: "{{start:9:30}}").first?.defaultValue, "9:30")
        t.equal("template: options may contain colons", PromptTemplate.variables(in: "{{slot|9:00|10:00}}").first?.options,
                ["9:00", "10:00"])
        t.check("template: empty default is nil", PromptTemplate.variables(in: "{{name:}}").first.map { $0.defaultValue == nil } == true)
        t.equal("template: newline whitespace inside braces", PromptTemplate.variables(in: "{{\n  topic \n}}").first?.key, "topic")

        // Multiline detection
        let multi = Dictionary(uniqueKeysWithValues: PromptTemplate.variables(
            in: "{{article text}} {{tone}} {{code}} {{zip code}} {{email}} {{x:line one\nline two}} {{clip}} {{Notizen}}")
            .map { ($0.key, $0.isMultiline) })
        t.check("template: multiline keywords", multi["article text"] == true && multi["code"] == true
                && multi["email"] == true && multi["notizen"] == true, "\(multi)")
        t.check("template: single-line names", multi["tone"] == false && multi["zip code"] == false, "\(multi)")
        t.check("template: multiline from default / clipboard", multi["x"] == true && multi["clip"] == true, "\(multi)")

        // Built-ins and aliases
        let aliasCases: [(String, BuiltinVariable)] = [
            ("clipboard", .clipboard), ("Clip", .clipboard), ("Zwischenablage", .clipboard), ("DATE", .date),
            ("datum", .date), ("today", .date), ("Heute", .date), ("time", .time), ("Uhrzeit", .time), ("zeit", .time),
            ("datetime", .datetime), ("date_time", .datetime), ("weekday", .weekday), ("Wochentag", .weekday),
            ("app", .app), ("App", .app),
        ]
        for (name, expected) in aliasCases {
            let variable = PromptTemplate.variables(in: "{{\(name)}}").first
            t.equal("template: built-in alias '\(name)'", variable?.builtin, expected)
        }
        t.check("template: non-built-in has no builtin", PromptTemplate.variables(in: "{{topic}}").first?.builtin == nil)
        var aliasOwners: [String: BuiltinVariable] = [:]
        var aliasClash = false
        for builtin in BuiltinVariable.allCases {
            for name in builtin.allNames {
                if let owner = aliasOwners[name], owner != builtin { aliasClash = true }
                aliasOwners[name] = builtin
            }
        }
        t.check("template: aliases are unambiguous", !aliasClash)

        // Duplicates & order
        t.equal("template: duplicates collapse by key", PromptTemplate.variables(in: "{{a}} {{A}} {{ a }}").count, 1)
        t.equal("template: first-appearance order", PromptTemplate.variables(in: "{{b}} {{a}} {{b}} {{c}}").map(\.key),
                ["b", "a", "c"])
        t.equal("template: duplicate merges later default",
                PromptTemplate.variables(in: "{{x}} then {{x:fallback}}").first?.defaultValue, "fallback")

        // Umlauts & Unicode normalization
        let umlaut = PromptTemplate.variables(in: "{{Größe}} und {{Gro\u{0308}ße}}")
        t.check("template: umlaut names + NFC keys", umlaut.count == 1 && umlaut.first?.key == "größe"
                && umlaut.first?.displayName == "Größe", "\(umlaut.map(\.key))")

        // Malformed braces are not variables
        let malformed = ["{{}}", "{{ }}", "{{name", "name}}", "{name}", "{{a.b}}", "{{#each items}}", "{{na{me}}",
                         "{{> partial}}", "{{" + String(repeating: "x", count: 80) + "}}", "{\"a\": {\"b\": 1}}"]
        for sample in malformed {
            t.check("template: malformed '\(sample.prefix(20))' ignored",
                    PromptTemplate.variables(in: sample).isEmpty && !PromptTemplate.hasVariables(sample))
        }

        let ranges = PromptTemplate.tokenRanges(in: "A {{x}} B {{y:1}} C {{bad.name}}")
        let rangeSource = "A {{x}} B {{y:1}} C {{bad.name}}"
        let rangeTexts = PromptTemplate.tokenRanges(in: rangeSource).map { String(rangeSource[$0]) }
        t.check("template: tokenRanges", ranges.count == 2 && rangeTexts == ["{{x}}", "{{y:1}}"], "\(rangeTexts)")
        t.check("template: hasVariables", PromptTemplate.hasVariables("x {{y}}") && !PromptTemplate.hasVariables("plain {text}"))

        // Pathological input stays fast and safe.
        let start = Date()
        let hostile = String(repeating: "{{a", count: 20_000) + String(repeating: "{", count: 20_000)
        let hostileVariables = PromptTemplate.variables(in: hostile)
        t.check("template: pathological input is fast", hostileVariables.isEmpty && Date().timeIntervalSince(start) < 2,
                String(format: "%.3fs", Date().timeIntervalSince(start)))
    }

    // MARK: - Template rendering

    private static func templateRendering(_ t: inout PromptTestRecorder) {
        let empty = TemplateContext(clipboardText: nil, frontmostAppName: nil)
        t.equal("render: value substituted", PromptTemplate.render("Hi {{name}}!", values: ["name": "Ann"], context: empty), "Hi Ann!")
        t.equal("render: missing value → empty", PromptTemplate.render("Hi {{name}}!", values: [:], context: empty), "Hi !")
        t.equal("render: default used", PromptTemplate.render("Tone: {{tone:warm}}", values: [:], context: empty), "Tone: warm")
        t.equal("render: cleared value → default",
                PromptTemplate.render("Goal: {{goal:Ship it}}", values: ["goal": ""], context: empty), "Goal: Ship it")
        t.equal("render: blank value → first option",
                PromptTemplate.render("{{tone|Formal|Casual}}", values: ["tone": "  "], context: empty), "Formal")
        t.equal("render: cleared value without default stays empty",
                PromptTemplate.render("Hi {{name}}!", values: ["name": ""], context: empty), "Hi !")
        t.equal("render: first option used", PromptTemplate.render("{{tone|Formal|Casual}}", values: [:], context: empty), "Formal")
        t.equal("render: explicit value beats default",
                PromptTemplate.render("{{tone|Formal|Casual}}", values: ["tone": "Casual"], context: empty), "Casual")
        t.equal("render: every occurrence replaced",
                PromptTemplate.render("{{x}}-{{X}}-{{ x }}", values: ["x": "1"], context: empty), "1-1-1")
        t.equal("render: merged default for bare duplicate",
                PromptTemplate.render("{{x}} and {{x:fallback}}", values: [:], context: empty), "fallback and fallback")
        t.equal("render: triple braces keep outer braces",
                PromptTemplate.render("{{{x}}}", values: ["x": "1"], context: empty), "{1}")
        let malformed = "Keep {{a.b}} and {{#if}} and {name} and {{unclosed"
        t.equal("render: malformed braces untouched", PromptTemplate.render(malformed, values: ["name": "Z"], context: empty), malformed)
        t.equal("render: unicode around tokens", PromptTemplate.render("👋 {{name}} 🎉 Größe", values: ["name": "Jörg"], context: empty),
                "👋 Jörg 🎉 Größe")
        t.equal("render: no variables returns body", PromptTemplate.render("Just text.", values: [:], context: empty), "Just text.")

        let clip = TemplateContext(clipboardText: "COPIED {{name}}", frontmostAppName: "Notes")
        t.equal("render: clipboard built-in", PromptTemplate.render("Text: {{clipboard}}", values: [:], context: clip),
                "Text: COPIED {{name}}")
        t.equal("render: substituted values are not re-expanded",
                PromptTemplate.render("{{zwischenablage}} / {{name}}", values: ["name": "X"], context: clip), "COPIED {{name}} / X")
        t.equal("render: built-in override", PromptTemplate.render("{{clip}}", values: ["clip": "mine"], context: clip), "mine")
        t.equal("render: canonical override for alias", PromptTemplate.render("{{clip}}", values: ["clipboard": "canon"], context: clip),
                "canon")
        t.equal("render: app built-in", PromptTemplate.render("In {{app}}", values: [:], context: clip), "In Notes")
        t.equal("render: empty clipboard falls back to default",
                PromptTemplate.render("{{clipboard:nothing copied}}", values: [:], context: empty), "nothing copied")
        t.equal("render: empty clipboard without default", PromptTemplate.render("[{{clipboard}}]", values: [:], context: empty), "[]")

        guard let fixed = ISO8601DateFormatter().date(from: "2026-03-02T14:30:00Z"),
              let utc = TimeZone(identifier: "UTC") else {
            t.check("render: fixed date available", false)
            return
        }
        let english = TemplateContext(now: fixed, locale: Locale(identifier: "en_US"), timeZone: utc)
        let german = TemplateContext(now: fixed, locale: Locale(identifier: "de_DE"), timeZone: utc)
        t.equal("render: date (en_US)", PromptTemplate.render("{{date}}", values: [:], context: english), "March 2, 2026")
        t.equal("render: date alias (de_DE)", PromptTemplate.render("{{Datum}}", values: [:], context: german), "2. März 2026")
        t.equal("render: weekday (en_US)", PromptTemplate.render("{{weekday}}", values: [:], context: english), "Monday")
        t.equal("render: weekday alias (de_DE)", PromptTemplate.render("{{wochentag}}", values: [:], context: german), "Montag")
        let englishTime = PromptTemplate.render("{{time}}", values: [:], context: english)
        t.check("render: time (en_US)", englishTime.contains("2:30") && englishTime.uppercased().contains("PM"), englishTime)
        t.equal("render: time alias (de_DE)", PromptTemplate.render("{{uhrzeit}}", values: [:], context: german), "14:30")
        let dateTime = PromptTemplate.render("{{datetime}}", values: [:], context: german)
        t.check("render: datetime has date and time", dateTime.contains("2026") && dateTime.contains("14:30"), dateTime)

        // initialValues
        let variables = PromptTemplate.variables(in: "{{date}} {{tone|A|B}} {{goal:Ship it}} {{topic}} {{clipboard:none}}")
        let values = PromptTemplate.initialValues(for: variables, context: english)
        t.check("initialValues: built-in, choice, default, empty, fallback",
                values["date"] == "March 2, 2026" && values["tone"] == "A" && values["goal"] == "Ship it"
                    && values["topic"] == "" && values["clipboard"] == "none" && values.count == 5,
                "\(values)")
        let rendered = PromptTemplate.render("{{tone|A|B}} {{topic}}", values: ["topic": "Swift"], context: english)
        t.equal("render: mixed explicit + defaults", rendered, "A Swift")
    }

    // MARK: - Placeholder normalization

    private static func placeholderNormalization(_ t: inout PromptTestRecorder) {
        let cases: [(String, String, String)] = [
            ("ALL CAPS", "Write about [TOPIC].", "Write about {{topic}}."),
            ("multi-word caps", "For [TARGET AUDIENCE] in [CITY]", "For {{target audience}} in {{city}}"),
            ("snake caps", "Name: [PRODUCT_NAME]", "Name: {{product_name}}"),
            ("insert phrase", "[Insert text here]", "{{text}}"),
            ("lowercase insert", "Explain [insert topic] simply", "Explain {{topic}} simply"),
            ("paste your", "Review [paste your code here]", "Review {{code}}"),
            ("your-phrase", "Sign as [Your name]", "Sign as {{your name}}"),
            ("German insert", "[Text hier einfügen]", "{{text}}"),
            ("angle insert phrase", "Summarize <insert article here>", "Summarize {{article}}"),
            ("markdown link untouched", "See [the docs](https://example.com) now", "See [the docs](https://example.com) now"),
            ("markdown CAPS link untouched", "Read [FAQ](https://example.com/faq)", "Read [FAQ](https://example.com/faq)"),
            ("image untouched", "![LOGO](logo.png)", "![LOGO](logo.png)"),
            ("reference link untouched", "[SPEC][1] and\n[SPEC]: https://example.com", "[SPEC][1] and\n[SPEC]: https://example.com"),
            ("checkboxes untouched", "- [ ] open\n- [x] done\n- [X] also", "- [ ] open\n- [x] done\n- [X] also"),
            ("citations untouched", "As shown [1], [12] and [3-5].", "As shown [1], [12] and [3-5]."),
            ("mixed-case prose untouched", "Keep it short [Note: optional] ok", "Keep it short [Note: optional] ok"),
            ("subscript untouched", "Use items[INDEX] and dict[KEY]", "Use items[INDEX] and dict[KEY]"),
            ("TODO untouched", "[TODO] fix [sic]", "[TODO] fix [sic]"),
            ("inline code untouched", "Run `ls [PATH]` on [PATH]", "Run `ls [PATH]` on {{path}}"),
            ("fenced code untouched", "```\nlet a = [FOO]\n```\n[BAR]", "```\nlet a = [FOO]\n```\n{{bar}}"),
            ("xml tags untouched", "<instructions>Be brief</instructions>", "<instructions>Be brief</instructions>"),
            ("wiki link untouched", "See [[TOPIC]]", "See [[TOPIC]]"),
            // A placeholder that spells a built-in is a field to fill in, never a silent auto-fill …
            ("[DATE] is a field", "Event on [DATE] at [LOCATION]", "Event on {{the date}} at {{location}}"),
            ("[Insert date here] is a field", "[Insert date here]", "{{the date}}"),
            ("[TIME] is a field", "[TIME]", "{{the time}}"),
            ("[APPLICATION] is a field", "[APPLICATION]", "{{the application}}"),
            ("[DATE_TIME] is a field", "Logged at [DATE_TIME]", "Logged at {{the date_time}}"),
            ("angle date is a field", "Due <insert date here>", "Due {{the date}}"),
            ("German [Datum einfügen] is a field", "[Datum einfügen]", "{{das datum}}"),
            // … unless the wording explicitly asks for the live value.
            ("[TODAY] stays automatic", "[TODAY]", "{{today}}"),
            ("[CURRENT DATE] stays automatic", "As of [CURRENT DATE]", "As of {{date}}"),
            ("[Insert current time] stays automatic", "[Insert current time]", "{{time}}"),
            ("[CLIPBOARD] stays automatic", "Fix [CLIPBOARD]", "Fix {{clipboard}}"),
        ]
        for (name, input, expected) in cases {
            t.equal("placeholders: \(name)", PromptIntelligence.normalizePlaceholders(input), expected)
        }
        let event = PromptIntelligence.normalizePlaceholders("Announce our event on [DATE] at [TIME] in [APP] and [LOCATION]")
        let eventVariables = PromptTemplate.variables(in: event)
        t.equal("placeholders: built-in words parse as user fields", eventVariables.map(\.key),
                ["the date", "the time", "the app", "location"])
        t.check("placeholders: built-in words never auto-fill", eventVariables.allSatisfy { $0.builtin == nil },
                "\(eventVariables.map { "\($0.key)=\(String(describing: $0.builtin))" })")
        t.equal("placeholders: built-in word field label", eventVariables.first?.displayName, "The date")
        t.equal("placeholders: built-in words idempotent", PromptIntelligence.normalizePlaceholders(event), event)
        let explicit = PromptIntelligence.normalizePlaceholders("[TODAY] [CURRENT TIME] [CLIPBOARD] [Insert current app]")
        t.equal("placeholders: explicit live values stay built-ins", PromptTemplate.variables(in: explicit).map(\.builtin),
                [.date, .time, .clipboard, .app])
        let source = "Write a [TONE] post about [TOPIC] for [TARGET AUDIENCE]. Link: [site](https://a.b)"
        let normalized = PromptIntelligence.normalizePlaceholders(source)
        t.equal("placeholders: converted names parse as variables", PromptTemplate.variables(in: normalized).map(\.key),
                ["tone", "topic", "target audience"])
        t.equal("placeholders: idempotent", PromptIntelligence.normalizePlaceholders(normalized), normalized)
        t.equal("placeholders: plain text unchanged", PromptIntelligence.normalizePlaceholders("No brackets here."), "No brackets here.")
    }

    // MARK: - Prompt score

    private static let positivePrompts: [(String, String)] = [
        ("EN role + clipboard", "You are an expert SEO copywriter. Write a meta description for the following article in under 155 characters:\n\n{{clipboard}}"),
        ("EN summarize", "Summarize the following meeting notes into 5 bullet points. Focus on decisions and action items."),
        ("EN act as", "Act as a senior iOS engineer and review my Swift code for bugs, performance issues and readability. Explain each issue briefly."),
        ("EN translate", "Translate the following text into German. Keep the tone casual and preserve the formatting:\n\n{{clipboard}}"),
        ("EN rewrite", "Rewrite this paragraph to be more concise and persuasive. Keep it under 100 words and avoid jargon."),
        ("EN structured", "Context: We are launching a budgeting app for students.\nTask: Write three taglines.\nTone: Playful\nAudience: College students\nFormat: Numbered list"),
        ("EN explain code", "Explain this code like I'm a junior developer. Go line by line and point out anything unusual:\n\n{{clipboard}}"),
        ("EN give me", "Give me 10 creative names for a coffee shop that focuses on sustainability. Avoid puns."),
        ("EN I want you to act", "I want you to act as a travel guide. I will write you my location and you will suggest a place to visit near my location."),
        ("EN bracket template", "Write a blog post about [TOPIC] for [TARGET AUDIENCE]. Use a friendly tone and include 3 actionable tips."),
        ("EN your task", "Your task is to turn customer feedback into a prioritized list of product improvements. Group similar issues and estimate impact."),
        ("EN please proofread", "Please proofread the text below and fix grammar and spelling mistakes. Keep my tone and don't change the meaning."),
        ("EN heading + role", "# Cold Email Writer\nYou are a B2B sales expert. Write a short cold email to [COMPANY] about [PRODUCT]. Keep it under 120 words."),
        ("EN system prompt", "You are a helpful assistant. Answer the user's questions about our return policy using only the information below. If you don't know, say so.\n\nPolicy:\n{{clipboard}}"),
        ("DE role", "Du bist ein erfahrener Marketing-Experte. Schreibe drei Varianten eines LinkedIn-Posts über unser neues Produkt. Halte jeden Post unter 100 Wörtern."),
        ("DE summarize", "Fasse den folgenden Text in fünf Stichpunkten zusammen. Konzentriere dich auf Entscheidungen und nächste Schritte:\n\n{{clipboard}}"),
        ("DE email", "Schreibe eine freundliche E-Mail an einen Kunden, der seit zwei Wochen auf seine Bestellung wartet. Entschuldige dich für die Verzögerung und biete einen Rabatt an."),
        ("DE structured", "Kontext: Wir sind ein kleines Café in Hamburg.\nAufgabe: Erstelle fünf Instagram-Captions für unseren neuen Herbstkaffee.\nTon: locker und herzlich\nZielgruppe: Studierende"),
        ("DE agiere als", "Agiere als Karriere-Coach und hilf mir, meinen Lebenslauf für eine Stelle als Produktmanager zu verbessern. Stelle mir zuerst drei Fragen."),
    ]

    private static let negativeTexts: [(String, String)] = [
        ("Swift code", "func greet(name: String) -> String {\n    return \"Hello, \\(name)!\"\n}\n\nlet message = greet(name: \"World\")\nprint(message)"),
        ("JS code", "const total = items.reduce((sum, item) => sum + item.price, 0);\nconsole.log(`Total: ${total}`);\nexport default total;"),
        ("JSON", "{\n  \"name\": \"Paste Engine\",\n  \"version\": \"1.0.0\",\n  \"private\": true,\n  \"scripts\": { \"build\": \"swift build\" }\n}"),
        ("URL", "https://www.example.com/products/search?query=wireless+headphones&sort=price_asc&page=2"),
        ("email addresses", "anna.schmidt@example.com, ben.meyer@example.com, clara.fischer@example.org"),
        ("shopping list", "Milk\nEggs\nBread\nButter\nTomatoes\nOlive oil\nCoffee beans"),
        ("comma shopping list", "Milk, eggs, bread, butter, cheese, apples, bananas and coffee"),
        ("names list", "Anna Schmidt\nBen Meyer\nClara Fischer\nDavid Wagner\nEmma Becker"),
        ("numbers", "4711 0815 1234 5678 9999 0000 1111 2222 3333 4444 5555 6666 7777"),
        ("normal message", "Hey, are we still on for lunch tomorrow? I can be there around 12:30 if that works for you."),
        ("EN email body", "Hi Sarah,\n\nthanks for sending over the contract. I've reviewed it and everything looks good. Could you please send me the signed copy by Friday?\n\nBest regards,\nTim"),
        ("EN email with instructions", "Hi team,\n\nplease write a short summary of your progress by Friday. Keep it under 200 words and include blockers.\n\nThanks,\nTim"),
        ("DE email body", "Hallo Thomas,\n\nvielen Dank für deine Nachricht. Bitte schick mir die Unterlagen bis Freitag, dann kann ich alles vorbereiten.\n\nViele Grüße\nAnna"),
        ("chat transcript", "[10:31] Anna: Did you see the new design?\n[10:32] Ben: Yes, looks great!\n[10:33] Anna: Let's ship it tomorrow then."),
        ("AI transcript", "You said:\nWrite a poem about cats\nChatGPT said:\nHere is a poem about cats.\nYou said:\nMake it shorter"),
        ("assistant answer", "Sure! Here's a summary of the article:\n\n- The council approved the budget.\n- Public transport gets 12 million euros.\n- Road repairs start next spring."),
        ("news paragraph", "The city council approved the new budget on Tuesday, allocating 12 million euros to public transport and road repairs over the next two years."),
        ("to-do list", "- Write the quarterly report\n- Review Ben's pull request\n- Create slides for Monday\n- Call the bank about the loan"),
        ("request to colleague", "Create an account on the website and send me the login details by Friday."),
        ("polite chat", "Can you create a Jira ticket for the login bug and assign it to me? Thanks!"),
        ("you are right", "You are right, I'll fix it tomorrow morning and send you the new version before lunch."),
        ("invitation", "You are invited to Anna's 30th birthday party on Saturday at 7 pm. Please bring a dish to share!"),
        ("form", "Name: John Doe\nEmail: john@example.com\nLanguage: English\nTopic: Billing question\nFormat: PDF"),
        ("stack trace", "Error: Cannot find module 'express'\n    at Function.Module._resolveFilename (node:internal/modules/cjs/loader:1039:15)\n    at Module._load (node:internal/modules/cjs/loader:885:27)"),
        ("recipe", "Preheat the oven to 180°C. Mix the flour and sugar. Add the eggs and stir well. Bake for 25 minutes."),
        ("how-to", "Create a new folder on your desktop. Name it Projects. Then open Terminal and type the following command:"),
        ("DE office note", "Ich bin morgen leider nicht im Büro. Bitte schick mir die Präsentation per E-Mail, dann schaue ich sie mir am Abend an."),
    ]

    private static func promptScores(_ t: inout PromptTestRecorder) {
        let threshold = PromptIntelligence.suggestionThreshold
        t.check("score: threshold ≈ 0.6", abs(threshold - 0.6) < 0.0001)
        for (name, text) in positivePrompts {
            let score = PromptIntelligence.promptScore(for: text, sourceBundleID: nil)
            t.check("score: positive — \(name)", score >= threshold && score <= 1, describe(score, text))
        }
        for (name, text) in negativeTexts {
            let score = PromptIntelligence.promptScore(for: text, sourceBundleID: nil)
            t.check("score: negative — \(name)", score < threshold && score >= 0, describe(score, text))
        }
        let short = "Write a haiku about rain."
        t.equal("score: < 40 chars is 0", PromptIntelligence.promptScore(for: short, sourceBundleID: "com.openai.chat"), 0)
        let huge = String(repeating: "You are an expert editor. Rewrite the text below. ", count: 300)
        t.equal("score: > 12 000 chars is 0", PromptIntelligence.promptScore(for: huge, sourceBundleID: nil), 0)

        let sample = "Act as a senior iOS engineer and review my Swift code for bugs, performance issues and readability."
        let plain = PromptIntelligence.promptScore(for: sample, sourceBundleID: nil)
        let fromAI = PromptIntelligence.promptScore(for: sample, sourceBundleID: "com.openai.chat")
        let fromBrowser = PromptIntelligence.promptScore(for: sample, sourceBundleID: "com.apple.Safari")
        t.check("score: AI app / browser give a small boost", fromAI > plain && fromBrowser > plain && fromAI - plain <= 0.1,
                String(format: "plain %.2f, ai %.2f, browser %.2f", plain, fromAI, fromBrowser))
        let code = negativeTexts[0].1
        t.check("score: source boost never lifts non-prompts",
                PromptIntelligence.promptScore(for: code, sourceBundleID: "com.anthropic.claudefordesktop") < 0.3)
        t.check("score: deterministic", PromptIntelligence.promptScore(for: sample, sourceBundleID: nil) == plain)
    }

    private static func describe(_ score: Double, _ text: String) -> String {
        let signals = PromptIntelligence.promptScoreSignals(for: text, sourceBundleID: nil)
            .map { "\($0.name) \(String(format: "%+.2f", $0.weight))" }
            .joined(separator: ", ")
        return String(format: "%.2f", score) + (signals.isEmpty ? "" : " [\(signals)]")
    }

    // MARK: - Titles, tags, collections

    private static func titlesTagsCollections(_ t: inout PromptTestRecorder) {
        let titleCases: [(String, String)] = [
            ("You are an expert SEO copywriter. Write a meta description for the article below.", "Expert SEO Copywriter"),
            ("Summarize the following meeting notes into 5 bullet points.", "Summarize Meeting Notes"),
            ("Schreibe eine freundliche E-Mail an einen Kunden, der auf seine Bestellung wartet.", "Freundliche E-Mail"),
            ("Act as a senior iOS engineer and review my Swift code.", "Senior iOS Engineer"),
            ("I want you to act as a travel guide. I will tell you my location.", "Travel Guide"),
            ("Fasse den folgenden Text in fünf Stichpunkten zusammen.", "Text zusammenfassen"),
            ("Translate the following text into German. Keep the tone.", "Translate Text to German"),
            ("Explain what the code below does, step by step.", "Explain Code"),
            ("Give me 10 creative names for a coffee shop.", "Creative Names for a Coffee Shop"),
            ("# Cold Email Writer\nYou are a B2B sales expert. Write a cold email.", "Cold Email Writer"),
            ("You are a helpful assistant. Rewrite the email below so it sounds friendlier.", "Rewrite Email"),
            ("Du bist ein erfahrener Marketing-Experte. Schreibe drei Posts.", "Erfahrener Marketing-Experte"),
            ("Context: We sell coffee.\nTask: Write three taglines for our new blend.", "Write Taglines for Our New Blend"),
            ("The quarterly numbers look strong, but churn is rising again.", "The Quarterly Numbers Look Strong"),
            ("Please proofread my essay for grammar and spelling.", "Proofread Essay for Grammar"),
        ]
        for (body, expected) in titleCases {
            t.equal("title: \(expected)", PromptIntelligence.suggestedTitle(for: body), expected)
        }
        let longRole = "You are an extraordinarily experienced international intercontinental telecommunications regulatory compliance consultant. Help me."
        let longTitle = PromptIntelligence.suggestedTitle(for: longRole)
        t.check("title: ≤ 48 characters", longTitle.count <= 48 && !longTitle.isEmpty, "\(longTitle.count): \(longTitle)")
        t.check("title: never empty", !PromptIntelligence.suggestedTitle(for: "{{clipboard}}").isEmpty
                && !PromptIntelligence.suggestedTitle(for: "").isEmpty)
        let allTitlesShort = (positivePrompts + negativeTexts).allSatisfy {
            let title = PromptIntelligence.suggestedTitle(for: $0.1)
            return title.count <= 48 && !title.isEmpty && !(title.last.map { ".,;:!?".contains($0) } ?? false)
        }
        t.check("title: all samples ≤ 48 chars, no trailing punctuation", allTitlesShort)

        // Tags
        let tagCases: [(String, String, String)] = [
            ("code", "Review this Swift function for bugs and refactor it:\n{{clipboard}}", "code"),
            ("seo", "Write an SEO meta description with the main keyword for this landing page.", "seo"),
            ("translation", "Translate this text into English and keep the formatting.", "translation"),
            ("German summary", "Fasse den folgenden Text in fünf Stichpunkten zusammen.", "summary"),
            ("social", "Turn this announcement into a LinkedIn post with three hashtags.", "social"),
            ("email", "Write a polite reply to this email and confirm the meeting.", "email"),
            ("analysis", "List the pros and cons of each option and help me decide.", "analysis"),
        ]
        for (name, body, expected) in tagCases {
            let tags = PromptIntelligence.suggestedTags(for: body)
            t.check("tags: \(name) → \(expected)", tags.contains(expected), "\(tags)")
        }
        let allTags = (positivePrompts.map(\.1) + tagCases.map(\.1)).map(PromptIntelligence.suggestedTags(for:))
        t.check("tags: ≤ 3, lower-case, unique", allTags.allSatisfy { tags in
            tags.count <= 3 && tags.allSatisfy { $0 == $0.lowercased() && !$0.isEmpty } && Set(tags).count == tags.count
        })
        t.equal("tags: unrelated text has none",
                PromptIntelligence.suggestedTags(for: "The weather was lovely and we went for a long walk by the lake."), [])
        t.equal("tags: collection echo hidden", PromptIntelligence.tags(["Writing ", "editing", "writingtips"],
                                                                         excludingCollectionNamed: " writing"),
                ["editing", "writingtips"])
        t.equal("tags: no collection → unchanged", PromptIntelligence.tags(["writing"], excludingCollectionNamed: nil),
                ["writing"])
        let launch = "Write ad copy and three Instagram captions with hashtags for our product launch campaign."
        let launchTags = PromptIntelligence.suggestedTags(for: launch, collectionName: PromptSeedLibrary.CollectionName.marketing)
        t.check("tags: suggested tags skip the collection name",
                PromptIntelligence.suggestedTags(for: launch).contains("marketing") && !launchTags.contains("marketing")
                && !launchTags.isEmpty && launchTags.count <= 3, "\(launchTags)")

        // Collections
        let collectionCases: [(String, String?)] = [
            ("Review this code for bugs, then write unit tests in XCTest.", PromptSeedLibrary.CollectionName.coding),
            ("Write three Instagram captions with hashtags for our product launch campaign.", PromptSeedLibrary.CollectionName.marketing),
            ("Summarize the meeting notes and list the action items with owners.", PromptSeedLibrary.CollectionName.productivity),
            ("Compare both options, list the pros and cons and assess the risks.", PromptSeedLibrary.CollectionName.analysis),
            ("Proofread this essay and fix grammar and spelling.", PromptSeedLibrary.CollectionName.writing),
            ("Übersetze den folgenden Text ins Englische.", PromptSeedLibrary.CollectionName.writing),
            ("The weather was lovely and we went for a long walk by the lake.", nil),
        ]
        for (body, expected) in collectionCases {
            t.equal("collection: \(expected ?? "nil") ← \(body.prefix(28))…",
                    PromptIntelligence.suggestedCollectionName(for: body), expected)
        }
        let validNames = Set(PromptSeedLibrary.CollectionName.all)
        t.check("collection: names always from the seed library", (positivePrompts + negativeTexts).allSatisfy {
            PromptIntelligence.suggestedCollectionName(for: $0.1).map(validNames.contains) ?? true
        })
    }

    // MARK: - Seed library

    @MainActor
    private static func seedLibrary(_ t: inout PromptTestRecorder) {
        let collections = PromptSeedLibrary.collections()
        t.equal("seed: collection names", collections.map(\.name), ["Writing", "Coding", "Marketing", "Productivity", "Analysis"])
        t.equal("seed: collection symbols", collections.map(\.systemImage),
                ["pencil.and.scribble", "chevron.left.forwardslash.chevron.right", "megaphone", "checklist", "chart.bar.xaxis"])
        t.equal("seed: collection colors", collections.map(\.color), [.indigo, .teal, .pink, .orange, .blue])
        t.equal("seed: collection sort order", collections.map(\.sortIndex), [0, 1, 2, 3, 4])
        let missingSymbols = collections.map(\.systemImage).filter {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil
        }
        t.check("seed: SF Symbols exist", missingSymbols.isEmpty, "missing: \(missingSymbols)")
        let builtinSymbols = BuiltinVariable.allCases.map(\.systemImage).filter {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil
        }
        t.check("seed: built-in variable SF Symbols exist", builtinSymbols.isEmpty, "missing: \(builtinSymbols)")

        let prompts = PromptSeedLibrary.prompts(for: collections)
        let collectionIDs = Set(collections.map(\.id))
        t.check("seed: ~10 prompts", (10...14).contains(prompts.count), "\(prompts.count)")
        t.check("seed: every prompt's collection exists", prompts.allSatisfy { $0.collectionID.map(collectionIDs.contains) ?? false })
        t.check("seed: unique IDs and titles", Set(prompts.map(\.id)).count == prompts.count
                && Set(prompts.map(\.title)).count == prompts.count && Set(collections.map(\.id)).count == collections.count)
        t.check("seed: deterministic IDs", PromptSeedLibrary.prompts(for: collections).map(\.id) == prompts.map(\.id)
                && PromptSeedLibrary.collections().map(\.id) == collections.map(\.id)
                && prompts.allSatisfy { PromptSeedLibrary.isSeedPrompt(id: $0.id) })
        t.check("seed: 1–3 lower-case tags each", prompts.allSatisfy {
            (1...3).contains($0.tags.count) && $0.tags.allSatisfy { $0 == $0.lowercased() }
        })
        // The collection chip already names the collection; a tag repeating any collection name is noise
        // (panel header "[Writing] [writing]", sidebar Tags echoing the Collections section).
        let collectionNames = Set(collections.map { $0.name.lowercased() })
        let echoingTags = prompts.flatMap(\.tags).filter(collectionNames.contains)
        t.check("seed: no tag repeats a collection name", echoingTags.isEmpty, "\(echoingTags)")
        let favorites = prompts.filter(\.isFavorite).count
        t.check("seed: 2–3 favorites", (2...3).contains(favorites), "\(favorites)")
        let clipboardCount = prompts.filter { PromptTemplate.variables(in: $0.body).contains { $0.builtin == .clipboard } }.count
        t.check("seed: most prompts use {{clipboard}}", clipboardCount * 10 >= prompts.count * 8, "\(clipboardCount)/\(prompts.count)")
        t.check("seed: every collection used", Set(prompts.compactMap(\.collectionID)) == collectionIDs)

        func seed(_ fragment: String) -> Prompt? { prompts.first { $0.title.localizedCaseInsensitiveContains(fragment) } }
        let polish = seed("Polish").flatMap { PromptTemplate.variables(in: $0.body).first { $0.key == "tone" } }
        t.equal("seed: Polish tone options", polish?.options, ["Professional", "Friendly", "Concise"])
        let tests = seed("Unit Tests").flatMap { PromptTemplate.variables(in: $0.body).first { $0.key == "framework" } }
        t.equal("seed: Unit tests framework default", tests?.defaultValue, "XCTest")
        let social = seed("Social").flatMap { PromptTemplate.variables(in: $0.body).first { $0.key == "platform" } }
        t.equal("seed: Social platform options", social?.options, ["LinkedIn", "Instagram", "X"])
        let required = ["Polish", "Translate", "Reply", "Summarize", "Explain", "Review", "Unit Tests", "Social", "Meeting", "Pros"]
        let missing = required.filter { seed($0) == nil }
        t.check("seed: required starter prompts present", missing.isEmpty, "missing: \(missing)")

        let context = TemplateContext(clipboardText: "Sample clipboard text.", frontmostAppName: "Notes")
        let unresolved = prompts.filter { prompt in
            let variables = PromptTemplate.variables(in: prompt.body)
            let values = PromptTemplate.initialValues(for: variables, context: context)
            let output = PromptTemplate.render(prompt.body, values: values, context: context)
            return PromptTemplate.hasVariables(output) || variables.isEmpty
        }
        t.check("seed: variables parse and render completely", unresolved.isEmpty, "\(unresolved.map(\.title))")
        let lowScores = prompts.filter {
            PromptIntelligence.promptScore(for: $0.body, sourceBundleID: nil) < PromptIntelligence.suggestionThreshold
        }
        t.check("seed: every starter prompt scores as a prompt", lowScores.isEmpty, "\(lowScores.map(\.title))")
        t.check("seed: missing collections → nil collectionID",
                PromptSeedLibrary.prompts(for: []).allSatisfy { $0.collectionID == nil })
    }

    // MARK: - Exchange

    private static func exchange(_ t: inout PromptTestRecorder) {
        let collections = PromptSeedLibrary.collections()
        var prompts = PromptSeedLibrary.prompts(for: collections)
        prompts[0].sourceClipID = UUID()
        prompts[0].useCount = 7
        prompts[0].lastUsedAt = Date(timeIntervalSince1970: 1_760_000_000)
        prompts.append(Prompt(title: "Orphan", body: "Rewrite {{x}}", collectionID: UUID()))

        let data: Data
        do {
            data = try PromptExchange.export(prompts: prompts, collections: collections)
        } catch {
            t.check("exchange: export succeeds", false, "\(error)")
            return
        }
        let json = String(decoding: data, as: UTF8.self)
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        t.check("exchange: envelope keys", root.map { Set($0.keys) } == ["format", "version", "exportedAt", "collections", "prompts"],
                "\(root.map { Array($0.keys) } ?? [])")
        t.check("exchange: format + version", root?["format"] as? String == "paste-engine.prompts" && root?["version"] as? Int == 1)
        t.check("exchange: ISO-8601 dates", (root?["exportedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } != nil)
        var sortedKeys = false
        if let collectionsIndex = json.range(of: "\"collections\"")?.lowerBound,
           let versionIndex = json.range(of: "\"version\"")?.lowerBound {
            sortedKeys = collectionsIndex < versionIndex
        }
        t.check("exchange: pretty-printed with sorted keys", json.contains("\n  \"") && sortedKeys)
        t.check("exchange: clip references not exported", !json.contains("sourceClipID"))

        do {
            let imported = try PromptExchange.import(data)
            t.equal("exchange: round trip counts", [imported.prompts.count, imported.collections.count], [prompts.count, collections.count])
            t.equal("exchange: titles preserved", imported.prompts.map(\.title), prompts.map(\.title))
            t.check("exchange: bodies, tags, favorites preserved",
                    imported.prompts.map(\.body) == prompts.map(\.body) && imported.prompts.map(\.tags) == prompts.map(\.tags)
                        && imported.prompts.map(\.isFavorite) == prompts.map(\.isFavorite))
            let oldIDs = Set(prompts.map(\.id) + collections.map(\.id))
            t.check("exchange: fresh UUIDs", (imported.prompts.map(\.id) + imported.collections.map(\.id)).allSatisfy { !oldIDs.contains($0) }
                    && Set(imported.prompts.map(\.id)).count == imported.prompts.count)
            let oldNames = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0.name) })
            let newNames = Dictionary(uniqueKeysWithValues: imported.collections.map { ($0.id, $0.name) })
            let remapped = zip(prompts, imported.prompts).allSatisfy { old, new in
                old.collectionID.flatMap { oldNames[$0] } == new.collectionID.flatMap { newNames[$0] }
            }
            t.check("exchange: collection IDs remapped", remapped)
            t.check("exchange: dangling collection → nil", imported.prompts.last?.collectionID == nil)
            t.check("exchange: usage + collection style preserved", imported.prompts[0].useCount == 7
                    && imported.prompts[0].lastUsedAt == prompts[0].lastUsedAt && imported.prompts[0].sourceClipID == nil
                    && imported.collections.map(\.systemImage) == collections.map(\.systemImage)
                    && imported.collections.map(\.color) == collections.map(\.color))
        } catch {
            t.check("exchange: import of own export", false, "\(error)")
        }

        // Bare array from another tool.
        let bare = """
        [{"name": "Tweet", "content": "Write a tweet about {{topic}}", "tags": "social, Social, x", "collection": "Social",
          "favorite": true, "createdAt": "2025-01-02T03:04:05.678Z"},
         {"title": "Skip me", "body": "   "},
         {"title": "Unix", "prompt": "Summarize {{clipboard}}", "createdAt": 1700000000}]
        """
        do {
            let imported = try PromptExchange.import(Data(bare.utf8))
            let first = imported.prompts.first
            t.check("exchange: bare array accepted (lenient keys)", imported.prompts.count == 2 && first?.title == "Tweet"
                    && first?.body == "Write a tweet about {{topic}}" && first?.isFavorite == true, "\(imported.prompts.map(\.title))")
            t.check("exchange: comma tags de-duplicated", first?.tags == ["social", "x"], "\(first?.tags ?? [])")
            t.check("exchange: collection created from name", imported.collections.map(\.name) == ["Social"]
                    && first?.collectionID == imported.collections.first?.id)
            let expectedUnix = Date(timeIntervalSince1970: 1_700_000_000)
            t.check("exchange: ISO fractional + Unix dates", first.map { abs($0.createdAt.timeIntervalSince1970 - 1_735_787_045.678) < 0.01 } == true
                    && imported.prompts.last?.createdAt == expectedUnix)
        } catch {
            t.check("exchange: bare array accepted", false, "\(error)")
        }

        // Friendly errors.
        let errorCases: [(String, Data, PromptExchange.ExchangeError)] = [
            ("empty", Data(), .empty),
            ("whitespace", Data("  \n ".utf8), .empty),
            ("not JSON", Data("hello world".utf8), .invalidJSON),
            ("other format", Data(#"{"format": "something-else", "prompts": []}"#.utf8), .unsupportedFormat),
            ("unrelated object", Data(#"{"name": "x"}"#.utf8), .unsupportedFormat),
            ("number root", Data("42".utf8), .unsupportedFormat),
            ("newer version", Data(#"{"format": "paste-engine.prompts", "version": 99, "prompts": []}"#.utf8), .unsupportedVersion(99)),
            ("nothing inside", Data(#"{"format": "paste-engine.prompts", "version": 1, "prompts": [], "collections": []}"#.utf8), .nothingToImport),
        ]
        for (name, input, expected) in errorCases {
            do {
                _ = try PromptExchange.import(input)
                t.check("exchange: error — \(name)", false, "no error thrown")
            } catch let error as PromptExchange.ExchangeError {
                let friendly = !(error.errorDescription ?? "").isEmpty && !(error.recoverySuggestion ?? "").isEmpty
                t.check("exchange: error — \(name)", error == expected && friendly, "\(error)")
            } catch {
                t.check("exchange: error — \(name)", false, "unexpected \(error)")
            }
        }
        t.check("exchange: suggested file name", PromptExchange.suggestedFileName().hasSuffix(".json")
                && PromptExchange.suggestedFileName().hasPrefix("Paste Engine Prompts "))
    }
}

/// Collects results for `PromptSelfTests` (file-private helper).
private struct PromptTestRecorder {
    private(set) var results: [SelfTestResult] = []

    mutating func check(_ name: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
        results.append(SelfTestResult(module: "Prompts", name: name, passed: passed, detail: passed ? "" : detail()))
    }

    mutating func equal<T: Equatable>(_ name: String, _ actual: T?, _ expected: T?) {
        check(name, actual == expected, "got \(String(describing: actual)), expected \(String(describing: expected))")
    }
}
