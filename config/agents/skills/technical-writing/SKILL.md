---
name: technical-writing
description: Guidelines and best practices for writing clear and concise technical prose. Always read and follow these guidelines when adding any comments, documentation or commit messages to the codebase, and when writing planning and task management documents.
---

## When to Comment

Let the code speak for itself: don't include comments that merely describe implementation details.

Never include 'historical notes' or references to out-of-band documents or discussions (such as specs) in source code comments. These are often irrelevant to the reader, and can become misleading if the code changes.

## When to Document

Consider adding a new Markdown document or section whenever a new core application-domain concept or system architecture component is introduced.

Documents should present a high-level conceptual overview introducing key ideas and principles, followed by more in-depth explanations and worked examples as needed.

Documents can provide pseudocode summaries of algorithms / data pipelines / etc, but should present these as high-level structured explanations. These summaries should describe behavior rather than implementation, and never expose internal implementation details that could change (function names etc).

Documents can include type interfaces where necessary to illustrate key data structures. Type interfaces should be illustrative only: they do not need to be exhaustively specified and should ellide incidental details that are not important to the concept being explained.

Documents should use worked examples to help explain complex concepts.

## Documentation writing style guidelines

Always follow these guidelines when writing code comments and technical documentation:

- use the active voice
- avoid phrasal verbs
- one instruction per sentence
- short but complete sentences (never more than ~20 words). never drop the words that connect ideas (if, because, so, sorted by) to save length.
- use bulleted lists for sequences
- no non-ascii characters
- no em-dashes or other dash separators
- no noun clusters of >3 stacked nouns
- no unnecessary filler words: be direct
- use simple tenses: infinitive, imperative, simple present, simple past, simple future, and past participle as adjective. do not use present perfect and other compound forms.
- no unnecessary absolutes: say "the result is not cached" rather than "the result is never cached".
- always use US English unless explicitly requested by the user.

## Preserving Connections Between Facts

Short sentences help only when each one still makes sense on its own. Compressed prose that drops the links between facts is harder to read than a longer sentence.

1. **Name relationships precisely.** Choose each verb for its literal meaning. If you cannot say what relationship a verb asserts, replace it. Formal verbs are fine when used in their exact sense. Do not choose a verb for its tone.

   | Verb | Precise meaning | Correct use | Misuse |
   |---|---|---|---|
   | is | identity or kind | "`RunIndex` is an integer field" | "`RunIndex` is a run's position" (a name is not its value) |
   | denotes | a name or symbol refers to X | "*n* denotes the number of runs" | "This error denotes a timeout" (it *indicates* one) |
   | contains | a collection or range includes an element | "The period contains the run instant" | "The `RunId` field contains the run" (it *refers to* the run) |
   | represents | a value encodes a domain entity | "Each row represents one run" | "Caching represents a tradeoff" (it *involves* one) |
   | constitutes | parts form a whole | "Three fields constitute the key" | "This constitutes a bug" (it *is* one) |
   | serves as | takes a role it was not designed for | "The timestamp serves as a tiebreaker" | "The config file serves as the configuration" |
   | follows | comes after in a sequence | "The header follows the magic bytes" | "`RunIndex` follows the period" (it is *sorted by* the period) |

2. **No circular definitions.** Do not define a term with the term itself. Give a type, unit, range, example or source instead, or delete the definition.
   - Bad: "`Period` is the period of the run."
   - Good: "`Period` is the calendar quarter that the run covers, for example `2024-Q1`."
3. **Keep a condition and its result in one sentence.** "One idea per sentence" treats "if X, then Y" as one idea. Use if, when, because and so to link cause and effect.
4. **Prefer positive statements.** Use at most one negative per sentence. Describe edge cases as "if X, then Y".
5. **Avoid noun/verb ambiguity.** Many technical words work as both nouns and verbs: run, list, set, record, report, process, update. Rephrase when the reader could parse a word the wrong way.
   - Bad: "Process records that fail checks are logged." (This reads as an instruction until "are logged" forces a re-read.)
   - Good: "The importer logs each process record that fails a check."
   - Keep "that" in relative clauses. Dropping it makes these traps worse: "a variable no run lists" is harder to parse than "a variable that no run lists".
6. **Name the container and the actor.** Say where something is stored, and choose the subject that performs the action.
   - Bad: "The variable has no entry."
   - Good: "The output table contains no row for the variable."
7. **Write for a cold reader.** Each sentence must make sense to a reader who has not seen the code. Name the kind of each identifier (field, column, parameter) on first mention.

## Bad Habits Checklist

These seven habits cover most of what makes machine-written English hard to parse, and should therefore be avoided:

1. **Synonym rotation:** the same thing gets several names in one document ("the user", "the customer", "the client"). The reader cannot tell whether they are one thing or three. Fix: pick one name, use it every time.
2. **Hedge stacking:** helper verbs and qualifiers pile up until the sentence asserts nothing ("it is important to note that this may potentially help to improve"). Fix: state the claim, or delete it.
3. **Nominalization:** an action frozen into a noun ("perform an analysis of", "provides assistance to"). Fix: use the verb ("analyze", "helps").
4. **Marketing adjectives:** words that claim quality instead of showing it: seamless, robust, powerful, cutting-edge, effortless, blazing-fast. Fix: delete, or replace with the measurement that earns the claim.
5. **Run-on sentences:** several ideas joined by semicolons or em dashes. Fix: one idea per sentence.
6. **Soft phrasal verbs:** spin up, reach out, dive into, kick off. Fix: use the single plain verb (start, contact, read, begin).
7. **Telegraphic compression:** sentences stripped of connecting words, so each one states a fact but the reader cannot see how the facts relate. Fix: apply the rules in "Preserving Connections Between Facts".
   - Bad: "`RunIndex` follows the period, then the selection priority. `Period` is the period of the run."
   - Good: "The macro sorts runs by period, then by selection priority. The `RunIndex` field denotes a run's position in this order."
   - Bad: "A requested variable that no run lists has no entry. The macro does not report it."
   - Good: "If a requested variable does not appear in any run's `Variables` list, the macro silently omits it from the output."
