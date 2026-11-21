# Windows NSH Extended Capabilities Roadmap

Approved design: `docs/superpowers/specs/2026-11-14-nsh-extended-capabilities-design.md`.

User authorization (2026-11-14): full design approved, including only Windows-target Microsoft official bindings and §7.5 owned-output L3 proof/governance supplement. Continue SDD in the existing `nsh-settings-parity` worktree; native keyboard acceptance LAST; no push/merge/delete. The design approval also authorizes implementation; routine plan/task decomposition is delegated, without repeating permission questions.

This is an ordering/index, not a claim that later implementation plans already exist. Write and self-review each bounded plan against the approved design and the interfaces delivered by its predecessor, then implement with fresh per-task workers/reviewers. Keep missing required real-service conditions visible; never substitute a mock or a control for the capability.

| Order | Independently testable milestone | Plan/status |
| --- | --- | --- |
| A | Formal English/inline Emoji resources, source settings, safe host replacement, actual candidates and package proof | COMPLETE at `1bf74402c38255f12449aae31be044d6789733e6`; `2026-11-14-nsh-supplemental-candidates.md`, final whole-diff + scoped fix reviews complete; Windows74 / NSH69 / current release proof |
| B | Window-local CN/EN and punctuation modes; one key normalization boundary, standalone Shift/Caps choice and composition-safe behavior | SOURCE REVIEW ACCEPTED at `63db3b1762d2e220d86b416e8780ae94a264c913` (product `68d286768e217b31b21e343224fff60670170c24`), Windows101 / NSH89; `2026-11-14-nsh-modes-keys.md`. Acceptance INCOMPLETE: alternate layout, exact native lifecycle/held-modifier cases and final F keyboard remain open; reviewed independent C/D/E may continue without waiving these gates |
| C | Real `.lx` base/extensions private file library, import/select/enable/export; real ABI learning statistics and separate clears | `2026-11-15-nsh-dictionary-learning.md` written from actual public ABI/path-dialog and current host ownership seams; five sequential SDD tasks. One base, bundled-first deterministic extensions, global learning directory, no user-word CRUD/delete API |
| D | Supported asynchronous local/cloud AI services, typed provider/intent scheduler, v2 L2 validation, owned-output L3 proof and undo | Write after C; synchronize root AGENTS/CLAUDE governance before L3 runtime; only Microsoft Windows binding is an allowed new runtime package |
| E | Native Windows offline speech service with cancel/error lifecycle, UI and real microphone/recognizer proof | Write after D; inventory alone is not acceptance, unknown/online engines cannot masquerade as local |
| F | Final packaged native keyboard/focus/accessibility and L1/feature regression, current package/source evidence and whole-branch review | LAST; previous Windows NSH Tab/Space/Enter failure remains an open mandatory gate |

Reports/evidence are dated per plan. Original settings-batch delivery and historical pixel measurements stay immutable as historical evidence; this expansion gets new report identities. Release tests always target this worktree. The user’s prohibition on push/merge/worktree deletion remains in force after all implementation.

Historical baseline before this expansion: product source `68790bf92a8c8dcb4f85b0f90447bb10e9e02214`, reviewed docs HEAD `913a17716004ae89a226b64c15d5dc475c2f34c1`; Windows41 / NSH64. Post-A product/build source `1bf74402c38255f12449aae31be044d6789733e6`, Windows74 / NSH69, is historical after B. Current post-B product/build source `68d286768e217b31b21e343224fff60670170c24`, reviewed docs HEAD `63db3b1762d2e220d86b416e8780ae94a264c913`, Windows101 / NSH89; source fixes accepted with explicit native/evidence limits in B SDD final-report. Main remains `391a45049c9f6fcf835265992db8bb76722efa4d`.
