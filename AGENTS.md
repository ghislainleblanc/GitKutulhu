# GitKutulhu

This guide applies to the whole repository. GitKutulhu is a SwiftUI Git client
for macOS 27. The `GitKutulhu` app target uses Swift 6 and defaults to
`MainActor` isolation.

## Versioning and commits

**Get the user's explicit approval before creating or amending each project
commit.** Requests to implement, fix, review, or test changes do not authorize
a commit. Leave changes uncommitted until approved. Push only when the user
requests it. Tests may create commits and push to local bare remotes in
disposable fixtures.

Every commit that changes the app includes exactly one version and build bump
in that same commit. Never create a separate version-only commit. Skip the bump
when a commit changes only documentation, instructions, tests, or development
tooling.

Update both Debug and Release for the `GitKutulhu` app target in
`GitKutulhu/GitKutulhu.xcodeproj/project.pbxproj`. Keep both configurations
identical for these settings.

- **Features** increment the minor component of `MARKETING_VERSION` and drop
  the patch component (`1.0` or `1.0.2` → `1.1`). This includes mixed feature
  and fix commits.
- **Fixes and tweaks** increment the patch component, starting at 1 when absent
  (`1.0` → `1.0.1`, `1.0.1` → `1.0.2`).
- **Every new version** increments `CURRENT_PROJECT_VERSION` by exactly 1.
  Never reset it when the minor version changes.

Use the commit's parent as the baseline (`HEAD` for a new commit, `HEAD^` when
amending). Reuse an existing bump for follow-up changes to the same commit.
If the scope changes, recompute from the same baseline. Before committing,
verify both settings in the staged diff against that parent. Describe the app
change and include both numbers in the message, for example
`Fix diff selection after refresh in 1.0.1 (build 2)`.

## Review guidelines

**Keep review-only requests read-only.** Do not edit files, run formatters in
write mode, or bump versions unless the user asks for changes.

1. Identify the requested scope, inspect the diff and read surrounding code,
   callers and relevant tests. Trace the affected user workflow.
2. Check for data loss, changes to the wrong repository or ref, credential
   exposure and regressions in the Git behavior below. Exercise failure paths
   with disposable repositories where useful.
3. Check actor isolation, `Sendable` boundaries, races, cancellation and blocking
   work on the main actor. Trace closure ownership and task, observer and
   subscription lifetimes before recommending weak captures.
4. Check separation of responsibilities against the architecture below. Flag
   coupling or abstractions when they cause a concrete problem. Leave personal
   style preferences out of defect reports.

Lead with findings, highest severity first (Critical, High, Medium, Low).
For each, give the file and line, triggering conditions, consequence and
smallest practical correction. Include corrected code when useful. Distinguish
confirmed defects from potential risks. If there are no findings, say so.
Report what was verified and any remaining test gaps.

## Where to make changes

App sources live in `GitKutulhu/GitKutulhu/`.

- `GitBranchService.swift` owns Git subprocesses and parsing. Keep blocking
  work in the service actor and pass `Sendable` values to the UI.
- `RepositoryWorkspaceStore.swift` manages tabs, restoration and per-repository
  sessions. `BranchStore.swift` coordinates mutations and refreshes snapshots.
- `GitChanges.swift` and `GitHistory.swift` contain models and main-actor stores.
  Keep presentation in `ChangesView.swift`, `HistoryView.swift` and the workspace
  views. Update `Localizable.xcstrings` for interface text.

## Git behavior to preserve

- Run `/usr/bin/git` with an argument array. Validate branch names and remotes.
  Use literal pathspecs, `--` and NUL-delimited output where applicable. Test
  filenames containing tabs, newlines, Unicode and glob characters.
- Keep Git noninteractive with a timeout. Drain output while the process runs.
  Use existing credential helpers and SSH configuration. Never store credentials
  or expose them in diagnostics. App Sandbox is intentionally disabled for Git
  access. Keep Hardened Runtime enabled.
- Open and restore repositories locally without fetching. Deduplicate subfolders
  and symlinks by canonical worktree root. Keep linked worktrees distinct and
  missing repositories available for retry. Reject existing clone destinations,
  including empty directories and dangling symlinks.
- Keep drafts, filters and selected remotes separate per repository. Confirm
  before discarding a draft on tab close. Serialize mutations per repository,
  refresh after partial failures and ignore stale history or diff results after
  selection changes. Background refresh should preserve selection and scroll.
- Preserve local edits on checkout. Confirm local branch deletion and use
  `git branch -d`. Push only the current branch to the selected remote with an
  explicit refspec. Disable push on detached HEAD. Never force-push.
- Keep staged and unstaged changes distinct. Unstaging preserves working files,
  even before the first commit. Block **Stage all** and **Commit** during
  unresolved conflicts. Commit only the index, respect hooks and signing, and
  retain the draft on failure. A refresh error after a successful commit must
  never prompt a duplicate commit.

## Build and test

With Xcode selected, run this Debug build from the repository root for app changes.

```sh
xcodebuild -project GitKutulhu/GitKutulhu.xcodeproj -scheme GitKutulhu \
  -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

Use the standalone Swift 6 commands in [README.md](README.md#integration-checks)
to run the affected suites in `Tests/`. Run all four when changing the shared
Git runner. Add regression coverage to the relevant suite.

| Suite | Coverage |
| --- | --- |
| `BranchIntegration.swift` | Branch operations, tracking, fetch and push |
| `ChangesIntegration.swift` | Status, patches, staging, conflicts and commits |
| `HistoryIntegration.swift` | Graph, pagination, commit details and file summaries |
| `RepositoryWorkspaceIntegration.swift` | Tabs, worktrees, restoration and cloning |

Use disposable repositories, local bare remotes and isolated preferences for
tests. Keep `GITKUTULHU_TEST_GITHUB` unset for local checks. Never test mutations
against the user's checkout or live remotes. For UI changes, also exercise the
affected flows in the app and check English, French and Spanish layouts.

## Coding conventions

- Define extracted or logically distinct SwiftUI views as separate `View` structs.
  Do not implement subviews as computed properties returning `some View`; `body`
  is the normal exception. Computed data properties are fine.
- Put private helper methods and enums in private extensions. Keep protocol
  requirements and overrides where their visibility requires them.
- Localize user-visible strings, tooltips, and accessibility labels. Add French
  and Spanish translations with compatible interpolation placeholders to the
  string catalogs. Preserve English as the source language.
- Use locale-aware formatting for percentages, counts, dates, durations and byte
  quantities. Percent styles consume fractions: `1.0` represents 100%.
- Follow `.swiftformat`: Swift 6 language mode, four-space indentation and LF
  line endings. Format touched Swift files rather than unrelated files.

## Formatting and spacing

- Match the surrounding code's vertical spacing. Separate sibling SwiftUI
  views with a blank line, including `Text`, `Spacer`, `Divider`, buttons,
  containers, and conditional or repeated view groups.
- Separate logical steps in methods with blank lines: setup, guards, operations,
  error handling, and returns. Keep related declarations and assignments grouped.
- Keep modifiers attached to their view without intervening blank lines. Preserve
  the existing modifier-chain style rather than reformatting unrelated code.
- Do not combine separate statements on one line with semicolons. Expand
  multi-statement closures and control-flow blocks onto separate lines; concise
  single-statement closures and guards may remain inline.
- Run SwiftFormat on every touched Swift file using the root `.swiftformat`,
  then run it again with `--lint`. Also run `git diff --check` and manually review
  sibling-view and logical-group spacing: SwiftFormat's default rules do not
  insert all of the blank lines required by this project.
