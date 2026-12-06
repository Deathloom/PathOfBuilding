<!-- cspell:ignore Deathloom Orbhoarder orbhoarder Vaultwarden RePoE NeverSink poedb poe2db Cargo pathofbuilding poecdn -->

# Orbhoarder

Friends' PoE toolkit: awakened-poe-trade/ (overlay fork) + PathOfBuilding/ (PoB fork) + pathofbuilding-poe2/ (PoB PoE2 fork). GitHub owner: Deathloom.

## Start of every session
Read ONLY the Notion page "Orbhoarder handoff — start here (living page)" (https://app.notion.com/p/41e66b08ab7381c2951ac6f1ab5a8e0b, instructions_version 0.0.6). Read other pages only when the task needs them. At the end, update that page in place (State, Waiting for Gerhard, Build queue, one dated Log line). Never create new handoff pages.

## Efficiency
- Do only what was asked. No extra scheduled tasks or queue items.
- Targeted reads, no whole-repo sweeps. Run only the checks for touched code.
- Short replies, no recaps.

## Git rules
- PRs to dev only (dev and master are protected). Merge own PRs to dev when Security + Tests are green.
- Stable/master only on Gerhard's "go". Stable ships are cut from the tested beta commit, not dev head.
- Never push or PR to upstream projects.
- Parallel branches race on CHANGELOG.md: rebase before merging.

## Product rules
- Every add/change must apply to BOTH PoE1 and PoE2 sides.
- Security fixes: apply when found, one PR each. Non-security changes friends would notice need Gerhard's OK.
- GGG rules: no character/stash endpoints, no automation, no memory reading. poe.ninja for prices only.
- Art: GGG art only loaded at runtime, never bundled/committed (icons from web.poecdn.com, tree art from the local PoB copy). Everything else uses Orbhoarder's own original dark-fantasy SVG art.
- Data sources refresh themselves (runtime fetch + cache + bundled fallback).
- Allowed data: GGG tree exports (JSON only), RePoE (MIT), NeverSink tiers (MIT), PoE Wiki via Cargo API only (CC BY-NC-SA). NOT Prohibited Library, poedb or poe2db.
- New sources go on the in-app Credits page and in CREDITS.md.
- Moving POB2_PIN: also check the PoB fork smoke-poe2 ref and the POB2_HELPER hashes/files.

## Safety
- Ask before anything destructive. No secrets anywhere (they live in Vaultwarden).

## Tools (plugins)
- Every PR: review with code-review and Claude Security before merging.
- Before adding an npm dependency: run dependency-evaluator.
- UI or look work: use frontend-design. Attach Playwright screenshots of changed renderer screens to the PR.
- Use typescript-lsp / lua-lsp to trace definitions and callers instead of whole-repo greps.

## This repo (PathOfBuilding fork)
- Upstream is PathOfBuildingCommunity/PathOfBuilding: fetch-only remote (`git remote add upstream https://github.com/PathOfBuildingCommunity/PathOfBuilding`). Never push or PR there.
- Branch from origin/dev, PR base = dev, fill in .github/pull_request_template.md. Fork changes get a line in FORK-CHANGELOG.md under [Unreleased]; upstream's CHANGELOG.md and changelog.txt stay as upstream has them.
- Checks: Tests (`busted --lua=luajit`, headless `cd src; luajit HeadlessWrapper.lua`), Spell Checker (cspell; add fork words to a `cspell:ignore` line in the file you edit) and the fork smoke test must pass.
- Fork master is released (fork-release.yml) only on Gerhard's "go". Orbhoarder uses this fork through POB_PIN in Deathloom/awakened-poe-trade: after a fork release, move that pin in an overlay PR.
