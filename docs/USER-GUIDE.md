# Paste Engine — User Guide

Paste Engine is a menu-bar app for macOS 26 (Tahoe) that does two jobs:

- **Clipboard manager.** It keeps a searchable history of everything you copy (text, formatted text, links, images, files) and pastes any of it back into the app you're working in.
- **AI prompt manager.** It stores your prompts with fill-in variables and sends them to Claude, ChatGPT, Perplexity or Gemini in one keystroke.

Everything it stores is encrypted on your Mac and tied to its Secure Enclave. Nothing is uploaded anywhere.

This guide covers every screen and setting. For a short overview see the [README](../README.md). For how the encryption works see [SECURITY.md](SECURITY.md).

> Version 1.0.0 · requires macOS 26 or later.

---

## Contents

1. [Getting started](#1-getting-started)
2. [Where to find Paste Engine](#2-where-to-find-paste-engine)
3. [The Quick Panel](#3-the-quick-panel)
4. [The menu bar icon and dashboard](#4-the-menu-bar-icon-and-dashboard)
5. [The Library](#5-the-library)
6. [Writing prompts with variables](#6-writing-prompts-with-variables)
7. [Prompt suggestions](#7-prompt-suggestions)
8. [Import, export and backups](#8-import-export-and-backups)
9. [What gets recorded](#9-what-gets-recorded)
10. [Secrets](#10-secrets)
11. [Locking the vault](#11-locking-the-vault)
12. [Settings reference](#12-settings-reference)
13. [Troubleshooting](#13-troubleshooting)
14. [Keyboard shortcuts](#14-keyboard-shortcuts)

---

## 1. Getting started

### Install

From the project folder:

```bash
INSTALL=1 scripts/build.sh
```

This builds the app, copies it to `/Applications/Paste Engine.app` and restarts any running copy. Open it once; after that it starts by itself when you log in.

### The welcome tour

The first launch opens a four-page welcome window. Continue never needs a permission, so you can skip any page. Esc goes back a page, and closing the window ends the tour.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/onboarding-permissions-dark.png"><img src="screens/onboarding-permissions-light.png" alt="Onboarding, permissions page" width="420"></picture></p>

| Page | What it shows |
|---|---|
| **Welcome** | What the app does. |
| **Private by design** | The vault's live status: whether the key is bound to the Secure Enclave, the encryption algorithm and the key. Nothing to set here. |
| **Two quick permissions** | Buttons for the two macOS permissions (below). Each row turns into "Allowed" by itself once you grant it. "Skip for Now" moves on. |
| **Ready when you are** | Your two shortcuts and the "Open at login" switch. "Start Using Paste Engine" finishes. |

You can watch the tour again from **Settings › About › Welcome tour › Show Tour**.

### The two permissions

Only you can grant these, in System Settings. Paste Engine works without them, but with less.

| Permission | What it's for | Without it |
|---|---|---|
| **Accessibility** (System Settings › Privacy & Security › Accessibility) | Lets Paste Engine press ⌘V for you, so a picked item lands right where you were typing. | Items are copied and you press ⌘V yourself. The HUD says "Copied — allow Accessibility to paste automatically". |
| **Paste from Other Apps** (System Settings › Privacy & Security › Paste from Other Apps) | macOS 26 asks before an app reads what you copied in another app. Choose **Always Allow**. | History can't be recorded. The Quick Panel shows "Clipboard Access Blocked" and the dashboard lists it under Needs Attention. |

---

## 2. Where to find Paste Engine

You work with Paste Engine in three places:

| Surface | Open it with | Use it for |
|---|---|---|
| **Quick Panel** | **⇧⌘V** (clipboard) or **⌃⌘P** (prompts) | Finding something and pasting it, without leaving the keyboard. |
| **Dashboard** | Click the menu bar icon | A glance at today's copies, recent clips, favorite prompts and anything that needs attention. |
| **Library** | ⌘O in the panel or dashboard, "Open Library…" in the icon's menu, or open the app from Spotlight / Finder | Browsing and organizing: renaming, bulk delete, collections, editing prompts. |

Paste Engine only shows in the Dock and ⌘-Tab while one of its windows (Library, Settings, welcome tour) is open.

---

## 3. The Quick Panel

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/panel-clipboard-dark.png"><img src="screens/panel-clipboard-light.png" alt="Quick Panel on the Clipboard tab" width="720"></picture></p>

The Quick Panel is a floating glass window that opens over whatever app you are in. It has a search field, the **Clipboard | Prompts** tabs, a row of filter chips, a list on the left, a preview on the right, and a footer showing the keys you can press right now.

- Pressing a panel's own shortcut again closes it; the other shortcut switches tab.
- Clicking outside the panel, ⎋ (with an empty search) or ⌘W closes it.
- By default it starts fresh each time: empty search, Clipboard tab. Turn off **Settings › General › Reset panel when opened** to keep where you were.
- You can start typing straight away. Keys you type while the list has focus go into the search.

### Searching and filtering

**Clipboard search** is not case-sensitive, and every word you type must match. It looks at:

- the clip's title and text;
- text recognized inside images;
- the name of the app it was copied from;
- its type (for example "link" or "image");
- file paths.

Clips whose title starts with your search come first, then other title matches, then the rest. Hidden secrets are only found by their kind, "hidden", a title you gave them, or the app name, never by their content.

**Clipboard filters** (←/→ step through them while the search is empty):

| Chip | Shows |
|---|---|
| All | Everything. Pinned clips come first in their own section. |
| Pinned | Pinned clips. |
| Text | Plain and formatted text, numbers, phone numbers, email addresses. |
| Links | Links and email addresses. |
| Images | Images and screenshots. |
| Files | Files copied in Finder, and text that is a file path. |
| Code | Code and JSON. |
| Hidden | Detected secrets. Only appears while you have some. |

**Prompt search** looks at titles, text, notes, tags and collection names. A leading `#` is ignored, so `#code` finds the tag "code".

**Prompt filters:** All, Favorites, Recent, then your collections. Collections that don't fit move into a **More ▾** menu. To find prompts by tag, search for `#tag`. To browse a tag, use the Library sidebar.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/panel-search-dark.png"><img src="screens/panel-search-light.png" alt="Quick Panel search" width="720"></picture></p>

### Pasting

Select a clip with ↑/↓ (or click it) and press **↩**. Paste Engine puts it on the clipboard, brings back the app you were in, and presses ⌘V for you. Double-clicking a row does the same.

| Key | Effect |
|---|---|
| **↩** | Paste. |
| **⇧↩** | Paste the other way (see table below). |
| **⌘↩** | Copy only, don't paste. |
| **⌘1 – ⌘9** | Paste the 1st–9th row directly. The row's number is shown on its right. |

**⇧↩ "the other way"** depends on the clip. The footer shows the alternative when there is one:

| Clip | ↩ pastes | ⇧↩ pastes | Footer hint |
|---|---|---|---|
| Formatted text (fonts, colors, links) | With formatting | As plain text | "Plain Text" |
| …with **Paste as plain text by default** on | As plain text | With formatting | "With Formatting" |
| Files | The files | Their paths, one per line | "As Paths" |
| Image with recognized text | The image | The recognized text | "Image Text" |

Plain text, links without formatting and images without text have no alternative.

**Where it pastes.** The panel remembers the app that was in front when you opened it. If you opened the panel over Paste Engine's own windows, there is no other app to paste into, so "Paste" turns into "Copy". The footer says "Paste in Safari" (or whichever app) when it will paste.

**Files that no longer exist** are skipped. The HUD says so, for example "Pasted 2 of 3 files — 1 missing".

### Clip preview

The preview pane shows the whole clip, a row of badges (type, Hidden, Pinned, Formatted, Text recognized, Looks like a prompt), and buttons for Pin, Save as Prompt, Copy and Delete. Double-click the title to rename the clip.

| Type | What you see |
|---|---|
| Text | The text, with your search words highlighted. Long text shows "Showing the first N of M characters". Email addresses get a **New Email** button and phone numbers a **Call** button. |
| Code / JSON | Monospaced, scrolls sideways instead of wrapping. |
| Link | Host and path, the full URL, **Open** and **Copy Link**. |
| Color | A swatch, HEX / RGB / HSL values with copy buttons, and white/black text samples graded for contrast (AAA, AA, AA Large, Low). |
| Image | The full image, plus a "Recognized Text" section with **Copy Text**. |
| Files | Icon, name and folder of each file, how many are missing, and **Reveal in Finder**. |
| Secret | 28 dots. Hover or press **Reveal** to see the text. It also tells you what it detected ("Looks like an API key") and when it will be deleted. |

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/panel-clipboard-secret-dark.png"><img src="screens/panel-clipboard-secret-light.png" alt="A hidden secret in the Quick Panel" width="720"></picture></p>

Below the content is a line with the source app, time, size (characters/words/lines, image size, or file count) and how often you've copied and pasted it.

### Organizing clips from the panel

| Key | Action |
|---|---|
| **⌘P** | Pin / unpin. Pinned clips never expire and don't count toward the history limit. |
| **⌘E** | Rename. ↩ saves, ⎋ cancels. Leave it empty to go back to the automatic title. |
| **⌘S** | Save the clip as a prompt (text, code and JSON; not secrets). |
| **⌘⌫** | Delete. A pinned clip needs a second ⌘⌫ within 2 seconds. |
| **⌘Z** | Undo the last delete. Works for 8 seconds, with an empty search. |
| **⌘O** | Open the clip in the Library. |

Right-click a row for the same actions plus **Copy Text from Image** and **Don't Record from <App>**, which adds the app to your excluded apps. Clips you already have from that app stay.

### The Prompts tab

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/panel-prompts-dark.png"><img src="screens/panel-prompts-light.png" alt="Quick Panel on the Prompts tab" width="720"></picture></p>

Press **⇥** to switch to Prompts (or open it directly with **⌃⌘P**). Without a search, favorites come first, then the prompts you use most and most recently.

Each row shows the prompt's collection, a star for favorites and a `{}` badge with the number of variables. The preview shows the template with variables highlighted, its tags, and how often it was used.

| Key | Action |
|---|---|
| **↩** | Paste the prompt. If it has variables, the fill form opens first. |
| **⌘↩** | Copy the prompt (fill form first if needed). |
| **⌥↩** | Open in your AI app (see below). |
| **⌘1 – ⌘9** | Same as ↩ on that row. |
| **⌘P** | Add to / remove from Favorites. |
| **⌘E** | Edit the prompt in the Library. |
| **⌘S** | Save the first suggestion (see [Prompt suggestions](#7-prompt-suggestions)). |

When you have suggestions, up to two appear at the top of the list (only with no search and the All chip), each with **Save** and **Dismiss**.

### The fill form

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/panel-prompt-fill-dark.png"><img src="screens/panel-prompt-fill-light.png" alt="Filling in a prompt's variables" width="720"></picture></p>

A prompt with variables opens a form in the right pane, titled "Fill in the blanks":

- One field per variable, in the order they appear. Choice variables show as chips (←/→ to choose). Long-text fields (anything named like text, content, code, notes, email, message, draft, transcript) are multi-line.
- A **Filled in automatically** section shows built-in values such as the clipboard and today's date.
- A live **Preview** of the finished prompt.
- A field you leave empty uses its default, or its first option.

| Key | In the form |
|---|---|
| **↩** | Next field. On the last field, run the action. |
| **⇥ / ⇧⇥** | Next / previous field. |
| **⇧↩** | New line in a multi-line field; run the action elsewhere. |
| **⌘↩** | Copy. |
| **⌥↩** | Open in your AI app. |
| **⎋** | Back to the list. |

The highlighted button is the action you started with. The others stay available. Copy keeps the form open; Paste and Open in AI close the panel.

### Open in AI

**⌥↩** copies the finished prompt and opens your AI app: **Claude** (default), **ChatGPT**, **Perplexity** or **Gemini**. Choose the default in **Settings › General › Open prompts in** or **Settings › Prompts › Default AI app**. The ▾ next to the "Open in" button lists all four.

- If the Mac app is installed (Claude, ChatGPT, Perplexity), Paste Engine opens it and pastes the prompt once its window is ready. This needs Accessibility and auto-paste.
- Otherwise it opens the website with the prompt on the clipboard, and the HUD says "Prompt copied — press ⌘V in …". Gemini always uses the website.

---

## 4. The menu bar icon and dashboard

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/dashboard-dark.png"><img src="screens/dashboard-light.png" alt="The menu bar dashboard" width="380"></picture></p>

### The icon

The icon shows the app's state:

| Icon | Meaning |
|---|---|
| Sparkle | Recording. A short glint plays whenever a copy is saved (held still with Reduce Motion). |
| Pause bars | Recording is paused. |
| Padlock | The vault is locked. New copies are still saved, sealed. |
| ! | The vault couldn't be opened. |

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/menubar-icon-dark.png"><img src="screens/menubar-icon-light.png" alt="Menu bar icon states" width="480"></picture></p>

- **Click** opens the dashboard (as soon as you press).
- **Right-click** or **⌃-click** opens a short menu: Open Dashboard, Clipboard History, Prompts, Open Library…, Pause / Resume Recording, Lock Now (only with Touch ID lock on), Settings…, Quit Paste Engine.
- **⌘-drag** moves the icon, like any menu bar icon. ⌘-dragging it out of the menu bar switches it off (same as **Settings › General › Show menu bar icon**).

### The dashboard

From top to bottom:

| Section | What it shows |
|---|---|
| Header | How your key is protected ("Secure Enclave · this Mac only"), a status pill (opens Settings), a Lock button (with Touch ID lock on) and a Settings gear. |
| Search | Searches clips (up to 5 results) and prompts (up to 3) at once. |
| **Today** / **Last 7 Days** | How many clips you copied today and when, and a bar per day for the past week with a daily average. |
| **Needs Attention** | Only when something is wrong, each with a one-click fix: clipboard access blocked, recording paused, vault locked, Accessibility off, a shortcut taken by another app, Secure Enclave not active yet. |
| **Recent** | Your last 30 clips in a scrolling list (5 rows tall, 3 while something needs attention). Hover a row for Copy and Pin. **Show All** opens the Library. |
| Suggestion banner | "N copied prompts can be saved", when you have suggestions. |
| **Favorite Prompts** | Four favorites (or your top prompts if you have no favorites). **All Prompts** opens the Library. |
| Footer | Quick actions (Clipboard, Prompts, Library, Pause/Resume), the vault's size, hidden and auto-deleted secrets, and Quit. |

Picking works like in the Quick Panel: click or **↩** pastes into the app you were in (copies, if you opened the dashboard over Paste Engine's own windows), **⌘↩** copies. A prompt with variables opens the Quick Panel's fill form. **↑/↓** walk through search results, or without a search through recent clips and then favorite prompts. **⎋** clears the search, then closes. On a locked vault, **↩** unlocks.

Clicking elsewhere, switching apps or Spaces, or clicking the icon again closes the dashboard.

### When the icon disappears

A full menu bar hides icons that don't fit; on a MacBook they vanish behind the camera notch. Paste Engine checks regularly whether its icon is really visible. The first time it finds it hidden, it moves itself right next to the system icons. If it is hidden again after that, it shows a message once ("Menu bar is full — Paste Engine's icon is hidden…") and a **Move Next to Clock** button appears in **Settings › General**.

The keyboard shortcuts always work. With the icon switched off, opening Paste Engine from Spotlight or Finder opens the Library.

---

## 5. The Library

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/library-history-dark.png"><img src="screens/library-history-light.png" alt="The Library window" width="760"></picture></p>

The Library is a normal window with a sidebar, a list and a detail pane. It remembers its size and position. If the vault is locked when you open it, it asks for Touch ID straight away.

### Sidebar

| Section | Items |
|---|---|
| **Clipboard** | History (all clips), Pinned, Text, Links, Images, Files, Code, and Hidden (when you have secrets). |
| **Prompts** | All Prompts, Favorites, Recent, and **Suggested** with a purple count when there are new suggestions. |
| **Collections** | Your prompt collections with their icon, color and prompt count. |
| **Tags** | Your 8 most-used tags. |
| **Copied From** | The 5 apps you copy from most (shown once you've copied from at least 2). Right-click one to stop recording from it. |
| Footer | "Encrypted · Secure Enclave" and the vault size. Click it to open Privacy & Security settings. |

The toolbar has **New Prompt** (⌘N), **Import & Export**, **Lock Vault** (with Touch ID lock on) and **Settings**. ⌘F focuses the search field. The search applies to the section you're in and clears when you switch sections.

### Clips

The list shows clips newest first (by when you last copied or pasted them).

| Action | How |
|---|---|
| Copy | Double-click, ↩, or ⌘↩ in the detail pane. |
| Select several | ⌘-click, ⇧-click, ⌘A. |
| Delete | ⌫. It only asks first when deleting more than 5 clips or a pinned one. ⌘Z restores them for a few seconds. |
| Quick Look / full-size image | Space or ⌘Y. Quick Look follows the selection like in Finder. |
| Drag into another app | Drag rows out. Formatting, links, files and images come along. Secrets can't be dragged. |
| Rename | Double-click the title in the detail pane, or right-click › Rename…. An empty title goes back to the automatic one. |

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/library-multi-select-dark.png"><img src="screens/library-multi-select-light.png" alt="Several clips selected" width="760"></picture></p>

Right-click a clip for: Copy, Copy as Plain Text, Pin/Unpin, Rename…, Save as Prompt, Copy Text from Image, Quick Look / View Full Size, Reveal in Finder, Don't Record from <App>, Delete. With several clips selected: Pin / Unpin N Clips and Delete N Clips.

The **detail pane** shows the full content (the same per-type views as the Quick Panel, larger), an action bar, and two cards:

- **Content:** source app, type, and size details (characters, words, lines; image size and whether text was recognized; number of files).
- **Activity:** first copied, last used, copied N×, pasted N×, and when it will be deleted ("Expires: Never (pinned)").

**Images** open in a full-size viewer (double-click, the corner button, or ⌘Y): pinch or ⌘+ / ⌘− to zoom, ⌘0 for actual size, ⌘9 to fit, Esc to close.

### Suggestions

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/library-suggestions-dark.png"><img src="screens/library-suggestions-light.png" alt="Suggested prompts in the Library" width="760"></picture></p>

**Prompts › Suggested** collects copied text that reads like an AI prompt. Each row shows the title it would get. **Save** turns it into a prompt; **Dismiss** hides it. Select several to save or dismiss them together. See [Prompt suggestions](#7-prompt-suggestions).

### Prompts

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/library-prompts-dark.png"><img src="screens/library-prompts-light.png" alt="Editing a prompt in the Library" width="760"></picture></p>

The prompt list is sorted like the Quick Panel: favorites, then the ones you use most and most recently. Right-click a prompt for **Use in Panel**, **Copy**, **Open in ▸**, **Duplicate**, **Add to Favorites**, **Move to ▸** and **Delete…**. Deleting a prompt can't be undone.

The **editor** has:

| Part | What it does |
|---|---|
| Top bar | Collection picker, favorite star, **Copy**, **Open in <AI>** (▾ for the others), **Use** (⌘↩, opens the Quick Panel to fill in and paste), and a … menu with Duplicate and Delete. |
| Title | ↩ jumps to the body. |
| Tags | Type and press ↩ or comma. Tags are lower-cased and a leading `#` is dropped. Matching tags you already use are suggested; ⇥ adds the first. Delete in the empty field removes the last tag. |
| Body | **Edit** and **Preview** tabs. Preview highlights the variables. |
| Variables | Updates as you type: one chip per variable with its default or choices. Built-ins are marked "auto". |
| Notes | When to use the prompt, what works best. |
| Stats | Used N×, last used, created, edited. |

There is no Save button. Changes are saved about half a second after you stop typing, and immediately when you close the window, lock or quit.

### Collections and tags

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/library-collection-style-dark.png"><img src="screens/library-collection-style-light.png" alt="Choosing a collection's icon and color" width="760"></picture></p>

- **New collection:** the + next to Collections. Type a name and press ↩.
- **Rename, icon and color, delete:** right-click the collection. There are 11 colors and 24 icons. Deleting a collection keeps its prompts; they become uncategorized.
- **Move prompts:** drag them onto a collection in the sidebar, or right-click › Move to.
- **Reorder:** drag collections in the sidebar.
- **New prompt in place:** ⌘N while a collection or tag is selected puts the new prompt there.

A new install comes with five collections (Writing, Coding, Marketing, Productivity, Analysis) and twelve starter prompts such as *Polish My Writing*, *Summarize into Key Points* and *Review This Code*.

---

## 6. Writing prompts with variables

Variables are written in double curly braces. When you use the prompt, Paste Engine asks for each one in the fill form.

```
Rewrite {{clipboard}} for {{audience:busy executives}} in a {{tone|friendly|formal}} tone.
```

| Syntax | Meaning | In the form |
|---|---|---|
| `{{name}}` | Ask for a value. | Empty text field. |
| `{{name:default}}` | Ask, pre-filled with a default. | Text field with the default. |
| `{{name\|A\|B\|C}}` | Choose one of the options. The first is the default. | Chips; ←/→ to choose. |

### Built-in variables

These fill themselves in. You don't see a field for them.

| Variable | Also accepted | Inserts |
|---|---|---|
| `{{clipboard}}` | `clip`, `pasteboard`, `zwischenablage` | The text currently on your clipboard. |
| `{{date}}` | `today`, `datum`, `heute` | Today's date in your Mac's format, e.g. "December 3, 2026". |
| `{{time}}` | `uhrzeit`, `zeit` | The current time, short format. |
| `{{datetime}}` | `now`, `timestamp`, `date and time`, `jetzt`, `zeitstempel`, … | Date and time. |
| `{{weekday}}` | `day of week`, `wochentag` | The day's name, e.g. "Thursday". |
| `{{app}}` | `current app`, `frontmost app`, `anwendung` | The name of the app you're pasting into. |

`{{clipboard}}` never inserts a secret, a password-manager copy or anything Paste Engine skipped for privacy. The form shows "Holds a secret — not inserted" and the variable's default is used instead.

### Rules worth knowing

- **Names** may contain letters (umlauts too), digits, spaces, `_` and `-`, up to 64 characters. Case and extra spaces don't matter: `{{Topic}}` and `{{ topic }}` are the same variable.
- **The same variable used twice** gets one field, and the value goes into every place.
- **Field labels** are tidied up for you: `target_audience` and `targetAudience` both show as "Target audience".
- **Empty fields** use the default or the first option. With neither, the variable is simply removed; braces never end up in the pasted text.
- **Anything that isn't a valid variable stays as written**, for example `{{a.b}}` or `{{#each}}`. There is no escape character.
- **Values aren't re-read**: if your clipboard contains `{{x}}`, it is pasted literally.
- A default or option may contain `:` or `|` after the first one: `{{x:a|b}}` has the default "a|b".

---

## 7. Prompt suggestions

When you copy text that reads like an instruction to an AI, Paste Engine offers to save it as a prompt. Detection runs entirely on your Mac. Turn it off in **Settings › Prompts › Suggest prompts from copied text**.

### What counts as a prompt

Paste Engine scores copied text between 0 and 1 and suggests it at 0.6 or above. Text is only scored when:

- it is between 40 and 12,000 characters;
- it is plain or formatted text (or code that mostly reads as prose);
- it isn't a secret and wasn't copied from Paste Engine itself.

Things that raise the score: an opening like "You are an expert…", "Act as…", "Write a…", "Your task…" (German works too: "Du bist…", "Agiere als…"); section labels like Context:, Task:, Rules:; requirement bullets; placeholders like `{{topic}}`, `[TOPIC]` or `[insert text]`; and copying it from ChatGPT, Claude, Perplexity or a browser.

Things that lower it: code, greetings and sign-offs, text that reads like an AI's reply or a chat transcript, step-by-step how-tos, mostly links or numbers, and questions only. Without at least one strong sign (a role/instruction opener, placeholders, or prompt section labels) text is never suggested.

Text that is already in your library isn't suggested again.

### Where suggestions show up

- **Quick Panel, Prompts tab:** up to two at the top of the list.
- **Library › Prompts › Suggested:** all of them.
- **Dashboard:** a banner with the count.
- **Library clip detail:** a "Looks like an AI prompt" banner on the clip itself.

### What Save fills in

- **Title** (up to 48 characters): a `#` heading if there is one; else the role or task ("Expert SEO Copywriter", "Summarize Meeting Notes"); else the first words.
- **Variables:** placeholders become variables. `[TOPIC]` → `{{topic}}`, `[Insert text here]` → `{{text}}`, `<your topic>` → `{{topic}}`. `[TODAY]` and `[CLIPBOARD]` become the built-ins.
- **Tags:** up to three, from topics such as code, email, seo, marketing, translation, summary, research, writing.
- **Collection:** one of the five starter collections, if it fits one and it still exists.

---

## 8. Import, export and backups

### Export and import (JSON)

Use **Import & Export** in the Library toolbar or **Settings › Prompts › Import… / Export…**. The vault must be unlocked.

- **Export** saves all prompts and collections to `Paste Engine Prompts.json`. This file is **not encrypted**. Store it carefully.
- **Import** reads Paste Engine's own export, or a plain JSON array of prompts from another tool. Common field names are understood: `title`/`name`, `body`/`content`/`prompt`/`text`/`template`, `tags` (list or comma-separated), `collection`/`folder`/`category`, `favorite`/`starred`, `notes`/`description`.
- **Nothing is duplicated.** A prompt whose text you already have is merged into the existing one (tags combined, favorite kept, larger use count kept). Collections with the same name are merged.

### Encrypted backups

**Settings › Prompts › Automatic Backups › Back up prompts weekly** keeps encrypted copies of your prompt library. They contain prompts and collections only, never clipboard history.

1. **Turning it on** shows your **recovery key** once. It looks like `7K3QF-0M9ZD-…` (11 groups of 5 characters). Copy or print it and tick "I saved my recovery key somewhere safe." Paste Engine keeps no copy: it can write backups but can't read them.
2. **Backups** are written to `~/Library/Application Support/PasteEngine/Backups/` at most once a week, and only if something changed. They are named `Paste Engine Prompts <date>.pebackup`. The newest 4 are kept, and the folder is included in Time Machine.
3. **Restore** (also on a new Mac): **Settings › Prompts › Restore…**, or pick a `.pebackup` file in Import. Enter the recovery key. Typing is forgiving: case, spaces and dashes don't matter, and O/0 or I/L/1 mix-ups are corrected. A mistyped key is reported as "That isn't a valid recovery key". Restored prompts are merged without duplicates.

Turning backups off keeps existing files. Turning them on again creates a **new** recovery key; older backups still need the old one.

> Your clipboard history can't be moved to another Mac. It is bound to this Mac's Secure Enclave on purpose. To take your prompts along, use an export or a backup.

---

## 9. What gets recorded

Paste Engine checks the clipboard about three times a second. It never records what was already on the clipboard when it starts or resumes.

### What is saved

| Kind | How it's recognized | Notes |
|---|---|---|
| Text | Anything else | Up to 2 MB. Whitespace-only text is skipped. |
| Formatted text | Text that came with RTF or HTML | Formatting kept for pasting, up to 8 MB (beyond that only the plain text is kept). Can be turned off. |
| Link | One `http`, `https`, `ftp` or `www.` address | |
| Email | One email address (`mailto:` allowed) | |
| Phone | 7–15 digits that read as a phone number | |
| Color | `#RGB`, `#RRGGBB`, `#RRGGBBAA`, `rgb()`, `rgba()`, `hsl()`, `hsla()` | Shows a swatch. |
| Number | Numbers in English, German or Swiss style, currency, %, scientific | |
| Path | Starts with `/`, `~/`, `file://` or `C:\` | |
| JSON | A valid JSON object or array | |
| Code | Text with several typical code signals | |
| Image | PNG, JPEG, HEIC, GIF, WebP, TIFF… | Up to 25 MB. Text inside is recognized (OCR, on your Mac, any language). |
| Files | Files copied in Finder | Paste Engine stores the file references, not the files. |

Copying something you already have moves it to the top instead of saving it twice, and counts the copy.

### What is never saved

- Copies made in an **excluded app**. By default these are the common password managers: Keychain Access, Passwords, 1Password, Bitwarden, KeePassXC, LastPass, Dashlane, Enpass, NordPass and Proton Pass. Manage the list in **Settings › Privacy & Security › Excluded Apps**.
- Copies that an app marks as **private** (concealed). This is how password managers flag passwords. Can be changed with **Ignore copies from password managers**.
- Copies that an app marks as **temporary** or **auto-generated**.
- Anything while **recording is paused** (icon menu, dashboard, or Settings › Clipboard). Pausing isn't remembered: a relaunch resumes recording.
- Secrets, if you choose **Don't save** (see below).
- Types you switch off in **Settings › Clipboard** (images, files, formatted text).

### How long clips are kept

- **Keep history for:** 1 day, 1 week, 1 month (default), 3 months, 1 year, or forever. Counted from when you last copied or pasted the clip.
- **Maximum clips:** 100, 250, 500 (default), 1,000 or 5,000. The least recently used go first.
- **Pinned clips** are exempt from both limits.
- Cleanup runs automatically every few seconds, also while the vault is locked.

---

## 10. Secrets

Paste Engine recognizes API keys and tokens, private keys (also inside service-account JSON), card numbers, IBANs, one-time codes, labelled passwords (`Password: …`, `DB_PASSWORD=…`) and password-like strings. It also checks long texts such as a copied `.env` file, and the text recognized in screenshots.

**Settings › Privacy & Security › When a secret is copied:**

| Option | What happens |
|---|---|
| **Save hidden, auto-delete** (default) | Saved, masked everywhere, and deleted after 10 minutes (choose 1 minute to 1 hour). |
| **Save hidden** | Masked, but kept like any other clip. |
| **Don't save** | Never written to the vault. Switching to it asks whether to delete the secrets you already have. |

How secrets are treated:

- **Masked** as dots in the panel, dashboard and Library. Hover or press Reveal to see them.
- **Not searchable** by content, only by type, title or app.
- **Deleted on time even when pinned**, and even while the vault is locked.
- **Wiped from the system clipboard** 1 minute after you paste or copy one (choose never, 30 s, 1 or 2 minutes), unless you've copied something else since. A pending wipe happens right away when the Mac sleeps, the screen locks or you quit.
- **Kept off Universal Clipboard**, and marked private so other clipboard managers skip them.
- **Never inserted** by `{{clipboard}}`.
- **Can't be dragged** out of the Library or saved as a prompt.

---

## 11. Locking the vault

Every clip, image and prompt is encrypted separately, and the key is bound to your Mac's Secure Enclave. Copying the files elsewhere, or reading them from a backup, gets nobody anything. [SECURITY.md](SECURITY.md) explains the design in detail.

By default the vault opens by itself when you log in (on this Mac only). For more protection, turn on **Settings › Privacy & Security › Require Touch ID to open history**:

- Opening your history then needs Touch ID or your login password. The Secure Enclave enforces this, not just the app.
- **Auto-lock after idle:** Never, 5, 15 (default), 30 minutes or 1 hour. "Idle" means you haven't used the Mac at all.
- **Lock when Mac sleeps** (on by default): also locks when the screen locks or you switch users.
- **Lock now:** icon menu › Lock Now, the lock in the dashboard header, or Lock Vault in the Library.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/library-lock-dark.png"><img src="screens/library-lock-light.png" alt="The Library while the vault is locked" width="760"></picture></p>

**While locked:**

- The key is wiped from memory, along with everything decrypted. Not even Paste Engine can read your history.
- **New copies are still saved, sealed**, and appear when you unlock.
- Secrets still expire on time.
- The panel, dashboard and Library show an unlock button. ↩ unlocks.

### Vault maintenance (Settings › Privacy & Security)

| Action | What it does |
|---|---|
| **Rotate Keys…** | Creates a new key, re-encrypts every clip and prompt, then retires the old key. If anything goes wrong, the old key stays in charge. Recording continues meanwhile. |
| **Erase Vault…** | Deletes the key first, which makes every clip and prompt unreadable instantly, then removes the files. Can't be undone. You must tick "I understand this can't be undone." It offers **Export Prompts First…**. Settings are kept, and a fresh vault with the starter prompts is created. |
| **Remove…** | Only shown when some items couldn't be decrypted. Removes them. |

---

## 12. Settings reference

Open Settings with **⌘,** from the panel, dashboard or Library, or from the icon's menu. ↑/↓ move between tabs.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/settings-general-dark.png"><img src="screens/settings-general-light.png" alt="Settings, General" width="640"></picture></p>

### General

| Setting | Default | What it does |
|---|---|---|
| Open at login | On | Starts quietly in the menu bar. Shows macOS's real state; may say "Needs approval in System Settings" or "Move Paste Engine to Applications to enable." |
| Show menu bar icon | On | Off: no icon. Use the shortcuts, or open the app from Spotlight to get the Library. |
| Move Next to Clock | — | Only shown when a full menu bar hides the icon. |
| Paste directly into the active app | On | Presses ⌘V for you. Needs Accessibility. |
| Paste as plain text by default | Off | ↩ drops fonts, colors and links; ⇧↩ keeps them. Images and files still paste as themselves. |
| Accessibility / Paste from other apps | — | Live permission status, with buttons to open System Settings. |
| Reset panel when opened | On | Clears the search and starts on Clipboard each time. |
| Play sounds | Off | A soft pop when something is pasted. |
| Open prompts in | Claude | Claude, ChatGPT, Perplexity or Gemini. |

### Shortcuts

| Setting | Default |
|---|---|
| Clipboard history | ⇧⌘V |
| Prompts | ⌃⌘P |

Click a shortcut and type a new one; Esc cancels. Both work in every app, even in full screen, and don't need Accessibility. A shortcut needs a key plus ⌘, ⌥ or ⌃ (F-keys may stand alone). Shortcuts macOS already uses, and the other Paste Engine shortcut, are refused. If another app already holds it, the row warns "Another app already uses this shortcut". ↺ resets to the default. Below the recorders is a reference of all Quick Panel keys.

### Clipboard

| Setting | Default | Options |
|---|---|---|
| Keep history for | 1 Month | 1 Day, 1 Week, 1 Month, 3 Months, 1 Year, Forever |
| Maximum clips | 500 | 100, 250, 500, 1,000, 5,000 |
| Images | On | Up to 25 MB each. |
| Recognize text in images | On | On-device OCR. Needs Images. |
| Files | On | |
| Rich text | On | Keeps RTF and web formatting. |
| Pause recording | Off | Not remembered across relaunches. |

**Storage** shows the vault size and counts, plus:

- **Clear…** deletes all unpinned clips (asks first).
- **Clear All…** deletes every clip, including pinned ones. Prompts are not affected. Can't be undone.

### Privacy & Security

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="screens/settings-privacy-dark.png"><img src="screens/settings-privacy-light.png" alt="Settings, Privacy & Security" width="640"></picture></p>

The top shows the vault's status: encryption, key protection, whether it is hardware-bound, the key fingerprint and creation date. "How your data is protected" expands into a plain-language explanation.

| Setting | Default | Options |
|---|---|---|
| Require Touch ID to open history | Off | Asks for Touch ID to switch. |
| Auto-lock after idle | 15 minutes | Never, 5, 15, 30 minutes, 1 hour (only with Touch ID on) |
| Lock when Mac sleeps | On | Only with Touch ID on |
| When a secret is copied | Save hidden, auto-delete | Don't save · Save hidden, auto-delete · Save hidden |
| Delete secrets after | 10 minutes | 1, 5, 10, 30 minutes, 1 hour |
| Clear clipboard after pasting a secret | 1 minute | Never, 30 seconds, 1 minute, 2 minutes |
| Ignore copies from password managers | On | Off: their private copies are saved hidden, like other secrets. |
| Excluded Apps | 13 password managers | **Add App…**, **Add Running App**, ⊖ to remove, **Restore Defaults**. |

Plus **Lock Now**, **Rotate Keys…** and **Erase Vault…** (see [Locking the vault](#11-locking-the-vault)).

### Prompts

| Setting | Default | What it does |
|---|---|---|
| Suggest prompts from copied text | On | See [Prompt suggestions](#7-prompt-suggestions). |
| Default AI app | Claude | Where ⌥↩ sends a prompt. Same setting as General › Open prompts in. |
| Back up prompts weekly | Off | See [Encrypted backups](#encrypted-backups). |

Also: prompt / collection / favorite counts, **Import…**, **Export…**, **Open Library**, **Restore…** and **Show in Finder** for the backups folder.

### About

The version, where the encrypted vault lives (`~/Library/Application Support/PasteEngine/Vault`, with **Show in Finder**), and **Show Tour**.

---

## 13. Troubleshooting

**The menu bar icon is gone.**
The menu bar is probably full (on a MacBook, icons hide behind the notch). Press ⇧⌘V, open **Settings › General** and click **Move Next to Clock**, or ⌘-drag other icons out of the way. If you switched the icon off, open Paste Engine from Spotlight to get the Library and Settings.

**Items are copied but not pasted.**
Grant **Accessibility** (Settings › General shows its status) and check that **Paste directly into the active app** is on. If you opened the panel over Paste Engine's own windows, it only copies, because there is no other app to paste into.

**Nothing is being recorded.**
Check, in this order:
1. **Paste from Other Apps** must be "Always allowed" (Settings › General).
2. Recording isn't paused (the icon shows pause bars).
3. The app you copy from isn't in **Excluded Apps**.
4. A password manager may have marked the copy as private. That's on purpose.

**My shortcut does nothing.**
Another app may be using it. Settings › Shortcuts and the dashboard's Needs Attention show "taken by another app". Pick a different shortcut.

**"The vault couldn't be opened."**
Click **Try Again**. Paste Engine also retries by itself after the Mac wakes or the screen unlocks; the Secure Enclave can't be used while the screen is locked. Recording continues, sealed, in the meantime. Your encrypted files are untouched.

**`{{clipboard}}` came out empty.**
The clipboard held a secret or a password-manager copy. Paste Engine leaves those out on purpose and uses the variable's default instead.

**A clip disappeared.**
It may have reached the age or count limit (Settings › Clipboard), or it was a secret that auto-deleted. Pin clips you want to keep.

**I'm moving to a new Mac.**
Clipboard history stays on the old Mac. That's by design. Move your prompts with an export, or a backup and its recovery key.

---

## 14. Keyboard shortcuts

### Anywhere

| Keys | Action |
|---|---|
| ⇧⌘V | Quick Panel, Clipboard tab |
| ⌃⌘P | Quick Panel, Prompts tab |

### Quick Panel

| Keys | Action |
|---|---|
| ↑ ↓ · ⌃P ⌃N | Previous / next row |
| ⌘↑ ⌘↓ · Home End | First / last row |
| Page Up / Page Down | Move 8 rows |
| ← → | Previous / next filter (empty search only) |
| ⇥ · ⇧⇥ | Switch Clipboard ↔ Prompts |
| ⌘F | Focus the search |
| ↩ | Paste (prompts: fill in first, if needed) |
| ⇧↩ | Paste the other way (plain ↔ formatted, file paths, image text) |
| ⌘↩ | Copy only |
| ⌥↩ | Open prompt in your AI app |
| ⌘1 – ⌘9 | Paste the Nth row |
| ⌘P | Pin clip / favorite prompt |
| ⌘E | Rename clip / edit prompt in the Library |
| ⌘S | Save clip as prompt (Prompts tab: save first suggestion) |
| ⌘⌫ | Delete clip (pinned: press twice within 2 s) |
| ⌘Z | Undo delete (within 8 s, empty search) |
| ⌘O | Open in the Library |
| ⌘, | Settings |
| ⎋ | Clear search, then close |
| ⌘W | Close |

### Fill form

| Keys | Action |
|---|---|
| ↩ | Next field; on the last, run the action |
| ⇥ · ⇧⇥ | Next / previous field |
| ⇧↩ | New line (multi-line fields) |
| ← → | Choose an option |
| ⌘↩ · ⌥↩ | Copy · open in AI |
| ⎋ | Back to the list |

### Dashboard

| Keys | Action |
|---|---|
| ↑ ↓ | Walk search results, or recent clips then favorite prompts |
| ↩ | Paste (or unlock, when locked) |
| ⌘↩ | Copy |
| ⎋ | Clear search, then close |
| ⌘O · ⌘, · ⌘Q · ⌘W | Library · Settings · Quit · Close |

### Library

| Keys | Action |
|---|---|
| ⌘N | New prompt |
| ⌘F | Search |
| ↩ · double-click | Copy the clip |
| ⌫ | Delete |
| ⌘Z | Undo delete |
| Space · ⌘Y | Quick Look / full-size image |
| ⌘A | Select all |
| ⌘↩ | Prompt editor: use in the Quick Panel |

### Image viewer

| Keys | Action |
|---|---|
| ⌘+ · ⌘− | Zoom in / out |
| ⌘0 | Actual size |
| ⌘9 | Zoom to fit |
| Esc | Done |
