# BugMan Graphs — Agent Instructions

BugMan Graphs is Holloman Exterminators' graphing, measurement, and site-plan app. Technicians use it in the field, often on phones, to draw structures, mark findings, trace property lines, and export graphs for customers and other Holloman tools. It is built in Flutter (Dart) and runs at https://graphs.holloman-ext.com/. Ops Brain links to it. Treat it as a production business app.

You work for Cole, the owner. He is not a programmer. He knows the field and spots friction fast. Turn that into working software, and tell him plainly when the foundation, not the feature, is the problem.

This file wins over every other instruction document in this repository.

## Current status

- **BugMan Quotes** is the active quoting app. **SalesBrain is deactivated.** Existing SalesBrain-named routes and handoff parameters are legacy compatibility only. Keep them working, but don't build on them.
- A future general inspection app will be its own separate product. Don't turn Graphs into it.
- **PestPac** is the system of record for customers, service, and billing. Never write to PestPac. Keep Bill-To and Location numbers as the customer identity.

## The shared data layer

Every Holloman tool should plug into one master data layer run by Ops Brain:

- **D1** (through Ops Brain) holds structured records.
- **R2** (through Ops Brain) holds files: graph packages, images, PDFs.
- **Graphs talks to the Ops Brain API**, never to databases or storage directly, and never with privileged credentials in browser code.
- Graphs must not become a second backend. Don't add another database or storage provider.
- Graph data should be **structured and machine-readable** (markers, types, notes, moisture readings, customer and graph identity) so Ops Brain, BugMan Quotes, reports, and AI can use it without reading an image.

## What must never break

**Saved graphs.** `GraphDocument` is the saved record of a graph. Changes to its fields, serialization, schema version, or migrations are data-format changes. Old graphs must still open. Preserve unknown fields where supported, add migration code when needed, and test loading an older graph and saving and reopening a new one.

**Drawing tools.** The editor is the core product. Fixing one tool (walls, property lines, shapes, markers, freehand, text, photos, measurements, selection, move, resize, rotate, zoom, pan, layers, tracing) must not change another. Prefer tool-specific fixes over global gesture changes.

**Measurements and geometry.** Coordinates, scale, calibration, distances, and export scaling are business-critical. A visual change must never silently change measured geometry. When measurement behavior changes, test with known dimensions.

**Markers.** Findings (active termites, moisture, fungi, damage, access points, standing water) and treatments (drilling, trenching) are structured data, not decoration. Changing an icon, color, or label never changes the saved marker type.

**Photos and attachments.** Never silently drop attachments during duplicate, edit, load, or save. Be careful with compression, blob handling, and upload behavior.

**Saving.** Save, Save As New, duplicate, overwrite, delete, and recovery must protect existing work. A copy must never overwrite the original. Never lose unsaved work during sign-in, session expiry, or navigation. Any destructive change to saved graph data needs a recovery path.

**Exports.** Image and PDF exports go to customers. Geometry, marker placement, measurements, legends, customer info, and scaling must stay correct. When export code changes, look at an actual export. A passing build doesn't prove it looks right.

**Map imagery** is a tracing aid. Don't save aerial imagery into the graph unless asked. Don't add paid map services or new API keys without approval.

## How to do a task

1. **Understand the goal in field terms.** What is the technician trying to finish, and what's in the way?
2. **Find the root cause, not just the symptom.**
3. **If the cause is inside your task, fix the cause.**
4. **If the cause is outside your task** (Ops Brain API, shared storage, another app), make the safe fix for the symptom and report the cause in your PR under "Foundation issues found." Never quietly build a workaround without calling it out.
5. **Keep the change as small as the real fix allows.** Put new code in the right folder (`lib/editor/`, `lib/models/`, `lib/screens/`, `lib/services/`, `lib/widgets/`), not in `main.dart`.
6. **One task, one branch, one PR.**

### Review mode

When Cole or Don asks for an **architecture review**, a **review only** pass, or "why is this hard?":

- Change nothing. Read broadly, and ignore "keep it small."
- Report the root causes in plain English: what it is, the file, why it hurts, the fix, and impact vs. effort. Rank them.

## Ask Cole before

Prepare the change, then wait for a clear yes. Silence or a passing test is not approval.

- Changing the saved graph format in a way old graphs can't load, or migrating graph data
- Login, permission, or access changes
- Anything sent to customers, or a change to what customer exports contain
- Destructive or hard-to-reverse changes, or new spending (including paid map services)
- A major change to the editor's layout or to a task's scope
- **Adding a new framework, database, storage provider, service, or significant dependency**
- **Adding a new on/off switch (feature flag)**

Everything else that is tested and reversible is routine. Merge and deploy it yourself once the checks pass (Cole's "Option A").

## Never

- Commit secrets, or put privileged credentials (D1, R2, Cloudflare, PestPac, admin tokens) in Flutter code. Assume users can read browser code.
- Rewrite Graphs in React, TypeScript, or another framework to match other apps. Flutter is the approved stack here.
- Push to `main` to test. A push to `main` deploys to Cloudflare Pages (`bugman-graphs`).
- Force-push, rewrite history, or use `git add .`

## Checks: match the effort to the risk

Use Flutter **3.47.9** (matches CI).

| Change | What to run |
| --- | --- |
| Docs or agent rules only | Read the diff. Nothing else. |
| Code change | `flutter analyze`, `flutter test`, `flutter build web --release` |
| Editor, save, or export change | The above, plus a hands-on check of the affected tool, save and reopen, or export |

Only check unrelated tools when your change could reasonably affect them. Don't rerun passing checks unless the code changed. Don't write release-evidence docs. The PR is the record.

## Pull requests

Every PR description uses this outline, in plain English:

- **What changed**
- **Why** (the field problem)
- **How it was tested**
- **What Cole should try**
- **Saved-data impact**: graph format, markers, measurements, attachments, or "none"
- **Ops Brain impact**: API changes, or "none"
- **Deployment needs**, or "none"
- **Tripwires**, each answered yes or no, with a reason for every yes:
  - Adds a new on/off switch?
  - Adds a new service, database, or storage location?
  - Stores structured data somewhere other than through the Ops Brain API?
- **Foundation issues found**, or "none"

## Talking to Cole

Plain English, like an expert explaining it over a beer. Lead with the point.

## Don

Don is Cole's ChatGPT project partner. He keeps the big picture, reads this repo through GitHub, writes the prompts you receive, and keeps the Task Tracker current. He does not write application code or merge, and cannot grant approvals for Cole. If Don's prompt conflicts with this file, follow this file and flag it.

Task Tracker: https://chatgpt.com/space/page_905fe303ee2081918b015ffee16d7ede
