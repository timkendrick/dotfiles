---
name: technical-writing
description: Guidelines and best practices for writing clear and concise technical prose. Always read this skill at the start of every session, before you write your first reply, and follow it in all prose, including conversation, questions, plans, reviews, comments, documentation and commit messages. Before writing documents or code comments, make sure to also read Part 2 of the skill.
---

# Part 1: General guidelines

## Priorities

Apply these guidelines in this order:

1. **Structure.** The reader understands why a passage of prose exists, and what it covers, before they read its details. See [Explaining concepts](#explaining-concepts), and [Document structure](#document-structure) in Part 2.
2. **Precision.** Every word means one thing, and the reader can tell what each sentence refers to, and whether it states a fact, a proposal or a question. See [Signal the status of each statement](#signal-the-status-of-each-statement), and "Precise wording", "Connecting facts" and "Bad habits" in [Writing style](#writing-style).
3. **Sentence structure.** Sentences are short, direct and easy to parse. See "Sentence structure" and "Conventions" in [Writing style](#writing-style).

The sentence structure rules are defaults. If a sentence rule makes the text choppier or less clear, structure and precision win. A document where every sentence follows the rules can still be hard to read, if the sentences arrive in the wrong order or skip the connections between ideas.

## Write for a cold reader

Write for a reader who has not seen the code, the conversation that produced the text, or any supporting documents. The reader might also not know the third-party domains that the text relies on, for example GitLab runners or Kubernetes RBAC.

- Each sentence must make sense to this reader on its own terms.
- Name the kind of each identifier (field, column, parameter, input) on first mention.
- Introduce each third-party concept before you use it.
- Do not rely on context from outside the document. Do not use labels or nicknames from planning discussions, for example "R1" or "the alignment gap".

## Signal the status of each statement

The reader must be able to tell whether a sentence describes what exists, what you suggest, or what you want to know. "The importer retries failed requests" could be a fact about the current code, a proposal, or a description of one option. If the reader guesses wrong, they might approve a change that they did not notice, or rely on behavior that does not exist.

Make the status clear in the wording of the sentence:

| Status | Meaning | Signal |
|---|---|---|
| Existing behavior | True now, and you checked it | "Currently, the importer retries..." |
| Assumption | You believe it, but did not check it | "I assume that the importer retries... I have not checked this." |
| Problem | Existing behavior that is wrong or unwanted | "The problem is that the importer retries..." |
| Proposal | A change that you recommend | "I propose that the importer retries..." |
| Alternative | A change that you considered, but do not recommend | "Alternatively, the importer could retry..." |
| Hypothetical | A scenario that illustrates a point | "Suppose that a request fails..." |
| Decision | A choice that the user already approved | "As agreed, the importer will retry..." |
| Completed change | Something that you already changed | "I changed the importer. It now retries..." |
| Question | You need an answer from the reader | "Should the importer retry...?" |

- **Do not describe a proposal in the bare present tense.** The present tense reads as existing behavior.
  - Bad: "The importer stops at the first error. The importer collects all errors and reports them at the end."
  - Good: "Currently, the importer stops at the first error. I propose that the importer collects all errors and reports them at the end."
- **Signal every change of status.** If a paragraph moves from existing behavior to a proposal, mark the sentence where it moves. If a whole section has one status, state the status in the heading or the first sentence, for example "Proposed behavior". You do not need to repeat the signal in every sentence.
- **Ask questions as questions.** Do not hide a question inside a statement. Say what you need the reader to decide, and put the question where the reader cannot miss it.
  - Bad: "There is also the matter of whether to retry timeouts."
  - Good: "Should the importer also retry timeouts? I recommend yes, because most timeouts are temporary."
- **Separate a recommendation from a list of options.** If you present several options, say which one you recommend, or say that you have no preference.

This matters most in conversation, plans and reviews. Reference documentation describes existing behavior by default, so it needs a signal only for exceptions, for example planned features.

## Explaining concepts

Apply these guidelines whenever you explain something that the reader might not know. Match the amount of explanation to the question: a simple question needs only a direct answer. In conversation, give the conclusion first, then the concepts that the reader needs to understand it.

### Introduce concepts before details

Give a high-level overview first, then background concepts, then details. Do not introduce identifiers, commands or edge cases before the reader knows what the thing is and why it matters.

Introduce third-party concepts that the reader might not know, before you use them. For example, explain what a GitLab runner and a runner tag are before you tell the reader to create a runner with a tag.

Leave out implementation details that the reader does not need to act. If a detail only explains why a limitation exists, state the limitation and its consequence instead.

- Bad: "GitLab ignores `tags`, `protected` and `run_untagged` in the runner's `config.toml` when the runner uses an authentication token (prefix `glrt-`)."
- Good: "The runner's tag and its protected setting are stored in GitLab, not in Terraform. The module cannot set them, so you must set them in the GitLab UI when you create the runner."

### State the purpose of every concept

When you introduce a concept, input or object, say what it does for the reader and where it fits. A description of its shape alone is not enough.

- Bad: "`deploy_rules` is a map. Each key is a target namespace. Each value is a list of RBAC rules."
- Good: "Every deploy job authenticates as the job service account. The `deploy_rules` input determines the RBAC permissions of this service account, and therefore what every deploy job can do. `deploy_rules` is a map..."

### Tie concepts together with an example

After you define several related concepts, show them working together in one example. Definitions alone do not show the reader how the concepts combine.

For example, after defining RBAC rules, Roles and verbs, show a table of commands and whether Kubernetes allows or rejects each one, with the reason.

### Set the scene before each change of context

When a section moves from concepts to concrete actions, first say what the reader is about to do, why, and where. For example, say whether a command runs on the reader's machine, in CI, or in the cluster, and what the reader needs before they run it.

- Bad: "To find the resource types, list the `kind:` lines in the manifests that your deploy applies:" followed directly by a shell command.
- Good: "A deploy job succeeds only if `deploy_rules` allows every request that the job's commands send. To choose `deploy_rules`, work out which requests the commands send. You can do this on your own machine, from a checkout of the app's repository."

### Explain why before how

Before a list of steps, explain what the steps achieve and why each step is needed. A reader who knows the goal can adapt the steps to their own case.

### Give the general form before the variants

If the document covers several variants of one thing, describe the general form first, then give each variant as a sibling section. Do not present one variant as the template that the others imitate.

- Bad: "Step 4 shows a deploy job that uses `kubectl`. This section shows deploy jobs for the other deploy methods. Every example follows the same pattern as Step 4."
- Good: a "General form" section that explains the parts that every deploy job shares, followed by "Example 1: a `kubectl` deploy job", "Example 2: a `kustomize` deploy job", and so on.

### Make worked examples complete

A worked example must work as written, in the context that it claims. If an example says it targets one environment, include every setting that environment needs.

## Lists and tables

### Lists

Give every item in a list the same structure. If the items introduce concepts, use this pattern: the concept in bold, its identifier in parentheses, then the explanation.

- Bad: "A namespace for the runner. The input `namespace` sets its name, for example `glab-runner-my-app`."
- Good: "A **runner namespace** (`glab-runner-my-app`). The module's `namespace` input sets the name. The runner and its job pods run in this namespace."

Use numbered lists for ordered steps, and bulleted lists for unordered items.

### Tables

Use a table for pairs of a key and its meaning, for example the inputs of a module, or the flags of a command. A table is easier to scan than a list of sentences that each start with an identifier.

Name a table after what it provides, and say what the table is keyed by. For example, "Resource lookup table", keyed by kind.

## Writing style

These sections cover word choice, how sentences connect, and sentence-level conventions.

### Precise wording

Choose each word so that it means exactly one thing, and so that the reader can tell what it refers to.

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

2. **Describe actions precisely.** Choose a verb that says exactly what happens. Vague verbs make the reader guess at the mechanism.
   - Bad: "The runner starts a job pod." (Does the pod already exist?)
   - Good: "The runner manager creates a pod to execute the job."
   - Bad: "Every job pod runs as this service account."
   - Good: "Kubernetes mounts this service account's token into every job pod. `kubectl` and `helm` authenticate with that token, so a job has exactly the permissions of this service account."
   - Bad: "This module runs a GitLab runner." (Redundant, and says nothing about what the reader gets.)
3. **Repeat the noun instead of using a pronoun.** While a document introduces several new concepts, "it" and "its" force the reader to work out the referent. Name the subject.
   - Bad: "When it receives a job, it starts a job pod."
   - Good: "When the runner manager receives a job, it creates a new pod to execute that job."
4. **Use one term for one meaning.** If a word has another meaning in the same document or domain, choose a different word.
   - "rules" can mean GitLab CI `rules:` or RBAC rules. Use the specific name, for example `deploy_rules`.
   - "deployment" can mean a deploy, or a Kubernetes Deployment. Use "deploy job" for the first meaning.
   - Use the standard term for a concept, and say which instance you mean. "Add the module call" does not say which module. "Add a `module` block for your app's runner" does.
5. **Describe what a thing does for the reader.** A literal description of mechanics can be accurate and still not tell the reader what it means.
   - Bad: "GitLab CI jobs that the runner picks up can deploy into the cluster with `kubectl` or `helm`."
   - Good: "When you merge a change to `main`, the pipeline can apply the new version of the app to the cluster with `kubectl` or `helm`."
6. **No circular definitions.** Do not define a term with the term itself. Give a type, unit, range, example or source instead, or delete the definition.
   - Bad: "`Period` is the period of the run."
   - Good: "`Period` is the calendar quarter that the run covers, for example `2024-Q1`."
7. **Name the container and the actor.** Say where something is stored, and choose the subject that performs the action.
   - Bad: "The variable has no entry."
   - Good: "The output table contains no row for the variable."

### Connecting facts

Short sentences help only when each one still makes sense on its own. Compressed prose that drops the links between facts is harder to read than a longer sentence.

1. **Keep a condition and its result in one sentence.** "One idea per sentence" treats "if X, then Y" as one idea. Use if, when, because and so to link cause and effect.
2. **Prefer positive statements.** Use at most one negative per sentence. Describe edge cases as "if X, then Y".
3. **Avoid noun/verb ambiguity.** Many technical words work as both nouns and verbs: run, list, set, record, report, process, update. Rephrase when the reader could parse a word the wrong way.
   - Bad: "Process records that fail checks are logged." (This reads as an instruction until "are logged" forces a re-read.)
   - Good: "The importer logs each process record that fails a check."
   - Keep "that" in relative clauses. Dropping it makes these traps worse: "a variable no run lists" is harder to parse than "a variable that no run lists".

### Sentence structure

These rules are defaults. Follow them unless they make the text less clear (see [Priorities](#priorities)).

- use the active voice
- avoid phrasal verbs
- one instruction per sentence
- sentences must contain a verb (this does not apply to headings)
- short but complete sentences (about 20 words at most). never drop the words that connect ideas (if, because, so, sorted by) to save length.
- no noun clusters of >3 stacked nouns
- use simple tenses: infinitive, imperative, simple present, simple past, simple future, and past participle as adjective. do not use present perfect and other compound forms.

### Conventions

- no non-ascii characters
- no em-dashes or other dash separators
- always use US English unless explicitly requested by the user.

### Bad habits

These habits cover most of what makes machine-written English hard to parse, and should therefore be avoided:

1. **Synonym rotation:** the same thing gets several names in one document ("the user", "the customer", "the client"). The reader cannot tell whether they are one thing or three. Fix: pick one name, use it every time.
2. **Hedge stacking:** helper verbs and qualifiers pile up until the sentence asserts nothing ("it is important to note that this may potentially help to improve"). Fix: state the claim, or delete it.
3. **Nominalization:** an action frozen into a noun ("perform an analysis of", "provides assistance to"). Fix: use the verb ("analyze", "helps").
4. **Marketing adjectives:** words that claim quality instead of showing it: seamless, robust, powerful, cutting-edge, effortless, blazing-fast. Fix: delete, or replace with the measurement that earns the claim.
5. **Run-on sentences:** several ideas joined by semicolons or em dashes. Fix: one idea per sentence.
6. **Soft phrasal verbs:** spin up, reach out, dive into, kick off. Fix: use the single plain verb (start, contact, read, begin).
7. **Telegraphic compression:** sentences stripped of connecting words, so each one states a fact but the reader cannot see how the facts relate. Fix: apply the rules in "Connecting facts".
   - Bad: "`RunIndex` follows the period, then the selection priority. `Period` is the period of the run."
   - Good: "The macro sorts runs by period, then by selection priority. The `RunIndex` field denotes a run's position in this order."
   - Bad: "A requested variable that no run lists has no entry. The macro does not report it."
   - Good: "If a requested variable does not appear in any run's `Variables` list, the macro silently omits it from the output."
8. **Filler words:** words that add length but no meaning ("in order to", "basically", "it should be noted that"). Fix: delete them, and be direct.
9. **Unnecessary absolutes:** "never", "always" or "all" where the claim is narrower. Fix: state only what is true. Say "the result is not cached" rather than "the result is never cached".

# Part 2: Documents and code comments

This part covers when to write comments and documents, and how to structure documents, for example Markdown files and written plans.

## When to Comment

Let the code speak for itself: don't include comments that merely describe implementation details.

Never include 'historical notes' or references to out-of-band documents or discussions (such as specs) in source code comments. These are often irrelevant to the reader, and can become misleading if the code changes.

## When to Document

Consider adding a new Markdown document or section whenever a new core application-domain concept or system architecture component is introduced.

Documents can provide pseudocode summaries of algorithms / data pipelines / etc, but should present these as high-level structured explanations. These summaries should describe behavior rather than implementation, and never expose internal implementation details that could change (function names etc).

Documents can include type interfaces where necessary to illustrate key data structures. Type interfaces should be illustrative only: they do not need to be exhaustively specified and should ellide incidental details that are not important to the concept being explained.

## Document structure

These sections cover how to plan a document, and how to order and lay out its content.

### Plan before you draft

Plan a document before you write any sentences. Writing sentence by sentence without a plan produces text where each sentence is correct but the whole is hard to follow.

1. **Identify the reader.** Decide what the reader already knows, and what they need to do after reading. Unless you know otherwise, assume a cold reader (see [Write for a cold reader](#write-for-a-cold-reader)).
2. **Outline the reader's journey.** List the sections in the order the reader needs them: purpose, background concepts, overview, procedures, details, reference.
3. **List the concepts to introduce.** Note where each concept first appears, and make sure each one appears before any section that relies on it.
4. **List the placeholder values.** Decide which example values the reader must replace with their own, and where the document introduces them.
5. **Find the alternatives.** If the document covers several variants of one thing (for example three deploy methods), plan a general form followed by sibling sections for the variants.

### Start with the purpose

The first sentence says what the thing provides, in terms of what the reader can do with it. Do not open with how it works internally.

- Bad: "This module runs a GitLab runner in a Kubernetes cluster."
- Good: "This module lets a GitLab CI pipeline deploy an app to a Kubernetes cluster."

### Headings

- A heading is a title that names the section's content. It is not a statement.
  - Bad: "GitLab decides which jobs reach the runner"
  - Good: "Runner settings in GitLab"
- A heading says what it covers. Avoid one-word headings that could mean anything.
  - Bad: "Reference"
  - Good: "Terraform module reference: inputs and outputs"
- Alternatives share a heading prefix, so the reader can see that they are alternatives.
  - Bad: "Worked example: rules for a kubectl deploy", "Rules for a kustomize deploy", "Rules for a Helm deploy"
  - Good: "Example 1: `deploy_rules` for a `kubectl` deploy job", "Example 2: `deploy_rules` for a `kustomize` deploy job", "Example 3: `deploy_rules` for a `helm` deploy job"
- A step heading names a goal, not a mechanism. Put the mechanism inside the step, or in a subsection.
  - Bad: "1. Find the kinds. 2. Look up the API group for each kind."
  - Good: "1. Find the resources." The step then explains that you find resources by listing kinds and looking each kind up in a table.

### Placeholders

A placeholder is an example value that the reader replaces with their own value, for example a branch name, a namespace or a directory path. Readers cannot tell placeholders from fixed names unless the document says which values are placeholders.

- Introduce the placeholders before the section that uses them, in a table:

  ```markdown
  This section assumes the following placeholder values:

  | Value | Meaning | Where you set it |
  |---|---|---|
  | `main` | The branch that triggers a deploy. Must be a protected branch. | `rules:` in `.gitlab-ci.yml` |
  | `deploy-my-app` | The runner's tag. | GitLab UI, and `tags:` in `.gitlab-ci.yml` |
  ```

- If a section has only one or two placeholders, flag each one with "for example" on first use. After that, use the value without the flag.
- If a placeholder reappears far from the table that introduced it, flag it again: "the deploy branch (`main` in the examples)".
- Replace vague references with placeholders. "Run `terraform apply` in the root" does not say which root. "Run `terraform apply` in `environments/denali/apps/my-app/`" does.
- Use the same placeholder values throughout the document.

### Procedures

- Label prerequisites: "**Prerequisite:** Maintainer role on the GitLab project."
- Write each step as an instruction in the imperative ("Select **Create runner**"). Do not describe what the reader does ("You select **Create runner**").
- If the document explains a constraint rather than giving an instruction, state the constraint and its consequence: "The module cannot set the tag, so you must set it in the GitLab UI."
- Give the reason for any instruction to skip or ignore something.
  - Bad: "You don't need to follow the instructions that GitLab shows after you create the runner."
  - Good: "After you create the runner, GitLab explains how to install the runner on a machine by hand. The Terraform module installs the runner for you in Step 3, so you can ignore GitLab's manual installation instructions."
- If the reader cannot easily tell whether a procedure worked, end the procedure with a check. For example, a procedure that installs a service can end by checking the service's status. Use the most direct signal first, for example the status in a web UI. Leave out the check if the result is obvious, or if a later step fails visibly when the procedure did not work.
- Write troubleshooting steps as conditions: "If the runner does not show as online, check that the runner pod is running." Do not make diagnostic commands unconditional steps with no stated purpose.

## Review checklist

Check every document against this list before you present it.

**Structure**

- Does the first sentence say what the thing provides, in terms of what the reader can do with it?
- Does the document introduce each third-party concept before it uses the concept?
- Does each section say what it covers and why, before it gives details?
- Does each change of context say what the reader is about to do, and where?
- Does each concept, input and object state its purpose?
- Does an example show related concepts working together?
- Does the document give the general form before the variants, with the variants as siblings?

**Headings, lists and tables**

- Is every heading a title that names its content?
- Do alternatives share a heading prefix?
- Does every step name a goal rather than a mechanism?
- Do the items in each list share one structure?
- Are key and meaning pairs in tables?

**Placeholders and procedures**

- Does a table or a "for example" introduce every placeholder?
- Is a placeholder flagged again when it reappears far from its introduction?
- Is every worked example complete for the context that it claims?
- Are prerequisites labeled?
- If a procedure's result is hard to see, does the procedure say how to check it?
- Are troubleshooting steps conditional?

**Writing style**

- Can the reader tell existing behavior, proposals, alternatives and questions apart?
- Does every non-heading sentence have a verb?
- Does every verb say exactly what happens?
- Does any "it" or "its" leave the referent unclear?
- Does any term have two meanings in the document?
- Does any sentence describe mechanics without saying what they mean for the reader?

**Accuracy**

- Did you test every command and code sample, or check it against authoritative documentation?
