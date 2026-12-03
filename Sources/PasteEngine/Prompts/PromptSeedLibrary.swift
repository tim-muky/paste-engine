import Foundation

/// Starter content installed on first run. Most prompts use `{{clipboard}}`, so they work
/// instantly on whatever the user just copied.
///
/// IDs are stable (deterministic UUIDs), so seeding twice never creates duplicates and the app
/// can recognise untouched starter prompts (`isSeedPrompt(id:)`).
enum PromptSeedLibrary {
    /// Collection names — `PromptIntelligence.suggestedCollectionName` returns one of these.
    enum CollectionName {
        static let writing = "Writing"
        static let coding = "Coding"
        static let marketing = "Marketing"
        static let productivity = "Productivity"
        static let analysis = "Analysis"
        static let all = [writing, coding, marketing, productivity, analysis]
    }

    static func collections() -> [PromptCollection] {
        let created = Date(timeIntervalSinceReferenceDate: 800_000_000) // stable, before any user data
        return collectionSeeds.enumerated().map { index, seed in
            PromptCollection(id: seedUUID(seed.idSuffix), name: seed.name, systemImage: seed.systemImage,
                             color: seed.color, sortIndex: index, createdAt: created)
        }
    }

    /// Starter prompts, assigned to the matching collection (by name, case-insensitive) from
    /// `collections`. A prompt whose collection is missing gets `collectionID = nil`.
    static func prompts(for collections: [PromptCollection]) -> [Prompt] {
        var idsByName: [String: UUID] = [:]
        for collection in collections {
            let key = collection.name.lowercased()
            if idsByName[key] == nil { idsByName[key] = collection.id }
        }
        let now = Date.now
        return promptSeeds.enumerated().map { index, seed in
            // Newest first in "recent" sorts: the first seed gets the latest timestamp.
            let created = now.addingTimeInterval(-Double(index))
            return Prompt(id: seedUUID(seed.idSuffix), title: seed.title, body: seed.body,
                          collectionID: idsByName[seed.collection.lowercased()], tags: seed.tags,
                          isFavorite: seed.favorite, notes: seed.notes, createdAt: created, updatedAt: created)
        }
    }

    /// True for the stable ID of a built-in starter prompt or collection.
    static func isSeedPrompt(id: UUID) -> Bool { seedIDs.contains(id) }

    // MARK: - Content

    private struct CollectionSeed {
        let idSuffix: String
        let name: String
        let systemImage: String
        let color: CollectionColor
    }

    private struct PromptSeed {
        let idSuffix: String
        let title: String
        let collection: String
        let tags: [String]
        let favorite: Bool
        let notes: String
        let body: String
    }

    private static let collectionSeeds: [CollectionSeed] = [
        CollectionSeed(idSuffix: "c00000000001", name: CollectionName.writing,
                       systemImage: "pencil.and.scribble", color: .indigo),
        CollectionSeed(idSuffix: "c00000000002", name: CollectionName.coding,
                       systemImage: "chevron.left.forwardslash.chevron.right", color: .teal),
        CollectionSeed(idSuffix: "c00000000003", name: CollectionName.marketing,
                       systemImage: "megaphone", color: .pink),
        CollectionSeed(idSuffix: "c00000000004", name: CollectionName.productivity,
                       systemImage: "checklist", color: .orange),
        CollectionSeed(idSuffix: "c00000000005", name: CollectionName.analysis,
                       systemImage: "chart.bar.xaxis", color: .blue),
    ]

    private static let promptSeeds: [PromptSeed] = [
        PromptSeed(
            idSuffix: "a00000000001", title: "Polish My Writing", collection: CollectionName.writing,
            tags: ["editing"], favorite: true,
            notes: "Copy any text, then run this to get a clean, ready-to-send version.",
            body: """
            Polish the text below so it reads clearly and naturally, in a {{tone|Professional|Friendly|Concise}} tone.

            - Fix grammar, spelling and punctuation.
            - Tighten wordy sentences, but keep my meaning, facts and voice.
            - Keep the original language and formatting.

            Return only the improved text, no commentary.

            Text:
            {{clipboard}}
            """),
        PromptSeed(
            idSuffix: "a00000000002", title: "Translate German ⇄ English", collection: CollectionName.writing,
            tags: ["translation"], favorite: false,
            notes: "Detects the direction automatically.",
            body: """
            Translate the text below. If it is in German, translate it into English; otherwise translate it into German.

            - Keep the meaning, tone and formatting (lists, line breaks, Markdown).
            - Prefer natural, idiomatic phrasing over a word-for-word translation.
            - Leave names, code, numbers and URLs unchanged.

            Return only the translation.

            {{clipboard}}
            """),
        PromptSeed(
            idSuffix: "a00000000003", title: "Reply to an Email", collection: CollectionName.writing,
            tags: ["email", "reply"], favorite: false,
            notes: "Copy the email you received, then run this.",
            body: """
            Write a reply to the email below.

            Goal: {{goal:Thank them and confirm the next steps}}
            Tone: {{tone|Warm|Professional|Brief}}

            - Answer every question they asked, in the order they asked it.
            - Keep it under 150 words and write in the language of their email.
            - No subject line, no placeholders — end with a short, friendly sign-off.

            Email:
            {{clipboard}}
            """),
        PromptSeed(
            idSuffix: "a00000000004", title: "Summarize into Key Points", collection: CollectionName.productivity,
            tags: ["summary"], favorite: true,
            notes: "Works on articles, threads, reports and transcripts.",
            body: """
            Summarize the text below in {{number of points:5}} concise bullet points.

            - Lead with the most important point.
            - One sentence per bullet; keep concrete numbers, names and dates.
            - Don't add anything that isn't in the text.

            End with a one-line "Bottom line:" takeaway.

            {{clipboard}}
            """),
        PromptSeed(
            idSuffix: "a00000000005", title: "Explain This Code", collection: CollectionName.coding,
            tags: ["code", "learning"], favorite: false,
            notes: "Copy a function or file, then run this.",
            body: """
            Explain what the code below does, for a {{level|beginner|intermediate|senior}} developer.

            1. Start with a two-sentence overview of its purpose.
            2. Walk through the important parts step by step.
            3. Point out anything surprising: side effects, edge cases, hidden assumptions.

            Use short paragraphs and quote the relevant lines.

            {{clipboard}}
            """),
        PromptSeed(
            idSuffix: "a00000000006", title: "Review This Code", collection: CollectionName.coding,
            tags: ["code", "review"], favorite: true,
            notes: "A careful pull-request style review.",
            body: """
            Review the code below like a senior engineer doing a careful pull-request review.

            Look for:
            - Bugs, crashes and unhandled edge cases
            - Security and data-handling problems
            - Performance issues
            - Readability and naming

            For each finding give: severity (high / medium / low), the line or snippet, why it matters, and a concrete fix. Finish with the three most important changes. If the code is solid, say so — don't invent problems.

            {{clipboard}}
            """),
        PromptSeed(
            idSuffix: "a00000000007", title: "Write Unit Tests", collection: CollectionName.coding,
            tags: ["code", "testing"], favorite: false,
            notes: "Change the framework field to pytest, Jest, JUnit …",
            body: """
            Write thorough unit tests for the code below using {{framework:XCTest}}.

            - Cover the happy path, edge cases and failure cases.
            - One behavior per test, with descriptive test names.
            - Use fakes or stubs instead of the real network, disk or clock.
            - Don't change the code under test; if something is hard to test, explain why in one line.

            Return only the test code in a single code block.

            {{clipboard}}
            """),
        PromptSeed(
            idSuffix: "a00000000008", title: "Social Post Variants", collection: CollectionName.marketing,
            tags: ["social"], favorite: false,
            notes: "Turns notes, articles or announcements into ready-to-post drafts.",
            body: """
            Turn the text below into 3 {{platform|LinkedIn|Instagram|X}} posts, each with a different angle: an insight, a short story, and a question for the audience.

            - Open with a strong hook in the first line.
            - Match the platform's style and length limits.
            - At most 3 relevant hashtags, at the end.
            - No clichés, no emoji overload.

            Source:
            {{clipboard}}
            """),
        PromptSeed(
            idSuffix: "a00000000009", title: "SEO Title & Meta Description", collection: CollectionName.marketing,
            tags: ["seo"], favorite: false,
            notes: "Copy the page text, then run this.",
            body: """
            You are an experienced SEO copywriter. Based on the page content below, write 3 options for the keyword "{{main keyword}}", each with:

            - an SEO title (max. 60 characters) that starts with or naturally includes the keyword
            - a meta description (max. 155 characters) with a clear benefit and a call to action

            No clickbait, no keyword stuffing. Put the character count after each line.

            Page content:
            {{clipboard}}
            """),
        PromptSeed(
            idSuffix: "a00000000010", title: "Meeting Notes → Action Items", collection: CollectionName.productivity,
            tags: ["meetings", "summary"], favorite: false,
            notes: "Paste raw notes or a transcript.",
            body: """
            Turn these meeting notes into a clear follow-up.

            ## Decisions
            A short bullet list of what was decided.

            ## Action items
            A table with the columns Task | Owner | Due date. Write "TBD" where the notes don't say.

            ## Open questions
            Anything that is still unresolved.

            Be brief and factual — don't invent owners, dates or decisions.

            Notes:
            {{clipboard}}
            """),
        PromptSeed(
            idSuffix: "a00000000011", title: "Pros & Cons Decision Helper", collection: CollectionName.analysis,
            tags: ["decision"], favorite: false,
            notes: "Add background in the clipboard or the context field.",
            body: """
            Help me make this decision: {{decision}}

            Context:
            {{clipboard}}

            1. List the realistic options, including one I might be missing.
            2. For each option, give the key pros, cons and risks.
            3. Score each option from 1 to 5 against what matters most here: {{priorities:cost, speed, quality}}.
            4. Recommend one option, explain why in two sentences, and name what would change your mind.
            """),
        PromptSeed(
            idSuffix: "a00000000012", title: "Improve This Prompt", collection: CollectionName.productivity,
            tags: ["ai", "prompting"], favorite: false,
            notes: "Copy a rough prompt, then run this to sharpen it.",
            body: """
            You are an expert prompt engineer. Rewrite the prompt below so an AI model gets it right on the first try.

            - State the goal, the audience and the expected output format explicitly.
            - Add useful constraints (length, tone, structure) and remove anything vague.
            - Keep the author's intent; ask at most 2 clarifying questions if something essential is missing.

            Return the improved prompt in a code block, followed by one line explaining the biggest change.

            Prompt:
            {{clipboard}}
            """),
    ]

    private static let seedIDs: Set<UUID> = Set(
        collectionSeeds.map { seedUUID($0.idSuffix) } + promptSeeds.map { seedUUID($0.idSuffix) })

    /// Deterministic UUIDs in a private namespace ("5EED…"). The fallback never triggers for the
    /// hard-coded 12-hex-digit suffixes above, but keeps this crash-free.
    private static func seedUUID(_ suffix: String) -> UUID {
        UUID(uuidString: "5EED0000-0000-4000-8000-\(suffix)") ?? UUID()
    }
}
