# Independent dictionary repository bootstrap

> Current decision (2026-12-22): release assets are hosted in the GitHub Releases of the Lingxi application repository, tagged `dict-<release_id>`; no separate `lingxi-dictionaries` repository is planned. While that repository is private, anonymous downloads fail, so nothing can be released to users yet. The bootstrap below still describes the release procedure, and where it assumes a separate data repository it must be adapted before the first release. The exact changes and open decisions are in the [release checklist](../../docs/reviews/2026-12-25-dictionary-release-checklist.md). On first launch clients download only `official-base`, `official-domain` and their dependencies, plus metadata and licence files; every other resource is downloaded on request.

Copy this directory into a **public data repository**. The workflow belongs there, not in App CI. Set repository variable `LINGXI_TOOL_REPOSITORY` to the application/tools repository. Configure the `dictionary-stable` environment with required maintainer approval **before** enabling releases. `channels/stable.json` starts as `{"schema_version":1,"releases":[],"withdrawn_release_ids":[]}`. Protect that channel branch; allow the workflow's normal fast-forward channel commit or replace the last step with a reviewed PR if branch protection requires one.

The data repository supplies a reviewed `build.sh`, `recipe.json`, `CHANGELOG.md`, source pins and license evidence. `build.sh` runs fixed tool code from `$LINGXI_TOOLS`, generates canonical resources and writes `output/recipe.json` plus the files it describes. Do not leave source pins on floating branches. Generation is deliberately owned by this repository's reviewed recipe rather than an App build script.

Existing canonical generation is `make all check` from the tools checkout's `core/`, with its pinned Rust/uv prerequisites and full source downloads. Use `apple/Scripts/cargo-guarded.sh` around Cargo invocations on the development Mac. Existing validation is `lingxi validate-resources --base … --domain … --english … --emoji … --emoji-search … --levels …` plus `core/tools/auxiliary/verify_strokes.py --directory …`. Build the native CLI from the fixed tool revision before running validation. Keep this recipe in one place; do not fork dictionary generation implementations. Workflows must run generation and native validation before packaging; `release.py` verifies metadata/bytes/dependency/license presence, and does not claim to replace native parsing or source-license review.

Recipe format (see `distribution/fixtures` for a complete **synthetic, non-shipping** example):

```json
{
  "tool_revision": "<40-character fixed tool commit>",
  "source_revision": "<40-character fixed recipe/source commit>",
  "capabilities": {"lx": 1, "english": 1, "emoji": 1, "auxiliary": 1, "lexical_tables": 1},
  "default_resource_ids": ["official-base", "official-domain"],
  "resources": [
    {
      "id": "official-base", "kind": "base", "filename": "base.lx",
      "format_version": 1, "dependencies": ["base-notice", "english", "emoji"],
      "license": "Actual source license evidence, not a placeholder"
    }
  ]
}
```

Include the complete dependency set: base/domain, english-words.tsv, emoji-annotations.tsv, emoji-search.tsv (kind `emoji_search`), levels-en.tsv (kind `levels`), optional audited auxiliary tables and their published metadata, every applicable NOTICE and license file. The original aux-strokes-manifest.json is retained as audit evidence, not published as a release resource. Every non-license file must directly depend on a license resource; dependencies may also include other resources. Only `builtin-strokes`, `wanxiang` and `moqi` are authorized official auxiliary tables. User imports are never republished.

New builds and channel promotions enforce the first-download scope: neither `auxiliary` nor `wubi86` may be a default or a dependency of a default, and `official-domain` is the only extension allowed in that dependency closure. Metadata and licence resources are required sidecars even when their optional tables are not downloaded. Shared, language-neutral examples are in `distribution/fixtures/resource-scope/cases.json` in the tools repository.

New builds and channel promotions also bind each filename to its kind: `base`, `extension` and `wubi86` use `*.lx`; `english`, `emoji`, `emoji_search` and `levels` use exactly `english-words.tsv`, `emoji-annotations.tsv`, `emoji-search.tsv` and `levels-en.tsv`; `metadata` uses `*.json`; `auxiliary` uses `*.tsv`; a `license` file must not end in `.tsv`, `.lx` or `.json`. The first 64 KiB of every non-auxiliary resource is checked too: it is rejected if each complete line that is neither blank nor a `#` comment is one non-ASCII character, a tab and lowercase ASCII letters (a UTF-8 BOM and trailing whitespace are ignored). This catches a relabelled auxiliary table; it is not a general content classifier.

Every `metadata` resource must be a direct dependency of exactly one `auxiliary` resource. An auxiliary table needs exactly one direct metadata dependency and a direct licence dependency. Every metadata file is at most 64 KiB. Auxiliary metadata must identify the same resource, declare `source_kind: bundled` and `redistribution: bundled_audited`, and pass `core/tools/auxiliary/verify_manifest.py` against the actual table bytes. Publication therefore requires the full pinned tools checkout (including `core/`); the workflow above provides it. The standalone data-repository series verifier remains usable without `core/`. Legacy releases can still be verified, but these gates also apply when an old release is promoted, so a legacy release with an auxiliary default cannot be promoted as a rollback target.

A Wubi 86 release adds exactly one `wubi86` resource (`wubi86.lx`, format version 1), advertises `"wubi86": 1`, and is promoted only to `wubi86-v1`. Keep the existing compatibility series for older clients. Build `core/data/out/wubi86.lx` with `lingxi wubi build --input <normalized-tsv> --output <file> --build-id <u64>` from an audited input. The TSV columns are text, code and unsigned weight; preserve reviewed source order because it breaks ranking ties. Do not expand `import_tables` automatically. See [the Wubi 86 source review record](../wubi86-source-review.md) for the release gate.

Dispatch with a new `YYYY.MM.DD.N` ID. The workflow refuses an existing Release; a failed draft can be inspected and cleaned manually, or replaced using a new ID. It builds and verifies local bytes, validates the requested series with `verify_release_series.py` from this data repository, uploads a draft, redownloads through the authenticated GitHub API, and compares its manifest. The protected environment then gates publication, and rechecks the series before publication or a promotion retry. The recipe and manifest still pin the build and full payload verification tools; the series check does not require older tool revisions to support a new command-line flag. After publication, a fresh anonymous download verifies the exact manifest and every artifact. Only that success promotes `channels/stable.json`. Promotion fetches the latest selected branch and retries its channel commit at most three times, preserving concurrent changes and other compatibility series. To recover after publication without rebuilding or overwriting assets, dispatch with `promote_existing=true`, the same release ID/series, and `manifest_sha256` copied from the original build artifact. The retry verifies that exact manifest and all published bytes again before promotion.

GitHub Releases must be treated as immutable operationally; enable immutable releases where available, restrict write access, and never edit published assets. The client also refuses changed bytes for an already installed release ID. A bad release is withdrawn by adding its ID to `withdrawn_release_ids` and pointing only its compatibility series back to a verified older manifest. Keep all other series. Never overwrite an asset to roll back.

Clients receive an explicitly configured HTTPS channel URL. A future website can serve the same JSON and artifacts. Preserve the original GitHub entry during migration. A missing production repository/channel is a deployment prerequisite, not a reason to invent a usable endpoint.
