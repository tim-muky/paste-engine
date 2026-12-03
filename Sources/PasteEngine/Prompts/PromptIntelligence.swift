import Foundation

/// Heuristics that recognise AI prompts among copied text and prepare them for saving.
/// Everything is local, deterministic and cheap (a few µs–ms for typical clips).
///
/// `promptScore` is tuned for precision: a suggestion must feel smart, never spammy.
/// Score bands:
///   0.00–0.29  not a prompt (code, URLs, lists, messages, emails, transcripts …)
///   0.30–0.59  prompt-ish but ambiguous — never suggested
///   0.60–0.79  suggested (`suggestionThreshold`)
///   0.80–1.00  almost certainly a prompt (role / instructions + structure or placeholders)
/// Without at least one strong signal (role or instruction opener, template placeholders, or a
/// prompt-structure block) the score is capped at 0.45, so weak evidence can never add up to a
/// suggestion on its own.
enum PromptIntelligence {
    static let suggestionThreshold: Double = 0.6
    /// Texts outside this length range are never prompts.
    static let minimumLength = 40
    static let maximumLength = 12_000

    /// Copying from these apps gives a small boost (only on top of real evidence).
    static let aiAppBundleIDs: Set<String> = [
        "com.openai.chat", "com.anthropic.claudefordesktop", "ai.perplexity.mac",
    ]
    static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "company.thebrowser.dia", "org.mozilla.firefox", "com.microsoft.edgemac",
        "com.brave.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]

    // MARK: - Score

    static func promptScore(for text: String, sourceBundleID: String?) -> Double {
        PromptScorer(text: text, sourceBundleID: sourceBundleID).score
    }

    /// The individual signals behind a score (name, weight) — for diagnostics and tests only.
    /// Contains no clip content.
    static func promptScoreSignals(for text: String, sourceBundleID: String?) -> [(name: String, weight: Double)] {
        PromptScorer(text: text, sourceBundleID: sourceBundleID).signals
    }

    // MARK: - Title

    /// A crisp title (≤ 48 characters):
    /// "You are an expert SEO copywriter. Write …" → "Expert SEO Copywriter";
    /// "Summarize the following meeting notes …" → "Summarize Meeting Notes";
    /// "Schreibe eine freundliche E-Mail …" → "Freundliche E-Mail".
    static func suggestedTitle(for body: String) -> String {
        PromptTitler.title(for: body)
    }

    // MARK: - Tags & collection

    /// Up to three lower-case tags, most relevant first.
    static func suggestedTags(for body: String) -> [String] {
        Array(PromptTagger.rankedTags(for: body).prefix(3).map(\.tag))
    }

    /// Like `suggestedTags(for:)`, for a prompt that goes into the collection `collectionName`:
    /// a tag that only repeats the collection ("Marketing" + "marketing") is dropped and the
    /// next-best tag takes its place. Pass nil when the prompt gets no collection.
    static func suggestedTags(for body: String, collectionName: String?) -> [String] {
        let ranked = PromptTagger.rankedTags(for: body).map(\.tag)
        return Array(tags(ranked, excludingCollectionNamed: collectionName).prefix(3))
    }

    /// `tags` without the ones that merely repeat the collection's name (case-insensitive) — the
    /// collection chip already says it. Use wherever tags appear next to their collection
    /// (also covers older data and imports that still carry such tags).
    static func tags(_ tags: [String], excludingCollectionNamed collectionName: String?) -> [String] {
        guard let name = collectionName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return tags
        }
        return tags.filter {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) != .orderedSame
        }
    }

    /// One of `PromptSeedLibrary.CollectionName.all`, or nil when nothing fits.
    static func suggestedCollectionName(for body: String) -> String? {
        let ranked = PromptTagger.rankedTags(for: body)
        guard !ranked.isEmpty else { return nil }
        var scores: [String: Double] = [:]
        for (tag, hits) in ranked {
            guard let collection = PromptTagger.collectionForTag[tag] else { continue }
            scores[collection, default: 0] += Double(hits) * (PromptTagger.collectionWeight[tag] ?? 1)
        }
        // Ties resolve in the order of the most specific collections.
        let order = [PromptSeedLibrary.CollectionName.coding, PromptSeedLibrary.CollectionName.marketing,
                     PromptSeedLibrary.CollectionName.analysis, PromptSeedLibrary.CollectionName.productivity,
                     PromptSeedLibrary.CollectionName.writing]
        var bestName: String?
        var bestScore = 0.0
        for name in order {
            guard let score = scores[name], score >= 1, score > bestScore else { continue }
            bestName = name
            bestScore = score
        }
        return bestName
    }

    // MARK: - Placeholders

    /// Converts bracket placeholders into template variables:
    /// `[TOPIC]` → `{{topic}}`, `[TARGET AUDIENCE]` → `{{target audience}}`,
    /// `[Insert text here]` → `{{text}}`, `[insert topic]` → `{{topic}}`, `[Text hier einfügen]` → `{{text}}`.
    /// A placeholder that spells a built-in becomes a field the user fills in, not an auto-filled
    /// value: `[DATE]` → `{{the date}}`, `[APPLICATION]` → `{{the application}}`. Only wording that
    /// explicitly asks for the live value stays automatic: `[TODAY]` → `{{today}}`,
    /// `[CURRENT DATE]` → `{{date}}`, `[CLIPBOARD]` → `{{clipboard}}`.
    /// Leaves Markdown links/images/references, checkboxes, citations, array subscripts, code
    /// (fenced and inline) and ordinary bracketed prose untouched.
    static func normalizePlaceholders(_ body: String) -> String {
        guard body.contains("[") || body.contains("<") else { return body }
        var output: [String] = []
        var inFence = false
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.hasPrefix("```") || trimmedLine.hasPrefix("~~~") {
                inFence.toggle()
                output.append(String(line))
                continue
            }
            output.append(inFence ? String(line) : PlaceholderNormalizer.normalizeLine(String(line)))
        }
        return output.joined(separator: "\n")
    }
}

// MARK: - Shared text helpers

private enum PIText {
    /// Lower-cased word tokens (letters/digits with inner apostrophes and hyphens).
    static func words<S: StringProtocol>(_ text: S, limit: Int = .max) -> [String] {
        var result: [String] = []
        var current = ""
        func flush() {
            let word = current.trimmingCharacters(in: CharacterSet(charactersIn: "'-"))
            if !word.isEmpty { result.append(word) }
            current = ""
        }
        for character in text {
            if result.count >= limit { break }
            if character.isLetter || character.isNumber || character == "'" || character == "’" || character == "-" {
                current.append(character == "’" ? "'" : character)
            } else if !current.isEmpty {
                flush()
            }
        }
        if !current.isEmpty, result.count < limit { flush() }
        return result.map { $0.lowercased() }
    }

    /// " word word … " — NFC, lower-cased, punctuation folded to single spaces, padded, for phrase search.
    static func spaced(_ text: String) -> String {
        var output = " "
        output.reserveCapacity(text.utf8.count + 2)
        var lastWasSpace = true
        for character in text.precomposedStringWithCanonicalMapping.lowercased() {
            if character.isLetter || character.isNumber || character == "'" {
                output.append(character)
                lastWasSpace = false
            } else if character == "’" {
                output.append("'")
                lastWasSpace = false
            } else if !lastWasSpace {
                output.append(" ")
                lastWasSpace = true
            }
        }
        if !lastWasSpace { output.append(" ") }
        return output
    }

    /// Whole-word phrase search on `spaced(...)` text (byte-level, linear; both sides are NFC + lower-case).
    static func containsPhrase(_ spaced: String, _ phrase: String) -> Bool {
        byteSearch(spaced, " \(phrase) ")
    }

    /// Word-prefix search on `spaced(...)` text.
    static func containsPrefix(_ spaced: String, _ prefix: String) -> Bool {
        byteSearch(spaced, " \(prefix)")
    }

    private static func byteSearch(_ haystack: String, _ needle: String) -> Bool {
        haystack.withCString { hay in needle.withCString { strstr(hay, $0) != nil } }
    }

    static let numberWords: Set<String> = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "fifteen", "twenty", "several", "few",
        "eins", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn", "elf", "zwölf",
        "fünfzehn", "zwanzig", "einige", "mehrere",
    ]

    static func isNumberWord(_ word: String) -> Bool {
        numberWords.contains(word) || (!word.isEmpty && word.allSatisfy(\.isNumber))
    }

    static let germanStopwords: Set<String> = [
        "der", "die", "das", "und", "ist", "nicht", "ein", "eine", "einen", "du", "ich", "mit", "für", "auf",
        "den", "dem", "zu", "von", "bitte", "sie", "es", "im", "ins", "dein", "deine", "mir", "uns", "wir",
        "oder", "aber", "als", "auch", "noch", "nur", "wie", "über", "folgenden", "einer", "sind", "bist",
    ]
    static let englishStopwords: Set<String> = [
        "the", "and", "is", "not", "a", "an", "you", "i", "with", "for", "on", "to", "of", "please", "it",
        "this", "that", "your", "my", "we", "or", "but", "as", "are", "be", "in", "into", "following", "about",
    ]

    static func looksGerman(_ words: [String]) -> Bool {
        var german = 0, english = 0
        for word in words.prefix(120) {
            if germanStopwords.contains(word) { german += 1 }
            if englishStopwords.contains(word) { english += 1 }
            if word.contains(where: { "äöüß".contains($0) }) { german += 1 }
        }
        return german > english
    }

    /// Strips Markdown decoration at the start of a line: headings, quotes, emphasis, quotes marks.
    static func stripLeadingDecoration(_ line: Substring) -> Substring {
        var result = line.drop(while: { $0 == "#" || $0 == ">" || $0 == "*" || $0 == "_" || $0 == "\""
            || $0 == "“" || $0 == "„" || $0 == "'" || $0.isWhitespace })
        while let last = result.last, last == "*" || last == "_" { result = result.dropLast() }
        return result
    }

    static func isBulletLine(_ line: String) -> Bool {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") || line.hasPrefix("– ")
            || line.hasPrefix("+ ") {
            return true
        }
        // "1. " / "2) "
        let digits = line.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 2 else { return false }
        let rest = line.dropFirst(digits.count)
        return rest.hasPrefix(". ") || rest.hasPrefix(") ")
    }

    static func stripBullet(_ line: String) -> Substring {
        var rest = Substring(line)
        if isBulletLine(line) {
            rest = rest.drop(while: { !$0.isWhitespace }).drop(while: \.isWhitespace)
        }
        return rest
    }
}

// MARK: - Vocabulary

private enum PIVocabulary {
    static let articles: Set<String> = ["a", "an", "the", "my", "our", "your"]
    static let germanArticles: Set<String> = [
        "ein", "eine", "einer", "der", "die", "das", "mein", "meine", "jetzt", "nun", "ab", "heute",
    ]

    /// Words that make "You are a …" a role assignment. Matched as word prefixes.
    static let roleNouns: [String] = [
        "expert", "experienced", "senior", "seasoned", "professional", "world-class", "skilled", "specialist",
        "consultant", "assistant", "copywriter", "writer", "editor", "proofreader", "translator", "engineer",
        "developer", "programmer", "architect", "designer", "marketer", "marketing", "strategist", "analyst",
        "scientist", "researcher", "teacher", "tutor", "coach", "mentor", "advisor", "adviser", "lawyer",
        "attorney", "accountant", "recruiter", "manager", "journalist", "reporter", "critic", "reviewer",
        "nutritionist", "guide", "interviewer", "planner", "storyteller", "novelist", "poet", "linguist",
        "historian", "professor", "mathematician", "seo", "ux", "ai", "chatbot", "gpt", "language model",
        "product", "ghostwriter", "speechwriter", "chef", "doctor", "personal",
        // German
        "experte", "expertin", "erfahren", "profi", "spezialist", "berater", "assistent", "texter", "autor",
        "lektor", "redakteur", "übersetzer", "entwickler", "programmierer", "ingenieur", "architekt",
        "stratege", "strategin", "wissenschaftler", "forscher", "lehrer", "anwalt", "anwältin", "steuerberater",
        "journalist", "ki", "produktmanager", "personaler", "marketing-", "seo-", "ux-", "social-media",
        "werbetexter", "kommunikations",
    ]

    /// Imperative verbs that start AI requests.
    static let aiVerbs: Set<String> = [
        "write", "rewrite", "create", "generate", "summarize", "summarise", "explain", "translate", "draft",
        "compose", "brainstorm", "outline", "proofread", "paraphrase", "polish", "improve", "refine", "review",
        "analyze", "analyse", "refactor", "debug", "fix", "convert", "describe", "suggest", "list", "simplify",
        "shorten", "condense", "expand", "edit", "correct", "classify", "categorize", "categorise", "extract",
        "compare", "evaluate", "critique", "optimize", "optimise", "design", "plan", "develop", "produce",
        "craft", "answer", "provide", "turn", "transform", "reformat", "format", "identify", "recommend",
        "propose", "invent", "teach", "define", "rank", "rate", "continue", "complete", "prepare", "build",
        "implement", "rephrase", "reword", "structure", "organize", "organise", "assess", "research",
        "calculate", "estimate", "solve", "predict", "imagine", "come",
        // German
        "schreibe", "schreib", "erstelle", "erstell", "generiere", "formuliere", "fasse", "erkläre", "erklär",
        "übersetze", "übersetz", "verbessere", "überarbeite", "korrigiere", "analysiere", "entwirf",
        "entwickle", "liste", "nenne", "beschreibe", "vergleiche", "bewerte", "optimiere", "kürze",
        "vereinfache", "prüfe", "beantworte", "verfasse", "gestalte", "plane", "strukturiere", "wandle",
        "verwandle", "erzeuge", "recherchiere", "berechne", "schlage", "denke", "fasse",
    ]

    /// Verbs that are also common nouns ("List of …", "Draft agreement"): only count with an object.
    static let verbsNeedingObject: Set<String> = [
        "list", "draft", "review", "outline", "design", "plan", "answer", "format", "edit", "structure",
        "research", "rank", "rate", "complete", "continue", "build", "prepare", "fix", "turn", "provide",
        "come", "imagine", "liste", "plane", "denke", "schlage",
    ]

    /// Verbs that need a pronoun object to read as a request ("Give me", "Hilf mir").
    static let pronounVerbs: Set<String> = [
        "give", "tell", "show", "help", "gib", "hilf", "zeig", "zeige", "sag", "sage", "nenn",
    ]
    static let requestPronouns: Set<String> = ["me", "us", "mir", "uns"]

    static let objectWords: Set<String> = [
        "a", "an", "the", "this", "these", "that", "those", "my", "our", "your", "his", "her", "their", "me",
        "us", "it", "them", "some", "any", "all", "each", "every", "following", "below", "above", "attached",
        "short", "brief", "concise", "detailed", "quick", "simple", "clear", "professional", "friendly",
        "formal", "casual", "catchy", "compelling", "creative", "engaging", "persuasive", "polite", "new",
        "better", "more", "up", "step-by-step",
        "ein", "eine", "einen", "einem", "einer", "eines", "der", "die", "das", "den", "dem", "des", "diesen",
        "diese", "dieses", "diesem", "mir", "uns", "mein", "meine", "meinen", "meinem", "unser", "unsere",
        "unseren", "unserem", "folgenden", "folgende", "folgendes", "obigen", "kurze", "kurzen", "kurzes",
        "freundliche", "freundlichen", "professionelle", "professionellen", "klare", "alle",
    ]

    /// Verbs that open follow-up instructions ("Keep it short.", "Avoid jargon.", "Achte auf …").
    static let followUpVerbs: Set<String> = aiVerbs.union([
        "keep", "use", "avoid", "include", "focus", "ensure", "add", "highlight", "limit", "return", "start",
        "begin", "end", "finish", "mention", "stick", "be", "don't", "never", "always", "make", "output",
        "respond", "reply", "consider", "think", "assume", "ignore", "emphasize", "emphasise", "prioritize",
        "prioritise", "cover", "skip", "remove", "replace", "preserve", "maintain", "match", "aim", "address",
        "mark", "cite", "wrap", "separate", "group", "sort", "verify", "conclude", "close", "open", "lead",
        "point", "go", "walk", "show", "ask", "offer", "apologize", "apologise", "leave", "put", "bold",
        "label", "tailor", "adapt", "adjust", "vary", "state", "give", "tell", "help", "write", "no",
        "achte", "nutze", "verwende", "benutze", "vermeide", "halte", "füge", "beginne", "starte", "ende",
        "schließe", "antworte", "gib", "sei", "beachte", "berücksichtige", "konzentriere", "biete",
        "entschuldige", "behalte", "bleibe", "betone", "markiere", "gliedere", "ergänze", "verzichte", "nimm",
        "stelle", "mach", "mache", "frage", "ordne", "sortiere", "hebe", "lass", "lasse", "passe", "zitiere",
        "trenne", "gruppiere", "keine", "kein",
    ])

    /// Second-person / constraint phrases typical for prompts (matched on spaced text).
    static let instructionPhrases: [String] = [
        "you will", "you should", "you must", "you need to", "your task", "your goal", "your role", "your job",
        "your response", "your answer", "your output", "make sure", "do not", "don't", "step by step",
        "step-by-step", "the following", "bullet points", "bullet list", "bulleted list", "numbered list",
        "words or less", "words or fewer", "no more than", "at most", "at least", "in markdown",
        "as a table", "in a table", "in the style of", "tone of voice", "target audience", "respond with",
        "respond only", "reply only", "output only", "return only", "only return", "only output",
        "answer only", "without explanation", "without any explanation", "the text below", "the code below",
        "the email below", "the article below", "ask me", "clarifying questions", "before you answer",
        "below",
        "du sollst", "du musst", "deine aufgabe", "dein ziel", "deine rolle", "deine antwort", "achte darauf",
        "stelle sicher", "stell sicher", "im folgenden", "folgenden text", "nachfolgend", "stichpunkte",
        "stichpunkten", "aufzählung", "maximal", "höchstens", "mindestens", "schritt für schritt",
        "in tabellenform", "als tabelle", "im stil", "tonalität", "zielgruppe", "antworte nur", "gib nur",
        "ohne erklärung", "ohne erklärungen", "frag mich", "unten stehenden", "untenstehenden",
    ]

    /// Nouns/adjectives typical for prompt specifications.
    static let promptVocabulary: Set<String> = [
        "tone", "style", "audience", "bullet", "bullets", "paragraph", "paragraphs", "words", "sentences",
        "sentence", "concise", "format", "formatting", "markdown", "table", "examples", "detailed", "summary",
        "outline", "headline", "headlines", "tagline", "taglines", "caption", "captions", "persona", "output",
        "response", "prompt", "chatgpt", "claude", "gpt", "ai", "variations", "variants", "versions", "ideas",
        "suggestions", "hashtags", "seo", "keywords", "characters", "grammar", "spelling", "readability",
        "actionable", "tips", "creative", "engaging", "persuasive", "jargon", "clichés", "cliches", "hook",
        "cta", "structure", "sections", "headings", "json", "emoji", "emojis", "email", "e-mail", "blog",
        "essay", "poem", "story", "slogan", "slogans", "polite", "friendly", "formal", "description",
        "descriptions",
        "ton", "tonalität", "stil", "zielgruppe", "stichpunkte", "stichpunkten", "absatz", "absätze",
        "absätzen", "wörter", "wörtern", "sätze", "sätzen", "tabelle", "beispiele", "zusammenfassung",
        "überschrift", "überschriften", "varianten", "ideen", "vorschläge", "zeichen", "grammatik",
        "rechtschreibung", "ki", "ausgabe", "kreativ", "kreative", "verständlich", "prägnant", "sachlich",
        "freundlich", "freundliche", "freundlichen", "höflich", "höfliche", "professionell", "professionelle",
        "gedicht", "geschichte", "artikel", "blogartikel", "beschreibung", "anschreiben",
    ]

    /// "Label:" words that structure prompts. Core markers are strong; weak ones also show up in forms.
    static let coreMarkers: Set<String> = [
        "context", "background", "task", "tasks", "goal", "goals", "objective", "role", "persona", "rules",
        "constraints", "requirements", "instructions", "output format", "tone", "tone of voice", "audience",
        "target audience", "guidelines", "your task", "deliverable", "deliverables",
        "kontext", "aufgabe", "ziel", "rolle", "regeln", "vorgaben", "anforderungen", "anweisungen",
        "ausgabeformat", "ton", "tonalität", "zielgruppe", "deine aufgabe", "hintergrund",
    ]
    static let weakMarkers: Set<String> = [
        "format", "output", "style", "examples", "example", "input", "steps", "length", "language", "topic",
        "voice", "notes", "source", "text", "constraints",
        "ausgabe", "stil", "beispiel", "beispiele", "eingabe", "schritte", "länge", "sprache", "thema",
    ]

    static let greetings: [String] = [
        "hi", "hello", "hey", "dear", "hallo", "liebe", "lieber", "liebes", "hiya", "howdy", "moin", "servus",
        "good morning", "good afternoon", "good evening", "guten morgen", "guten tag", "guten abend",
        "sehr geehrte", "sehr geehrter", "grüß gott", "greetings", "hej", "hallöchen", "yo",
    ]
    static let signOffs: [String] = [
        "best", "best regards", "kind regards", "regards", "cheers", "thanks", "thank you", "many thanks",
        "sincerely", "yours", "warm regards", "all the best", "talk soon", "see you", "xoxo", "love",
        "viele grüße", "liebe grüße", "beste grüße", "herzliche grüße", "mit freundlichen grüßen",
        "freundliche grüße", "lg", "vg", "gruß", "grüße", "bis bald", "danke", "vielen dank", "bis dann",
    ]
    static let assistantReplyOpeners: [String] = [
        "sure", "certainly", "absolutely", "of course", "here's", "here is", "here are", "great question",
        "gerne", "natürlich", "hier ist", "hier sind", "klar", "selbstverständlich",
    ]
    /// Words of tutorials / UI instructions for humans — rare in AI prompts.
    static let howToWords: Set<String> = [
        "click", "tap", "press", "drag", "scroll", "navigate", "install", "download", "restart", "reboot",
        "toggle", "button", "menu", "terminal", "folder", "desktop", "preheat", "oven", "stir", "tbsp", "tsp",
        "klicke", "tippe", "drücke", "installiere", "einstellungen", "ordner", "schaltfläche", "menü",
        "backofen", "umrühren",
    ]
    static let conversational: [String] = [
        "thanks", "thank you", "thx", "cheers", "lol", "haha", "danke", "vielen dank", "see you",
    ]
    static let transcriptSpeakers: Set<String> = [
        "you said", "chatgpt said", "claude said", "user", "assistant", "human", "ai", "bot", "q", "a",
        "frage", "antwort", "me", "ich",
    ]
}

// MARK: - Scorer

private struct PromptScorer {
    private(set) var score: Double = 0
    private(set) var signals: [(name: String, weight: Double)] = []

    private enum Opener: Int, Comparable {
        case none, polite, roleWeak, instructionWeak, politeInstruction, instruction, role
        static func < (lhs: Opener, rhs: Opener) -> Bool { lhs.rawValue < rhs.rawValue }

        var weight: Double {
            switch self {
            case .none: 0
            case .polite: 0.1
            case .roleWeak: 0.25
            case .instructionWeak: 0.3
            case .politeInstruction: 0.38
            case .instruction: 0.45
            case .role: 0.55
            }
        }
    }

    init(text: String, sourceBundleID: String?) {
        // Cheap bounds first: never trim/scan huge clips.
        guard text.utf8.count <= PromptIntelligence.maximumLength * 4 + 64 else {
            signals = [("length out of range", 0)]
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let length = trimmed.count
        guard length >= PromptIntelligence.minimumLength, length <= PromptIntelligence.maximumLength else {
            signals = [("length out of range", 0)]
            return
        }
        guard trimmed.contains(where: \.isWhitespace) else {
            signals = [("single token (URL, email, number, hash)", 0.02)]
            score = 0.02
            return
        }
        evaluate(trimmed, length: length, sourceBundleID: sourceBundleID)
    }

    private mutating func evaluate(_ text: String, length: Int, sourceBundleID: String?) {
        var positive = 0.0
        var negative = 0.0
        func plus(_ name: String, _ weight: Double) {
            guard weight > 0 else { return }
            positive += weight
            signals.append((name, weight))
        }
        func minus(_ name: String, _ weight: Double) {
            guard weight > 0 else { return }
            negative += weight
            signals.append((name, -weight))
        }

        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let spaced = PIText.spaced(text)
        let allWords = PIText.words(text)

        // --- Openers --------------------------------------------------------------------------
        let leads = Self.leadSentences(lines)
        var opener = Opener.none
        var quantity = false
        for lead in leads {
            let (found, hasQuantity) = Self.detectOpener(PIText.words(lead, limit: 40))
            if found > opener { opener = found; quantity = hasQuantity }
        }
        plus("opener", opener.weight)
        if quantity, opener >= .politeInstruction { plus("quantified request", 0.08) }

        // --- Follow-up imperatives -----------------------------------------------------------
        let markerInfo = Self.structureMarkers(lines)
        let sentenceList = Self.sentences(lines)
        var imperatives = 0
        for (index, sentence) in sentenceList.enumerated() where index > 0 || opener == .none {
            let words = PIText.words(sentence, limit: 4)
            guard let first = words.first else { continue }
            if first == "do", words.count > 1, words[1] == "not" || words[1] == "n't" { imperatives += 1; continue }
            if PIVocabulary.followUpVerbs.contains(first), first != "do" { imperatives += 1 }
        }
        plus("follow-up instructions", min(Double(imperatives) * 0.07, 0.21))

        // --- Second-person / constraint phrases & vocabulary -----------------------------------
        let phraseHits = PIVocabulary.instructionPhrases.reduce(0) { $0 + (PIText.containsPhrase(spaced, $1) ? 1 : 0) }
        plus("instruction phrases", min(Double(phraseHits) * 0.05, 0.2))
        let vocabularyHits = Set(allWords).intersection(PIVocabulary.promptVocabulary).count
        plus("prompt vocabulary", min(Double(vocabularyHits) * 0.03, 0.15))

        // --- Structure ------------------------------------------------------------------------
        let markerPoints = Double(markerInfo.core) + Double(markerInfo.weak) * 0.5 + (markerInfo.steps ? 0.5 : 0)
        if markerPoints >= 3 { plus("structure markers", 0.5) }
        else if markerPoints >= 2 { plus("structure markers", 0.35) }
        else if markerPoints >= 1 { plus("structure marker", 0.15) }
        let requirementBullets = Self.requirementBulletCount(lines)
        if requirementBullets >= 4 { plus("requirement bullets", 0.18) }
        else if requirementBullets >= 2 { plus("requirement bullets", 0.12) }

        // --- Placeholders ---------------------------------------------------------------------
        var placeholderWeight = 0.0
        if PromptTemplate.hasVariables(text) { placeholderWeight += 0.35 }
        let bracketPlaceholders = Self.bracketPlaceholderKinds(text)
        if bracketPlaceholders.allCaps { placeholderWeight += 0.25 }
        if bracketPlaceholders.insertPhrase { placeholderWeight += 0.2 }
        plus("placeholders", min(placeholderWeight, 0.4))

        // "Text:" / "Features:" / "Email:" followed by the material to work on.
        if opener >= .politeInstruction, Self.hasInputBlock(lines) { plus("labeled input block", 0.08) }

        // --- Length ---------------------------------------------------------------------------
        if length >= 120, length <= 4_000 { plus("prompt-sized", 0.05) }

        // --- Negative signals -----------------------------------------------------------------
        let strongOpener = opener >= .instruction
        let codeFraction = Self.codeLineFraction(lines)
        var codePenalty = 0.0
        if codeFraction >= 0.5 { codePenalty = 0.45 } else if codeFraction >= 0.3 { codePenalty = 0.25 }
        else if codeFraction >= 0.15 { codePenalty = 0.1 }
        minus("looks like code", strongOpener ? codePenalty * 0.6 : codePenalty)

        let firstLineLower = lines.first?.lowercased() ?? ""
        let firstWordsLower = PIText.words(firstLineLower, limit: 8)
        if Self.startsWithGreeting(firstLineLower, words: firstWordsLower) { minus("greeting", 0.4) }
        if Self.hasSignOff(lines) { minus("sign-off", 0.2) }
        if Self.startsWithAny(PIText.spaced(firstLineLower), PIVocabulary.assistantReplyOpeners) {
            minus("assistant reply", 0.3)
        }
        if PIVocabulary.conversational.contains(where: { PIText.containsPhrase(spaced, $0) })
            || text.contains(":)") || text.contains(":-)") {
            minus("conversational", 0.1)
        }
        if Self.isTranscript(lines) { minus("chat transcript", strongOpener ? 0.25 : 0.5) }
        // Lists inside a real instruction ("Features:\n- USB-C\n- 30h battery") are normal.
        if !strongOpener, Self.isShortItemList(lines, text: text) { minus("list of items", 0.5) }
        let howToHits = Set(allWords).intersection(PIVocabulary.howToWords).count
        if howToHits >= 2 { minus("how-to / UI steps", howToHits >= 4 ? 0.3 : 0.15) }

        let (linkFraction, letterRatio) = Self.characterStats(text)
        if linkFraction > 0.5 { minus("mostly URLs/emails", 0.5) } else if linkFraction > 0.25 { minus("many URLs/emails", 0.2) }
        if letterRatio < 0.5 { minus("mostly numbers", 0.45) }
        if length < 80 { minus("very short", 0.05) }
        if length > 6_000 { minus("very long", 0.1) }
        if opener < .instructionWeak, !sentenceList.isEmpty, sentenceList.allSatisfy({ $0.hasSuffix("?") }) {
            minus("only questions", 0.1)
        }

        // --- Source app (small, only on top of real evidence) --------------------------------
        if positive >= 0.3, let sourceBundleID {
            if PromptIntelligence.aiAppBundleIDs.contains(sourceBundleID) { plus("copied from AI app", 0.08) }
            else if PromptIntelligence.browserBundleIDs.contains(sourceBundleID) { plus("copied from browser", 0.05) }
        }

        // --- Precision gate -------------------------------------------------------------------
        let strongEvidence = opener >= .instructionWeak && opener != .roleWeak
            || opener == .roleWeak && (imperatives + phraseHits) >= 1
            || placeholderWeight > 0
            || (markerInfo.core >= 1 && markerPoints >= 2)
        var result = positive - negative
        if !strongEvidence, result > 0.45 {
            signals.append(("no strong signal (capped)", 0.45 - result))
            result = 0.45
        }
        score = (min(max(result, 0), 1) * 1_000).rounded() / 1_000
    }

    // MARK: Openers

    /// The first sentence, plus the second line's first sentence when the first line is a heading.
    private static func leadSentences(_ lines: [String]) -> [Substring] {
        guard let first = lines.first, !PIText.isBulletLine(first) else { return [] }
        let isHeading = first.hasPrefix("#")
        let firstClean = PIText.stripLeadingDecoration(Substring(first))
        var result = [firstSentence(firstClean)]
        let wordCount = firstClean.split(whereSeparator: \.isWhitespace).count
        let titleLike = isHeading || (wordCount <= 8 && !(firstClean.last.map { ".!?:,".contains($0) } ?? false))
        if titleLike, lines.count > 1, !PIText.isBulletLine(lines[1]) {
            result.append(firstSentence(PIText.stripLeadingDecoration(Substring(lines[1]))))
        }
        return result
    }

    private static func firstSentence(_ line: Substring) -> Substring {
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if ".!?:;".contains(character) {
                let next = line.index(after: index)
                if next == line.endIndex || line[next].isWhitespace { return line[..<index] }
            }
            index = line.index(after: index)
        }
        return line
    }

    private static func starts(_ words: [String], _ prefix: [String], at offset: Int = 0) -> Bool {
        guard words.count - offset >= prefix.count else { return false }
        for (index, word) in prefix.enumerated() where words[offset + index] != word { return false }
        return true
    }

    private static func containsRoleNoun(_ words: ArraySlice<String>) -> Bool {
        let joined = " " + words.joined(separator: " ")
        return PIVocabulary.roleNouns.contains { joined.contains(" " + $0) }
    }

    private static func detectOpener(_ words: [String]) -> (Opener, Bool) {
        guard !words.isEmpty else { return (.none, false) }
        let w = words

        // Role assignment (EN).
        if starts(w, ["i", "want", "you", "to", "act", "as"]) || starts(w, ["i", "want", "you", "to", "pretend"])
            || starts(w, ["imagine", "you", "are"]) || starts(w, ["imagine", "you're"])
            || starts(w, ["pretend", "you", "are"]) || starts(w, ["pretend", "you're"])
            || starts(w, ["pretend", "to", "be"]) || starts(w, ["roleplay", "as"]) || starts(w, ["role-play", "as"])
            || starts(w, ["play", "the", "role"]) || starts(w, ["take", "on", "the", "role"])
            || starts(w, ["assume", "the", "role"]) || starts(w, ["from", "now", "on", "you"])
            || starts(w, ["you", "are", "going", "to", "act"]) || starts(w, ["you", "will", "act", "as"]) {
            return (.role, false)
        }
        if starts(w, ["act", "as"]) || starts(w, ["acting", "as"]) {
            return (w.count > 2 && (PIVocabulary.articles.contains(w[2]) || containsRoleNoun(w.dropFirst(2)))
                    ? .role : .roleWeak, false)
        }
        if starts(w, ["you", "are"]) || starts(w, ["you're"]) || starts(w, ["youre"]) {
            var rest = w.dropFirst(w[0] == "you" ? 2 : 1)
            if rest.first == "now" { rest = rest.dropFirst() }
            if containsRoleNoun(rest.prefix(8)) { return (.role, false) }
            if let next = rest.first, PIVocabulary.articles.contains(next) { return (.roleWeak, false) }
            return (.none, false)
        }

        // Role assignment (DE).
        if starts(w, ["du", "bist"]) || starts(w, ["sie", "sind"]) || starts(w, ["ihr", "seid"]) {
            let rest = w.dropFirst(2)
            if containsRoleNoun(rest.prefix(8)) { return (.role, false) }
            if w[0] == "du", let next = rest.first, PIVocabulary.germanArticles.contains(next) { return (.roleWeak, false) }
            return (.none, false)
        }
        if starts(w, ["agiere", "als"]) || starts(w, ["agier", "als"]) || starts(w, ["handle", "als"])
            || starts(w, ["fungiere", "als"]) || starts(w, ["verhalte", "dich"]) || starts(w, ["stell", "dir", "vor"])
            || starts(w, ["stelle", "dir", "vor"]) || starts(w, ["schlüpfe", "in"]) || starts(w, ["übernimm", "die", "rolle"])
            || starts(w, ["nimm", "die", "rolle"]) || starts(w, ["versetze", "dich"]) || starts(w, ["tu", "so"])
            || starts(w, ["tue", "so"]) || starts(w, ["sei", "ein"]) || starts(w, ["sei", "eine"]) {
            return (.role, false)
        }

        // Multi-word instructions.
        let instructionPhrases: [[String]] = [
            ["i", "want", "you", "to"], ["i", "need", "you", "to"], ["i'd", "like", "you", "to"],
            ["i", "would", "like", "you", "to"], ["your", "task"], ["your", "job"], ["your", "goal"],
            ["your", "role"], ["your", "mission"], ["deine", "aufgabe"], ["ihre", "aufgabe"], ["dein", "ziel"],
            ["deine", "rolle"], ["ich", "möchte", "dass", "du"], ["ich", "will", "dass", "du"],
            ["ich", "möchte", "dass", "sie"],
        ]
        if instructionPhrases.contains(where: { starts(w, $0) }) {
            return (.instruction, w.prefix(10).contains(where: PIText.isNumberWord))
        }

        // Politeness wrappers: "Please …", "Can you …", "Kannst du bitte …".
        var index = 0
        var polite = false
        while index < w.count {
            if ["please", "pls", "bitte", "kindly"].contains(w[index]) { index += 1; polite = true; continue }
            if index + 1 < w.count,
               (["can", "could", "would", "will"].contains(w[index]) && w[index + 1] == "you")
                || (["kannst", "könntest", "würdest"].contains(w[index]) && w[index + 1] == "du")
                || (["können", "könnten", "würden"].contains(w[index]) && w[index + 1] == "sie") {
                index += 2; polite = true; continue
            }
            if polite, ["mal", "now", "also"].contains(w[index]) { index += 1; continue }
            break
        }
        guard index < w.count else { return (polite ? .polite : .none, false) }
        let verb = w[index]
        var objectIndex = index + 1
        while objectIndex < w.count, ["bitte", "mal", "please", "kurz", "nochmal"].contains(w[objectIndex]) {
            objectIndex += 1
        }
        let next = objectIndex < w.count ? w[objectIndex] : nil
        let quantity = w[min(index + 1, w.count)..<min(index + 4, w.count)].contains(where: PIText.isNumberWord)

        if PIVocabulary.pronounVerbs.contains(verb) {
            guard let next, PIVocabulary.requestPronouns.contains(next) else { return (polite ? .polite : .none, false) }
            return (polite ? .politeInstruction : .instruction, quantity)
        }
        guard PIVocabulary.aiVerbs.contains(verb) else { return (polite ? .polite : .none, false) }
        let hasObject = next.map { PIVocabulary.objectWords.contains($0) || PIText.isNumberWord($0) } ?? false
        if verb == "come" { // "Come up with …"
            return next == "up" ? (polite ? .politeInstruction : .instruction, quantity) : (polite ? .polite : .none, false)
        }
        if PIVocabulary.verbsNeedingObject.contains(verb), !hasObject { return (polite ? .polite : .none, false) }
        if polite { return (hasObject ? .politeInstruction : .instructionWeak, quantity) }
        return (hasObject ? .instruction : .instructionWeak, quantity)
    }

    // MARK: Sentences & structure

    /// Sentences across lines (bullets, markers and Markdown decoration stripped).
    private static func sentences(_ lines: [String]) -> [String] {
        var result: [String] = []
        for line in lines {
            var body = PIText.stripLeadingDecoration(PIText.stripBullet(line))
            // "Task: Write …" → "Write …"
            if let colon = body.firstIndex(of: ":"), body.distance(from: body.startIndex, to: colon) <= 24 {
                let label = body[..<colon].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "*_ "))
                if PIVocabulary.coreMarkers.contains(label) || PIVocabulary.weakMarkers.contains(label) {
                    body = body[body.index(after: colon)...].drop(while: \.isWhitespace)
                }
            }
            var current = ""
            for character in body {
                current.append(character)
                if ".!?".contains(character) {
                    let sentence = current.trimmingCharacters(in: .whitespaces)
                    if !sentence.isEmpty { result.append(sentence) }
                    current = ""
                }
            }
            let tail = current.trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { result.append(tail) }
        }
        return result
    }

    private static func structureMarkers(_ lines: [String]) -> (core: Int, weak: Int, steps: Bool) {
        var core: Set<String> = []
        var weak: Set<String> = []
        var steps = false
        for line in lines {
            let isHeading = line.hasPrefix("#")
            let clean = PIText.stripLeadingDecoration(Substring(line))
            let lower = clean.lowercased()
            if lower.hasPrefix("step 1") || lower.hasPrefix("schritt 1") { steps = true }
            var label: String?
            if let colon = lower.firstIndex(of: ":"), lower.distance(from: lower.startIndex, to: colon) <= 24 {
                label = String(lower[..<colon])
            } else if isHeading {
                label = lower
            }
            guard var candidate = label?.trimmingCharacters(in: CharacterSet(charactersIn: "*_ ")) else { continue }
            if candidate.hasPrefix("your ") || candidate.hasPrefix("deine ") {
                if PIVocabulary.coreMarkers.contains(candidate) { core.insert(candidate) }
                continue
            }
            candidate = candidate.replacingOccurrences(of: "  ", with: " ")
            if PIVocabulary.coreMarkers.contains(candidate) { core.insert(candidate) }
            else if PIVocabulary.weakMarkers.contains(candidate) { weak.insert(candidate) }
        }
        return (core.count, weak.count, steps)
    }

    private static func hasInputBlock(_ lines: [String]) -> Bool {
        guard lines.count >= 3 else { return false }
        for index in 1..<(lines.count - 1) {
            let line = PIText.stripLeadingDecoration(Substring(lines[index]))
            if line.hasSuffix(":"), line.split(whereSeparator: \.isWhitespace).count <= 4, !PIText.isBulletLine(lines[index]) {
                return true
            }
        }
        return false
    }

    private static func requirementBulletCount(_ lines: [String]) -> Int {
        var count = 0
        for line in lines where PIText.isBulletLine(line) {
            let words = PIText.words(PIText.stripBullet(line), limit: 3)
            guard let first = words.first else { continue }
            if PIVocabulary.followUpVerbs.contains(first) || ["must", "should", "max", "maximum", "only",
                                                               "nicht", "maximal", "nur", "immer"].contains(first) {
                count += 1
            }
        }
        return count
    }

    // MARK: Placeholders

    private static func bracketPlaceholderKinds(_ text: String) -> (allCaps: Bool, insertPhrase: Bool) {
        var allCaps = false
        var insert = false
        for content in PlaceholderNormalizer.bracketContents(text) {
            switch PlaceholderNormalizer.classify(content) {
            case .allCaps: allCaps = true
            case .insertPhrase: insert = true
            case .none: break
            }
            if allCaps && insert { break }
        }
        if !insert {
            let lower = text.lowercased()
            insert = ["<your ", "<insert ", "<paste ", "<enter ", "(insert ", "(paste ", "<dein ", "<hier "]
                .contains(where: lower.contains)
        }
        return (allCaps, insert)
    }

    // MARK: Negative signals

    private static func startsWithAny(_ spaced: String, _ phrases: [String]) -> Bool {
        phrases.contains { spaced.hasPrefix(" \($0) ") }
    }

    private static func startsWithGreeting(_ firstLine: String, words: [String]) -> Bool {
        guard !words.isEmpty else { return false }
        let spaced = PIText.spaced(firstLine)
        guard startsWithAny(spaced, PIVocabulary.greetings) else { return false }
        // "Hi Sarah," / "Hallo zusammen!" / "Dear team" — short greeting lines.
        return firstLine.split(whereSeparator: \.isWhitespace).count <= 8
            || firstLine.contains(",") || firstLine.contains("!")
    }

    private static func hasSignOff(_ lines: [String]) -> Bool {
        guard lines.count >= 2 else { return false }
        for line in lines.suffix(4) {
            let lower = line.lowercased()
            guard lower.split(whereSeparator: \.isWhitespace).count <= 5 else { continue }
            let spaced = PIText.spaced(lower)
            if PIVocabulary.signOffs.contains(where: { spaced.hasPrefix(" \($0) ") }) { return true }
        }
        return false
    }

    private static func isTranscript(_ lines: [String]) -> Bool {
        var timestamped = 0
        var labels: [String: Int] = [:]
        var aiLabels = 0
        for line in lines {
            if Self.hasTimestampPrefix(line) { timestamped += 1 }
            var rest = Substring(line)
            if rest.first == "[" || rest.first == "(" {
                if let close = rest.firstIndex(where: { $0 == "]" || $0 == ")" }) {
                    rest = rest[rest.index(after: close)...].drop(while: \.isWhitespace)
                }
            }
            guard let colon = rest.firstIndex(of: ":"), rest.distance(from: rest.startIndex, to: colon) <= 28
            else { continue }
            let label = rest[..<colon].trimmingCharacters(in: .whitespaces)
            guard let first = label.first, first.isLetter,
                  label.split(separator: " ").count <= 3,
                  label.allSatisfy({ $0.isLetter || $0 == " " || $0 == "." || $0 == "-" || $0 == "'" })
            else { continue }
            let lower = label.lowercased()
            if PIVocabulary.coreMarkers.contains(lower) || PIVocabulary.weakMarkers.contains(lower) { continue }
            if PIVocabulary.transcriptSpeakers.contains(lower) { aiLabels += 1 }
            labels[lower, default: 0] += 1
        }
        if timestamped >= 2 { return true }
        if aiLabels >= 3 { return true }
        let labeledLines = labels.values.reduce(0, +)
        return labels.count >= 2 && labeledLines >= 3 && (labels.values.max() ?? 0) >= 2
    }

    private static func hasTimestampPrefix(_ line: String) -> Bool {
        var characters = Substring(line)
        if characters.first == "[" || characters.first == "(" { characters = characters.dropFirst() }
        let hours = characters.prefix(while: \.isNumber)
        guard (1...2).contains(hours.count) else { return false }
        let afterHours = characters.dropFirst(hours.count)
        guard let separator = afterHours.first, separator == ":" || separator == "." else { return false }
        let minutes = afterHours.dropFirst().prefix(while: \.isNumber)
        return minutes.count == 2
    }

    /// Shopping lists, name lists, tag lists: many short lines (or comma items) without sentences.
    private static func isShortItemList(_ lines: [String], text: String) -> Bool {
        let contentLines = lines.filter { line in
            if isCodeLine(line) { return false } // code is judged by the code signal
            let clean = PIText.stripLeadingDecoration(Substring(line)).lowercased()
            guard let colon = clean.firstIndex(of: ":") else { return true }
            let label = String(clean[..<colon])
            return !(PIVocabulary.coreMarkers.contains(label) || PIVocabulary.weakMarkers.contains(label))
        }
        if contentLines.count >= 4 {
            let short = contentLines.filter { line in
                let body = PIText.stripBullet(line)
                let words = body.split(whereSeparator: \.isWhitespace)
                let lastIsPunctuation = body.last.map { ".!?:".contains($0) } ?? false
                return words.count <= 3 && !lastIsPunctuation
            }
            if Double(short.count) / Double(contentLines.count) >= 0.7 { return true }
        }
        if lines.count <= 2 {
            let items = text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if items.count >= 5 {
                let averageWords = Double(items.reduce(0) { $0 + $1.split(whereSeparator: \.isWhitespace).count })
                    / Double(items.count)
                if averageWords <= 2.5 { return true }
            }
        }
        return false
    }

    /// (share of characters inside URLs / email addresses, letters / (letters + digits)).
    private static func characterStats(_ text: String) -> (Double, Double) {
        var linkCharacters = 0
        var total = 0
        for token in text.split(whereSeparator: \.isWhitespace) {
            total += token.count
            let lower = token.lowercased()
            if lower.contains("://") || lower.hasPrefix("www.")
                || (lower.contains("@") && lower.contains(".") && !lower.hasPrefix("@")) {
                linkCharacters += token.count
            }
        }
        var letters = 0
        var digits = 0
        for scalar in text.unicodeScalars {
            if CharacterSet.letters.contains(scalar) { letters += 1 }
            else if CharacterSet.decimalDigits.contains(scalar) { digits += 1 }
        }
        let linkFraction = total > 0 ? Double(linkCharacters) / Double(total) : 0
        let letterRatio = letters + digits > 0 ? Double(letters) / Double(letters + digits) : 0
        return (linkFraction, letterRatio)
    }

    /// Keyword starts that are only code when the line also looks syntactic ("let x = 1", not "let me know").
    private static let keywordPrefixes: [String] = [
        "func ", "let ", "var ", "const ", "def ", "class ", "struct ", "enum ", "return ", "public ", "private ",
        "protected ", "static ", "function ", "package ", "using ", "namespace ", "fn ", "pub ", "export ",
        "async ", "await ", "elif ", "guard ", "catch ", "throw ", "switch ", "case ", "try ", "val ", "int ",
        "void ", "string ", "bool ", "auto ", "if let ", "else:", "else {", "} else", "do {",
    ]
    /// Line starts that are code on their own (case-sensitive).
    private static let codePrefixes: [String] = [
        "import ", "#include", "#import", "#define", "@objc", "@main", "@property", "@State", "@import", "@media",
        "print(", "console.", "echo ", "<?php", "SELECT ", "INSERT ", "DELETE FROM", "CREATE TABLE", "//", "/*",
        "*/", "<div", "<span", "<html", "</", "if (", "for (", "while (", "self.", "this.", "std::", "$ ",
        "npm ", "git ", "sudo ", "#!/", "});", "})", "} ",
    ]

    private static func codeLineFraction(_ lines: [String]) -> Double {
        guard !lines.isEmpty else { return 0 }
        var codeLines = 0
        for rawLine in lines {
            // Template tokens are not code.
            var line = rawLine
            if line.contains("{{") {
                var stripped = ""
                var cursor = line.startIndex
                for range in PromptTemplate.tokenRanges(in: line) {
                    stripped += line[cursor..<range.lowerBound]
                    stripped += "X"
                    cursor = range.upperBound
                }
                stripped += line[cursor...]
                line = stripped
            }
            if isCodeLine(line) { codeLines += 1 }
        }
        return Double(codeLines) / Double(lines.count)
    }

    private static func isCodeLine(_ line: String) -> Bool {
        if line.hasSuffix(";") || line.hasSuffix("{") || line == "}" || line.hasSuffix(");")
            || line.hasSuffix("})") || line.hasSuffix("=>") || line == "]" || line == "};" {
            return true
        }
        if line.hasPrefix("\""), line.contains("\":") { return true } // JSON
        let symbolSet: Set<Character> = ["{", "}", "(", ")", ";", "=", "<", ">", "[", "]"]
        let symbols = line.reduce(0) { $0 + (symbolSet.contains($1) ? 1 : 0) }
        if line.count >= 8, Double(symbols) / Double(line.count) >= 0.12 { return true }
        if line.contains("=>") || line.contains("->") || line.contains("==") || line.contains("!=")
            || line.contains("&&") || line.contains("||") || line.contains(":=") {
            if line.contains("(") || line.contains("{") { return true }
        }
        if codePrefixes.contains(where: { line.hasPrefix($0) }) { return true }
        if keywordPrefixes.contains(where: { line.hasPrefix($0) }) {
            return line.contains(where: { "=({;[".contains($0) }) || line.hasSuffix(")") || line.hasSuffix(":")
        }
        return false
    }
}

// MARK: - Titles

private enum PromptTitler {
    struct Token {
        let text: String
        let lower: String
        /// The token was followed by sentence punctuation (. ! ? : ;).
        let endsSentence: Bool
        /// The token was followed by clause punctuation (, — – ( ) or sentence punctuation.
        let endsClause: Bool
    }

    static let maxLength = 48

    static func title(for body: String) -> String {
        let cleaned = removePlaceholders(body)
        let lines = cleaned.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let firstLine = lines.first else { return "Untitled Prompt" }
        let german = PIText.looksGerman(PIText.words(cleaned, limit: 200))

        // 1. A Markdown heading at the very top is the author's own title.
        if firstLine.hasPrefix("#") {
            let heading = PIText.stripLeadingDecoration(Substring(firstLine))
            let tokens = tokenize(String(heading))
            if (1...8).contains(tokens.count) {
                let label = heading.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ": "))
                if !PIVocabulary.coreMarkers.contains(label), !PIVocabulary.weakMarkers.contains(label) {
                    return finish(tokens.map(\.text), german: german)
                }
            }
        }

        // 2. Role / instruction in the opening sentences.
        let openingLines = Array(lines.prefix(3)).filter { !$0.hasPrefix("#") }
        let opening = openingLines.joined(separator: " ")
        let tokens = tokenize(opening)
        let sentenceStarts = [0] + tokens.indices.filter { tokens[$0].endsSentence }.map { $0 + 1 }
            .filter { $0 < tokens.count }
        var roleTitle: [String]?
        for start in sentenceStarts.prefix(3) {
            let sentence = Array(tokens[start...])
            if let role = roleWords(sentence) {
                if !isGenericRole(role) {
                    roleTitle = role
                    break
                }
                continue
            }
            if let instruction = instructionTitle(sentence, german: german) { return instruction }
            if roleTitle == nil, start == 0, !isLabelLine(sentence) { break }
        }
        if let roleTitle { return finish(roleTitle, german: german) }

        // 3. "Task: …" / "Aufgabe: …" lines.
        for line in lines {
            let lower = line.lowercased()
            for label in ["task:", "your task:", "aufgabe:", "deine aufgabe:", "goal:", "ziel:"] where lower.hasPrefix(label) {
                let rest = String(line.dropFirst(label.count))
                if let instruction = instructionTitle(tokenize(rest), german: german) { return instruction }
            }
        }

        // 4. Fallback: first meaningful words of the first line.
        let fallbackTokens = tokenize(String(PIText.stripLeadingDecoration(Substring(firstLine))))
        var words: [String] = []
        for token in fallbackTokens {
            words.append(token.text)
            if words.count == 6 || token.endsSentence { break }
        }
        return finish(words, german: german)
    }

    // MARK: Pieces

    private static func roleWords(_ tokens: [Token]) -> [String]? {
        let lower = tokens.prefix(8).map(\.lower)
        let openers: [[String]] = [
            ["i", "want", "you", "to", "act", "as"], ["you", "are", "going", "to", "act", "as"],
            ["you", "will", "act", "as"], ["imagine", "you", "are"], ["pretend", "you", "are"],
            ["pretend", "to", "be"], ["act", "as"], ["you", "are", "now"], ["you", "are"], ["you're"],
            ["du", "bist", "jetzt"], ["du", "bist"], ["sie", "sind"], ["agiere", "als"], ["handle", "als"],
            ["fungiere", "als"], ["sei"],
        ]
        guard let opener = openers.first(where: { lower.starts(with: $0) }) else { return nil }
        var index = opener.count
        let skip: Set<String> = ["a", "an", "the", "my", "our", "ein", "eine", "einen", "einer", "der", "die",
                                 "das", "mein", "meine", "unser", "unsere", "now", "jetzt", "nun", "highly",
                                 "very", "extremely", "really", "sehr"]
        while index < tokens.count, skip.contains(tokens[index].lower), !tokens[index].endsClause { index += 1 }
        guard index < tokens.count else { return nil }
        // "You are invited …" / "Du bist spät dran" are not role assignments: require an article or a role noun.
        let needsEvidence = ["you", "you're", "du", "sie"].contains(opener[0])
        if needsEvidence, index == opener.count {
            let candidate = " " + tokens[index...].prefix(4).map(\.lower).joined(separator: " ")
            guard PIVocabulary.roleNouns.contains(where: { candidate.contains(" " + $0) }) else { return nil }
        }
        let stops: Set<String> = [
            "who", "that", "which", "with", "and", "specializing", "specialising", "specialized", "specialised",
            "in", "at", "for", "of", "on", "from", "whose", "named", "called", "working", "helping", "tasked",
            "to", "der", "die", "das", "mit", "und", "für", "im", "in", "bei", "von", "aus", "spezialisiert",
            "whom", "like", "as",
        ]
        var words: [String] = []
        var stoppedBy: String?
        var cursor = index
        while cursor < tokens.count, words.count < 5 {
            let token = tokens[cursor]
            if stops.contains(token.lower) { stoppedBy = token.lower; break }
            words.append(token.text)
            cursor += 1
            if token.endsClause { break }
        }
        guard !words.isEmpty else { return nil }
        // "an expert in SEO" → "Expert in SEO"
        if words.count == 1, let stop = stoppedBy, ["in", "on", "for", "of", "im", "für"].contains(stop) {
            var extra: [String] = []
            var next = cursor + 1
            while next < tokens.count, extra.count < 3 {
                let token = tokens[next]
                if stops.contains(token.lower) { break }
                if !["a", "an", "the", "ein", "eine", "der", "die", "das"].contains(token.lower) { extra.append(token.text) }
                next += 1
                if token.endsClause { break }
            }
            if !extra.isEmpty { words += [stop] + extra }
        }
        return words
    }

    private static func isGenericRole(_ words: [String]) -> Bool {
        let generic: Set<String> = ["helpful", "friendly", "ai", "assistant", "chatbot", "chatgpt", "claude",
                                    "gpt", "language", "model", "large", "an", "a", "hilfreicher", "hilfreiche",
                                    "assistent", "ki", "ki-assistent", "smart", "intelligent", "gemini", "bot"]
        return words.allSatisfy { generic.contains($0.lowercased()) }
    }

    private static func isLabelLine(_ tokens: [Token]) -> Bool {
        guard let first = tokens.first else { return false }
        return first.endsSentence && (PIVocabulary.coreMarkers.contains(first.lower)
                                      || PIVocabulary.weakMarkers.contains(first.lower))
    }

    private static let englishStops: Set<String> = [
        "into", "in", "to", "with", "using", "so", "and", "that", "which", "who", "like", "as", "by", "from",
        "because", "while", "without", "based", "according", "then", "if", "when", "where", "within", "under",
        "over", "at", "via", "through", "but", "or", "for", "about", "on", "is", "are", "be", "you", "i",
        "should", "will", "must", "can", "per", "does", "do", "works", "means", "did", "was", "were", "has",
        "have", "than", "of",
    ]
    private static let germanStops: Set<String> = [
        "an", "für", "über", "mit", "in", "im", "ins", "auf", "zu", "zum", "zur", "und", "oder", "aus", "von",
        "vom", "nach", "als", "bei", "beim", "ohne", "damit", "sodass", "dass", "die", "der", "das", "zusammen",
        "aufs", "unter", "wie", "so", "um", "bis", "ist", "sind", "du",
    ]
    private static let englishFillers: Set<String> = [
        "a", "an", "the", "this", "these", "that", "those", "my", "our", "your", "me", "us", "some", "following",
        "below", "above", "given", "provided", "attached", "it", "please", "what", "how", "why", "whether",
        "exactly", "carefully", "briefly", "quickly", "thoroughly",
    ]
    private static let germanFillers: Set<String> = [
        "ein", "eine", "einen", "einem", "einer", "eines", "die", "der", "das", "den", "dem", "des", "diesen",
        "diese", "dieses", "diesem", "mir", "uns", "mein", "meine", "meinen", "meinem", "unser", "unsere",
        "unseren", "unserem", "folgenden", "folgende", "folgendes", "obigen", "bitte", "mal", "kurz",
        "nachfolgenden", "untenstehenden",
    ]
    private static let germanInfinitives: [String: String] = [
        "schreibe": "schreiben", "schreib": "schreiben", "erstelle": "erstellen", "erstell": "erstellen",
        "generiere": "generieren", "formuliere": "formulieren", "fasse": "zusammenfassen",
        "erkläre": "erklären", "erklär": "erklären", "übersetze": "übersetzen", "übersetz": "übersetzen",
        "verbessere": "verbessern", "überarbeite": "überarbeiten", "korrigiere": "korrigieren",
        "analysiere": "analysieren", "entwirf": "entwerfen", "entwickle": "entwickeln", "nenne": "nennen",
        "liste": "auflisten", "beschreibe": "beschreiben", "vergleiche": "vergleichen", "bewerte": "bewerten",
        "optimiere": "optimieren", "kürze": "kürzen", "vereinfache": "vereinfachen", "prüfe": "prüfen",
        "beantworte": "beantworten", "verfasse": "verfassen", "gestalte": "gestalten", "plane": "planen",
        "strukturiere": "strukturieren", "erzeuge": "erzeugen", "recherchiere": "recherchieren",
    ]
    private static let languages: Set<String> = [
        "english", "german", "french", "spanish", "italian", "portuguese", "dutch", "polish", "turkish",
        "japanese", "chinese", "korean", "russian", "arabic", "swedish", "danish", "norwegian", "finnish",
        "englische", "deutsche", "französische", "spanische", "italienische", "englisch", "deutsch",
    ]

    /// Verbs accepted right after "Help me …" in addition to `aiVerbs`.
    private static let helpVerbs: Set<String> = [
        "make", "decide", "choose", "find", "understand", "pick", "figure", "learn", "think", "start", "get",
        "entscheide", "finde", "wähle", "verstehe", "treffe", "triff", "mache",
    ]
    /// Words that add nothing to a qualifier ("for the code below" → no qualifier).
    private static let genericNouns: Set<String> = [
        "text", "code", "content", "article", "email", "input", "data", "it", "this", "them", "me", "us",
        "page", "message", "notes", "document", "file", "snippet", "following", "below", "above", "words",
        "characters", "sentences", "lines", "paragraphs", "points", "bullet", "bullets", "items",
    ]

    /// Verb + object title for an instruction sentence, or nil when the sentence is not one.
    private static func instructionTitle(_ tokens: [Token], german: Bool) -> String? {
        var index = 0
        var afterHelp = false
        let lower = tokens.map(\.lower)
        let wrappers: [[String]] = [
            ["please"], ["bitte"], ["can", "you"], ["could", "you"], ["would", "you"], ["kannst", "du"],
            ["könntest", "du"], ["your", "task", "is", "to"], ["your", "job", "is", "to"], ["your", "goal", "is", "to"],
            ["i", "want", "you", "to"], ["i", "need", "you", "to"], ["i'd", "like", "you", "to"], ["help", "me"],
            ["help", "us"], ["hilf", "mir"], ["hilf", "uns"], ["deine", "aufgabe", "ist", "es"],
            ["deine", "aufgabe", "ist"], ["ich", "möchte", "dass", "du"],
        ]
        // Strip wrappers: "Please", "Can you", "Your task is to", "I want you to", "Help me".
        var changed = true
        while changed, index < tokens.count {
            changed = false
            let rest = lower[index...]
            for wrapper in wrappers where rest.starts(with: wrapper) {
                if wrapper.first == "help" || wrapper.first == "hilf" {
                    // "Help me write a cover letter" → "Write Cover Letter"; "Help me with …" stays.
                    let next = index + wrapper.count
                    if next < lower.count, PIVocabulary.aiVerbs.contains(lower[next]) || helpVerbs.contains(lower[next]) {
                        index = next
                        afterHelp = true
                        changed = true
                    }
                    break
                }
                index += wrapper.count
                changed = true
                break
            }
        }
        guard index < tokens.count else { return nil }
        let verbToken = tokens[index]
        let verb = verbToken.lower
        let isGive = ["give", "tell", "show", "gib", "nenne", "zeig", "zeige"].contains(verb)
        let germanVerb = germanInfinitives[verb] != nil || ["gib", "hilf", "zeig", "zeige"].contains(verb)
        guard PIVocabulary.aiVerbs.contains(verb) || isGive || (afterHelp && helpVerbs.contains(verb)) else { return nil }
        guard !verbToken.endsSentence else { return nil }

        let isGermanSentence = germanVerb || (german && !PIVocabulary.aiVerbs.contains(verb))
        let stops = isGermanSentence ? germanStops : englishStops
        let fillers = isGermanSentence ? germanFillers : englishFillers
        var object: [String] = []
        var cursor = index + 1
        var stoppedBy: String?
        if verb == "come", cursor + 1 < tokens.count, lower[cursor] == "up", lower[cursor + 1] == "with" {
            cursor += 2
        }
        while cursor < tokens.count, object.count < 5 {
            let token = tokens[cursor]
            if stops.contains(token.lower), !(object.isEmpty && fillers.contains(token.lower)) {
                stoppedBy = token.lower
                break
            }
            if !fillers.contains(token.lower), !PIText.isNumberWord(token.lower) { object.append(token.text) }
            cursor += 1
            if token.endsClause { break }
        }
        guard !object.isEmpty else { return nil }

        // Optional short qualifier: "for a coffee shop", "into German", "into action items".
        var qualifier: [String] = []
        if let stop = stoppedBy {
            let isTranslation = verb.hasPrefix("translat") || verb.hasPrefix("übersetz")
            let isConversion = ["turn", "convert", "transform", "wandle", "verwandle"].contains(verb)
            var extra: [String] = []
            var next = cursor + 1
            while next < tokens.count, extra.count < 4 {
                let token = tokens[next]
                if stops.contains(token.lower) { break }
                let dropped: Set<String> = ["following", "below", "above", "folgenden", "folgende"]
                let isArticle = ["a", "an", "the"].contains(token.lower)
                if !dropped.contains(token.lower), !PIText.isNumberWord(token.lower),
                   !(isArticle && (stop == "into" || stop == "to")) {
                    extra.append(token.text)
                }
                next += 1
                if token.endsClause { break }
            }
            let meaningful = extra.filter { !genericNouns.contains($0.lowercased())
                && !["a", "an", "the"].contains($0.lowercased()) }
            let isLanguage = extra.count == 1 && languages.contains(extra[0].lowercased())
            if isTranslation {
                if isLanguage, stop == "into" || stop == "to" || stop == "ins" {
                    qualifier = [isGermanSentence ? stop : "to"] + extra
                }
            } else if !isGermanSentence, !meaningful.isEmpty, object.count + extra.count + 2 <= 7,
                      (["for", "about", "on", "of"].contains(stop) && object.count <= 3) || (stop == "into" && isConversion) {
                qualifier = [stop] + extra
            }
        }

        if isGermanSentence {
            if verb == "gib" || verb == "zeig" || verb == "zeige" { return finish(object + qualifier, german: true) }
            if object.count >= 2 || germanInfinitives[verb] == nil { return finish(object + qualifier, german: true) }
            return finish(object + qualifier + [germanInfinitives[verb] ?? verb], german: true)
        }
        if isGive { return finish(object + qualifier, german: false) }
        return finish([verbToken.text] + object + qualifier, german: false)
    }

    // MARK: Tokenizing & formatting

    static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        for raw in text.split(whereSeparator: \.isWhitespace) {
            let trailing = raw.reversed().prefix(while: { !($0.isLetter || $0.isNumber) })
            let core = raw.drop(while: { !($0.isLetter || $0.isNumber) })
                .dropLast(trailing.count)
            guard !core.isEmpty, core.contains(where: { $0.isLetter || $0.isNumber }) else {
                // Standalone punctuation ("—", "-", "&") ends a clause, except "&".
                if raw == "&", !tokens.isEmpty { tokens.append(Token(text: "&", lower: "&", endsSentence: false, endsClause: false)) }
                else if let last = tokens.popLast() {
                    tokens.append(Token(text: last.text, lower: last.lower, endsSentence: last.endsSentence, endsClause: true))
                }
                continue
            }
            let punctuation = String(trailing)
            let endsSentence = punctuation.contains(where: { ".!?:;".contains($0) })
            let endsClause = endsSentence || punctuation.contains(where: { ",)—–(\"”“".contains($0) })
            let text = String(core)
            tokens.append(Token(text: text, lower: text.lowercased(), endsSentence: endsSentence, endsClause: endsClause))
        }
        return tokens
    }

    private static func removePlaceholders(_ body: String) -> String {
        var result = ""
        var cursor = body.startIndex
        for range in PromptTemplate.tokenRanges(in: body) {
            result += body[cursor..<range.lowerBound]
            result += " "
            cursor = range.upperBound
        }
        result += body[cursor...]
        // [ALL CAPS] / [insert …] placeholders carry no title meaning.
        var output = ""
        var index = result.startIndex
        while index < result.endIndex {
            if result[index] == "[", let close = boundedClose(in: result, after: index) {
                let content = String(result[result.index(after: index)..<close])
                if PlaceholderNormalizer.classify(content) != .none {
                    output += " "
                    index = result.index(after: close)
                    continue
                }
            }
            output.append(result[index])
            index = result.index(after: index)
        }
        return output
    }

    /// The matching "]" within 61 characters on the same line (keeps the scan linear).
    private static func boundedClose(in text: String, after open: String.Index) -> String.Index? {
        var probe = text.index(after: open)
        var steps = 0
        while probe < text.endIndex, steps <= 61 {
            let character = text[probe]
            if character == "]" { return probe }
            if character == "[" || character.isNewline { return nil }
            probe = text.index(after: probe)
            steps += 1
        }
        return nil
    }

    private static let smallWords: Set<String> = [
        "a", "an", "the", "and", "but", "or", "nor", "for", "so", "yet", "as", "at", "by", "in", "of", "off",
        "on", "per", "to", "up", "via", "vs", "with", "from", "into", "over",
    ]

    /// Title Case (English) or sentence start capitalisation (German), trimmed to `maxLength`.
    static func finish(_ rawWords: [String], german: Bool) -> String {
        var words = rawWords.filter { !$0.isEmpty }
        // Drop dangling connectors at the end ("Write Tests for" → "Write Tests").
        let dangling: Set<String> = smallWords.union(["und", "oder", "für", "mit", "der", "die", "das", "&"])
        while let last = words.last, words.count > 1, dangling.contains(last.lowercased()) { words.removeLast() }
        guard !words.isEmpty else { return "Untitled Prompt" }

        var formatted: [String] = []
        for (index, word) in words.enumerated() {
            if german {
                formatted.append(index == 0 ? capitalizeFirst(word) : word)
            } else if index > 0, index < words.count - 1, smallWords.contains(word.lowercased()) {
                formatted.append(word.lowercased())
            } else {
                formatted.append(capitalizeEnglish(word))
            }
        }
        var title = formatted.joined(separator: " ")
        while title.count > maxLength, formatted.count > 1 {
            formatted.removeLast()
            while let last = formatted.last, formatted.count > 1, dangling.contains(last.lowercased()) {
                formatted.removeLast()
            }
            title = formatted.joined(separator: " ")
        }
        if title.count > maxLength { title = String(title.prefix(maxLength - 1)) + "…" }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?-–—"))
        return title.isEmpty ? "Untitled Prompt" : title
    }

    private static func capitalizeFirst(_ word: String) -> String {
        guard let first = word.first else { return word }
        return String(first).uppercased() + word.dropFirst()
    }

    private static func capitalizeEnglish(_ word: String) -> String {
        // Keep deliberate casing: SEO, iOS, JavaScript, macOS.
        if word.dropFirst().contains(where: \.isUppercase) || word.first?.isUppercase == true && word.count > 1
            && word.allSatisfy({ !$0.isLowercase }) {
            return word
        }
        // "e-mail" → "E-Mail", "step-by-step" → "Step-by-Step"
        let parts = word.split(separator: "-", omittingEmptySubsequences: false).enumerated().map { index, part in
            let text = String(part)
            if index > 0, smallWords.contains(text.lowercased()) { return text.lowercased() }
            return capitalizeFirst(text)
        }
        return parts.joined(separator: "-")
    }
}

// MARK: - Tags

private enum PromptTagger {
    /// Keywords per tag. `*` suffix = word-prefix match, otherwise whole word/phrase.
    static let keywordMap: [(tag: String, keywords: [String])] = [
        ("code", ["code", "coding", "function", "functions", "bug", "bugs", "debug*", "refactor*", "unit test*",
                  "swift", "swiftui", "python", "javascript", "typescript", "java", "kotlin", "rust", "golang",
                  "regex", "programming", "programmier*", "compile*", "stack trace", "pull request*", "xctest",
                  "algorithm*", "api", "repository", "codebase", "quellcode", "snippet", "pytest", "jest",
                  "sql query", "developer*", "software", "script*", "edge case*", "commit*", "github",
                  "test case*", "entwickler*", "frontend", "backend"]),
        ("email", ["email", "emails", "e mail", "e mails", "mail", "mails", "inbox", "reply to", "replies",
                   "newsletter", "subject line", "recipient", "betreff", "e-mail"]),
        ("seo", ["seo", "keyword", "keywords", "meta description", "search intent", "serp", "ranking",
                 "backlink*", "title tag", "suchmaschine*"]),
        ("social", ["social media", "linkedin", "instagram", "twitter", "tweet*", "tiktok", "facebook",
                    "threads", "hashtag*", "caption*", "reel", "reels", "youtube", "social post", "x post"]),
        ("marketing", ["marketing", "campaign*", "ad copy", "ads", "brand*", "headline*", "tagline*", "slogan*",
                       "landing page", "conversion*", "cta", "call to action", "copywrit*", "product launch",
                       "werbung", "kampagne*", "zielgruppe", "werbetext*", "marke", "go to market", "sales",
                       "outreach", "cold email", "prospect*", "brand name*", "business name*"]),
        ("translation", ["translat*", "übersetz*", "localiz*", "localis*", "lokalisier*", "into german",
                         "into english", "ins englische", "ins deutsche"]),
        ("summary", ["summar*", "tl dr", "tldr", "key points", "recap", "digest", "zusammenfass*",
                     "kernaussage*", "stichpunkt*", "takeaway*", "bottom line", "overview", "fasse"]),
        ("analysis", ["analy*", "pros and cons", "pros cons", "pros & cons", "compare", "comparison", "evaluate",
                      "evaluation", "swot", "decision*", "decide", "trade off*", "tradeoff*", "assess*",
                      "critique", "bewert*", "vergleich*", "entscheid*", "vor und nachteile", "vorteile",
                      "nachteile", "risks"]),
        ("research", ["research*", "sources", "study", "studies", "literature", "citation*", "cite", "evidence",
                      "fact check*", "recherch*", "quellen", "studie", "studien"]),
        ("product", ["product manager", "feature*", "user story", "user stories", "roadmap*", "prd",
                     "requirements", "customer feedback", "produkt*", "anforderung*", "spec", "specification"]),
        ("design", ["design", "designs", "ui", "ux", "figma", "layout*", "color palette", "typography",
                    "wireframe*", "mockup*", "logo*", "gestaltung"]),
        ("data", ["data", "dataset*", "csv", "sql", "spreadsheet*", "excel", "chart*", "statistic*", "json",
                  "daten", "tabelle*", "statistik*", "pivot"]),
        ("career", ["resume", "résumé", "cover letter", "job interview", "interview*", "lebenslauf",
                    "bewerbung*", "karriere*", "career*", "linkedin profile", "job description", "stellenanzeige*"]),
        ("learning", ["learn*", "teach*", "tutor*", "lesson*", "quiz*", "flashcard*", "beginner*", "eli5",
                      "like i'm five", "like i am five", "simple terms", "study guide", "lern*", "für anfänger",
                      "einfach erklärt", "lehrer*"]),
        ("productivity", ["meeting*", "action items", "to do", "todo*", "task list", "agenda*", "schedule*",
                          "priorit*", "follow up", "besprechung*", "protokoll*", "termin*", "aufgabenliste",
                          "next steps", "nächste schritte"]),
        ("ai", ["prompt", "prompts", "prompt engineer*", "chatgpt", "llm", "gpt", "ai model", "language model",
                "system prompt"]),
        ("writing", ["writing", "rewrite*", "proofread*", "grammar", "spelling", "essay*", "paragraph*", "tone",
                     "polish", "wording", "copyedit*", "story", "stories", "prose", "draft", "sentences",
                     "blog post*", "article", "umschreib*", "formulier*", "korrektur*", "grammatik",
                     "rechtschreib*", "aufsatz", "absatz", "absätze", "schreibstil", "überarbeit*", "text"]),
    ]

    static let collectionForTag: [String: String] = [
        "code": PromptSeedLibrary.CollectionName.coding,
        "data": PromptSeedLibrary.CollectionName.analysis,
        "writing": PromptSeedLibrary.CollectionName.writing,
        "email": PromptSeedLibrary.CollectionName.writing,
        "translation": PromptSeedLibrary.CollectionName.writing,
        "marketing": PromptSeedLibrary.CollectionName.marketing,
        "seo": PromptSeedLibrary.CollectionName.marketing,
        "social": PromptSeedLibrary.CollectionName.marketing,
        "summary": PromptSeedLibrary.CollectionName.productivity,
        "productivity": PromptSeedLibrary.CollectionName.productivity,
        "learning": PromptSeedLibrary.CollectionName.productivity,
        "analysis": PromptSeedLibrary.CollectionName.analysis,
        "research": PromptSeedLibrary.CollectionName.analysis,
        "product": PromptSeedLibrary.CollectionName.analysis,
        "design": PromptSeedLibrary.CollectionName.marketing,
        "ai": PromptSeedLibrary.CollectionName.productivity,
    ]

    /// Generic tags weigh less when choosing a collection.
    static let collectionWeight: [String: Double] = [
        "writing": 0.6, "learning": 0.5, "design": 0.5, "product": 0.7, "data": 0.8, "ai": 0.5,
    ]

    /// `keywordMap` in `spaced` form, computed once: (tag, [(normalized keyword, isPrefix)]).
    private static let normalizedKeywords: [(tag: String, keywords: [(text: String, isPrefix: Bool)])] =
        keywordMap.map { entry in
            (entry.tag, entry.keywords.compactMap { keyword in
                let normalized = PIText.spaced(keyword).trimmingCharacters(in: .whitespaces)
                return normalized.isEmpty ? nil : (normalized, keyword.hasSuffix("*"))
            })
        }

    /// Tags with their number of distinct keyword hits, most relevant first (ties keep map order).
    static func rankedTags(for body: String) -> [(tag: String, hits: Int)] {
        let spaced = PIText.spaced(body)
        var result: [(tag: String, hits: Int, order: Int)] = []
        for (order, entry) in normalizedKeywords.enumerated() {
            var hits = 0
            for keyword in entry.keywords {
                let found = keyword.isPrefix ? PIText.containsPrefix(spaced, keyword.text)
                                             : PIText.containsPhrase(spaced, keyword.text)
                if found { hits += 1 }
            }
            if hits > 0 { result.append((entry.tag, hits, order)) }
        }
        result.sort { $0.hits != $1.hits ? $0.hits > $1.hits : $0.order < $1.order }
        return result.map { ($0.tag, $0.hits) }
    }
}

// MARK: - Placeholder normalization

private enum PlaceholderNormalizer {
    enum Kind { case none, allCaps, insertPhrase }

    private static let ignoredAllCaps: Set<String> = [
        "TODO", "FIXME", "NOTE", "NB", "WIP", "EDIT", "EDITED", "UPDATE", "UPDATED", "SIC", "TBD", "TBA", "OK",
        "DONE", "X", "PS", "AD", "BC", "AM", "PM",
    ]
    private static let insertVerbs: Set<String> = [
        "insert", "paste", "enter", "add", "put", "type", "write", "fill", "place", "include",
    ]
    private static let germanInsertWords: Set<String> = [
        "einfügen", "eingeben", "einsetzen", "eintragen", "hier", "füge", "ein", "gib", "setze",
    ]

    /// Bracket contents `[…]` in the text (single line, ≤ 60 chars), with simple Markdown exclusions.
    static func bracketContents(_ text: String) -> [String] {
        var contents: [String] = []
        var open: String.Index?
        var length = 0
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "[" {
                open = index
                length = 0
            } else if character == "]" {
                if let start = open { contents.append(String(text[text.index(after: start)..<index])) }
                open = nil
            } else if character.isNewline {
                open = nil
            } else if open != nil {
                length += 1
                if length > 60 { open = nil }
            }
            index = text.index(after: index)
        }
        return contents
    }

    static func classify(_ rawContent: String) -> Kind {
        let content = rawContent.trimmingCharacters(in: .whitespaces)
        guard content.count >= 2, content.count <= 60, !content.contains("://") else { return .none }
        let letters = content.filter(\.isLetter)
        guard letters.count >= 2 else { return .none } // [ ], [x], [1], [12]
        let words = content.split(whereSeparator: { $0.isWhitespace })
        if letters.allSatisfy({ $0.isUppercase }), words.count <= 6,
           content.allSatisfy({ $0.isLetter || $0.isNumber || " _-/'&".contains($0) }),
           !ignoredAllCaps.contains(content) {
            return .allCaps
        }
        if insertKey(content) != nil { return .insertPhrase }
        return .none
    }

    /// Variable name for an "insert"-style placeholder: "Insert text here" → "text".
    static func insertKey(_ content: String) -> String? {
        var words = content.lowercased()
            .split(whereSeparator: { $0.isWhitespace || $0 == ":" || $0 == "…" || $0 == "." })
            .map(String.init)
        guard !words.isEmpty, words.count <= 7 else { return nil }
        var matched = false
        if let first = words.first, insertVerbs.contains(first) {
            words.removeFirst()
            if words.first == "in" { words.removeFirst() } // "fill in …"
            while let first = words.first, ["your", "the", "a", "an", "of"].contains(first), words.count > 1 {
                words.removeFirst()
            }
            matched = true
        } else if let first = words.first, ["your", "dein", "deine", "ihr", "ihre", "deinen"].contains(first),
                  words.count <= 4 {
            matched = true
        }
        if words.contains(where: { ["einfügen", "eingeben", "einsetzen", "eintragen"].contains($0) }) {
            words.removeAll { germanInsertWords.contains($0) }
            matched = true
        }
        guard matched else { return nil }
        while let last = words.last, ["here", "below", "hier"].contains(last) { words.removeLast() }
        words.removeAll { $0 == "here" || $0 == "hier" }
        let key = words.joined(separator: " ")
        guard !key.isEmpty, words.count <= 4, PromptTemplate.isValidVariableName(key) else { return nil }
        return key
    }

    private static func allCapsKey(_ content: String) -> String? {
        var cleaned = ""
        for character in content.trimmingCharacters(in: .whitespaces) {
            if character.isLetter || character.isNumber || character == "_" || character == "-" || character == " " {
                cleaned.append(character)
            } else {
                cleaned.append(" ")
            }
        }
        let key = PromptTemplate.normalizedKey(cleaned)
        return PromptTemplate.isValidVariableName(key) ? key : nil
    }

    static func normalizeLine(_ line: String) -> String {
        guard line.contains("[") || line.contains("<") else { return line }
        var output = ""
        var index = line.startIndex
        var inCode = false
        let atLineStart: (String.Index) -> Bool = { position in
            line[line.startIndex..<position].allSatisfy(\.isWhitespace)
        }
        while index < line.endIndex {
            let character = line[index]
            if character == "`" {
                inCode.toggle()
                output.append(character)
                index = line.index(after: index)
                continue
            }
            if !inCode, character == "[" || character == "<",
               let replacement = replacement(in: line, at: index, isLineStart: atLineStart(index)) {
                output += replacement.text
                index = replacement.end
                continue
            }
            output.append(character)
            index = line.index(after: index)
        }
        return output
    }

    private static func replacement(in line: String, at open: String.Index,
                                    isLineStart: Bool) -> (text: String, end: String.Index)? {
        let isAngle = line[open] == "<"
        let closeCharacter: Character = isAngle ? ">" : "]"
        let afterOpen = line.index(after: open)
        guard afterOpen < line.endIndex,
              let close = line[afterOpen...].firstIndex(where: { $0 == closeCharacter || $0 == "[" || $0 == "<" }),
              line[close] == closeCharacter else { return nil }
        let content = String(line[afterOpen..<close])
        let end = line.index(after: close)

        // Context exclusions.
        if open > line.startIndex {
            let previous = line[line.index(before: open)]
            if previous.isLetter || previous.isNumber || "_])[!\\".contains(previous) { return nil } // a[i], ![img], [[wiki]]
        }
        if end < line.endIndex {
            let next = line[end]
            if next == "(" || next == "[" { return nil } // [text](url), [text][ref]
            if next == ":", isLineStart, !isAngle { return nil } // [ref]: https://…
            if next == "]" { return nil }
        }

        let key: String?
        if isAngle {
            // Only obvious fill-in phrases; never XML/HTML tags like <instructions>.
            key = content.contains(" ") ? insertKey(content) : nil
        } else {
            switch classify(content) {
            case .allCaps: key = allCapsKey(content)
            case .insertPhrase: key = insertKey(content)
            case .none: key = nil
            }
        }
        guard let key, let name = variableName(forPlaceholder: key) else { return nil }
        return ("{{\(name)}}", end)
    }

    // MARK: Built-in collisions

    /// Placeholder wording that explicitly asks for the live value, so it stays a built-in
    /// (normalized key → name to emit). "Current date" isn't an alias itself, so it maps to the
    /// canonical name. Deictic words (today / now / heute / jetzt) always mean the present moment.
    private static let explicitBuiltinNames: [String: String] = [
        "clipboard": "clipboard", "zwischenablage": "zwischenablage", "pasteboard": "clipboard",
        "today": "today", "heute": "heute", "now": "now", "jetzt": "jetzt",
        "current date": "date", "current time": "time", "current date and time": "datetime",
        "current weekday": "weekday", "current app": "current app", "frontmost app": "frontmost app",
        "aktuelles datum": "datum", "aktuelle uhrzeit": "uhrzeit", "aktuelle zeit": "uhrzeit",
    ]

    /// User-variable names for German placeholders that spell a built-in alias (with the right article).
    private static let germanUserNames: [String: String] = [
        "datum": "das datum", "uhrzeit": "die uhrzeit", "zeit": "die zeit", "zeitstempel": "der zeitstempel",
        "wochentag": "der wochentag", "anwendung": "die anwendung",
        "datum uhrzeit": "der zeitpunkt", "datum und uhrzeit": "der zeitpunkt",
    ]

    /// The variable name a bracket placeholder becomes. A bracket like `[DATE]`, `[TIME]`,
    /// `[APPLICATION]` or `[Insert date here]` is a value the author wants typed in (the event's date,
    /// the app being described), not today's date — emitting `{{date}}` would silently auto-fill it and
    /// hide the field. Such keys become a non-colliding user variable (`{{the date}}`, label
    /// "The date"); only `explicitBuiltinNames` stay automatic. nil when no valid name exists.
    private static func variableName(forPlaceholder key: String) -> String? {
        let spaced = PromptTemplate.normalizedKey(
            key.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " "))
        if let builtinName = explicitBuiltinNames[spaced] { return builtinName }
        guard BuiltinVariable(variableName: key) != nil else { return key }
        let name = germanUserNames[spaced] ?? "the \(key)"
        guard PromptTemplate.isValidVariableName(name), BuiltinVariable(variableName: name) == nil else { return nil }
        return name
    }
}
