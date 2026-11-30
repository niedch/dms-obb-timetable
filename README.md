# ÖBB Timetable

A DankMaterialShell (DMS) widget that shows ÖBB (Austrian transit) departures and connections in your desktop bar, powered by `oebb-hafas`.

Requires **DMS >= 2.0.0** and **node** on your `PATH`.

## Screenshots

<img width="430" height="466" alt="screenshot_2026-11-30_08-35-38" src="https://github.com/user-attachments/assets/628b1faf-86fe-4e08-8de6-e85040701385" /><img width="1089" height="927" alt="screenshot_2026-11-30_08-37-24" src="https://github.com/user-attachments/assets/9720e018-6c6c-4a2d-93f4-00709b527b8f" />



## Features

- Two display modes, selectable in Settings:
  - **Departures** — tracks multiple stops, shows line badges with the next 3 countdowns per line, and supports per-line/per-direction filters.
  - **Connection** — tracks time-windowed routes (from/to with a start–end time window), shows upcoming journeys with duration, transfers and legs; clicking opens the matching fahrplan.oebb.at page.
- Popout board in addition to the bar widget.
- Full settings page (mode, poll interval, station search, line/direction filters, connection editor).
- Handles rate limiting gracefully: 5-minute backoff with a live "retrying in m:ss" banner, and a 15-second minimum fetch interval.
- No `npm install` needed for end users — the Node helper is bundled and committed.

## Requirements

- DankMaterialShell >= 2.0.0
- `node` available on `PATH` (checked at startup)

## Installation

Drop the repository directory into DMS's plugin folder, then go to *DMS Settings → Plugins → Scan* to enable it.

No dependency installation or build step is required: `helper/oebb.bundle.mjs` is committed, self-contained, and runs via `node`.

## Usage

Open the widget's Settings and pick a mode:

- **Departures**: search for and add stops, optionally filter by line and/or excluded directions.
- **Connection**: add connections (from/to stations with a time window).

Set the poll interval (30 / 60 / 120 / 300 seconds; clamped to at least 30 s).

Departures show line badges and the next 3 countdowns per line; connections show the next journeys with duration/transfers.

## Development

These steps are for developers and contributors — end users do not need them.

```bash
npm install        # install oebb-hafas@^5.0.0 and esbuild@^0.28.2
npm run bundle     # rebuild helper/oebb.bundle.mjs via esbuild (platform=node, format=esm)
npm run dev        # scratch script (index.js): prints one journey Wien Hbf (U) → Blindenmarkt
```

Note that `npm test` is a stub that exits 1 by design.

Manual helper checks:

```bash
node helper/oebb.mjs health
node helper/oebb.mjs locations "Wien Hbf"
node helper/oebb.mjs departures 1290401
node helper/oebb.mjs lines 1290401
node helper/oebb.mjs journeys 1290401 1131505
```

Sample stop IDs: `1290401` = Wien Hbf (U), `1131505` = Blindenmarkt b.Amstetten.

## Project structure

```text
plugin.json                  DMS manifest (id, type, component/settings/startupCheck, permissions)
qmldir                       registers OebbHafasClient and the OebbTimetableService singleton
OebbTimetable.qml            widget: bar pills (horizontal/vertical) and popout board
OebbTimetableSettings.qml    settings page (mode, poll interval, station search, filters, connection editor)
OebbTimetableService.qml     singleton: polling, model building, catalogue of known lines/directions
OebbHafasClient.qml          async wrapper around the Node sidecar
StartupCheck.qml             activation gate that verifies node + helper health
index.js                     dev-only scratch script (npm run dev)
helper/oebb.mjs              Node sidecar source (oebb-hafas CLI shim)
helper/oebb.bundle.mjs       committed esbuild bundle of the above (self-contained)
package.json                 package manifest and npm scripts
package-lock.json            locked dependency tree
```

## Architecture

The data flow is:

```text
QML UI (OebbTimetable.qml / OebbTimetableSettings.qml)
  → OebbTimetableService (singleton, owns polling/model)
  → OebbHafasClient
  → node helper/oebb.bundle.mjs <cmd> [args]  (via Proc.runCommand)
  → ÖBB HAFAS HTTP API (via oebb-hafas)
```

Each fetch shells out to the Node helper, which prints exactly one line of JSON on stdout and sets the exit code.

Supported commands:

- `health`
- `departures <ids...>`
- `locations <query>`
- `lines <id>`
- `journeys <fromId> <toId>`

Each call uses a unique tag with a 15-second timeout.
