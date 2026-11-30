pragma Singleton
import QtQuick

// Shared state for the ÖBB timetable plugin.
//
// All surfaces of the plugin (bar widget, popout, control-centre tile/detail,
// settings page) are separate instances; this singleton owns the polling, the
// parsed model and the learned line/direction catalogue so they all agree.
//
// Settings are pushed in via configure(), which every instance calls when its
// pluginData changes. Because all instances read the same pluginData the calls
// carry identical values and are idempotent.
Item {
    id: root

    readonly property string pluginId: "oebbTimetable"

    // ---- Settings — written by any instance via configure() ----
    // [{ id, name, lines: [lineName, ...], directions: { lineName: [towards, ...] } }]
    property var trackedStops: []
    property int pollMs: 60000

    // ---- Output — read by every surface ----
    // [{ stationName, lines: [{ name, direction, product, departures: [...] }] }]
    property var departuresByStation: []
    property string lastError: ""

    // Learned catalogue, used by the settings page to populate its pickers.
    // { stationName: [lineName, ...] }
    property var knownLines: {}
    // { stationName: { lineName: [direction, ...] } }
    property var knownDirections: {}

    // ---- Connection mode ----
    // "departures" | "connection"
    property string mode: "departures"
    // [{ id, from: { id, name }, to: { id, name }, start: "HH:MM", end: "HH:MM" }]
    property var connections: []
    // The connection whose [start, end) window contains the current time.
    property var activeConnection: null
    // [{ departure, plannedDeparture, delayed, arrival, durationMin, transfers,
    //    departureTs, legs: [{ line, product, mode, direction, from, to, departure, arrival, walking }] }]
    property var journeys: []

    // ---- Internal ----
    property bool _rateLimited: false
    property real _rateLimitEndsMs: 0
    property real _lastFetchMs: 0
    readonly property int _minIntervalMs: 15000

    OebbHafasClient {
        id: client
    }

    // Called by every PluginComponent instance when its settings change.
    function configure(stops, intervalMs, mode, connections) {
        root.trackedStops = stops || []
        const ms = parseInt(intervalMs)
        root.pollMs = Math.max(30000, isNaN(ms) ? 60000 : ms)

        const newMode = (mode === "connection") ? "connection" : "departures"
        if (newMode !== root.mode) {
            root.departuresByStation = []
            root.journeys = []
            root.activeConnection = null
        }
        root.mode = newMode
        root.connections = Array.isArray(connections) ? connections : []
        settingsDebounce.restart()
    }

    function _collectIds() {
        const ids = []
        for (let i = 0; i < root.trackedStops.length; i++) {
            const rawId = root.trackedStops[i].id
            if (rawId === undefined || rawId === null || rawId === "")
                continue
            const id = String(rawId)
            if (ids.indexOf(id) === -1)
                ids.push(id)
        }
        return ids
    }

    // "HH:MM" in local time. Empty string for missing/invalid input.
    function _fmt(iso) {
        if (!iso)
            return ""
        const d = new Date(iso)
        if (isNaN(d.getTime()))
            return ""
        const hh = d.getHours()
        const mm = d.getMinutes()
        return (hh < 10 ? "0" : "") + hh + ":" + (mm < 10 ? "0" : "") + mm
    }

    // Whole minutes until the timestamp, clamped at 0. null when absent.
    function _countdown(iso) {
        if (!iso)
            return null
        const t = Date.parse(iso)
        if (isNaN(t))
            return null
        return Math.max(0, Math.round((t - Date.now()) / 60000))
    }

    // Product priority for sorting: trains first, then urban transit.
    function _rank(product) {
        const order = {
            nationalExpress: 0,
            national: 1,
            interregional: 2,
            regional: 3,
            suburban: 4,
            subway: 5,
            tram: 6,
            bus: 7,
            ferry: 8,
            onCall: 9
        }
        const r = order[product]
        return r === undefined ? 99 : r
    }

    function _sortValue(countdown) {
        return (countdown === null || countdown === undefined) ? 1e9 : countdown
    }

    // "HH:MM" -> minutes since midnight, or null if malformed.
    function _timeToMin(hhmm) {
        if (typeof hhmm !== "string")
            return null
        const m = hhmm.match(/^(\d{1,2}):(\d{2})$/)
        if (!m)
            return null
        const h = parseInt(m[1], 10)
        const mi = parseInt(m[2], 10)
        if (h < 0 || h > 23 || mi < 0 || mi > 59)
            return null
        return h * 60 + mi
    }

    // First connection whose [start, end) window contains now; else null.
    function _activeConnection() {
        const now = new Date()
        const nowMin = now.getHours() * 60 + now.getMinutes()
        for (let i = 0; i < root.connections.length; i++) {
            const c = root.connections[i]
            if (!c || !c.from || !c.to || !c.from.id || !c.to.id)
                continue
            const s = root._timeToMin(c.start)
            const e = root._timeToMin(c.end)
            if (s === null || e === null)
                continue
            if (nowMin >= s && nowMin < e)
                return c
        }
        return null
    }

    // Recompute the active connection on a short cadence so window start/end
    // boundaries are reflected promptly without a full poll. Only fetches when
    // the active connection actually changed.
    function _syncActive() {
        if (root.mode !== "connection")
            return
        const active = root._activeConnection()
        const prevId = root.activeConnection ? root.activeConnection.id : null
        const newId = active ? active.id : null
        if (newId === prevId)
            return
        root.activeConnection = active
        if (!active) {
            root.journeys = []
            root.lastError = ""
        } else {
            root._lastFetchMs = 0
            root.refresh()
        }
    }

    function _copyLists(src) {
        const out = {}
        if (!src)
            return out
        for (const k in src) {
            const v = src[k]
            out[k] = Array.isArray(v) ? v.slice() : []
        }
        return out
    }

    function _copyDirectionMap(src) {
        const out = {}
        if (!src)
            return out
        for (const station in src) {
            const byLine = src[station] || {}
            const dst = {}
            for (const line in byLine) {
                const v = byLine[line]
                dst[line] = Array.isArray(v) ? v.slice() : []
            }
            out[station] = dst
        }
        return out
    }

    // stations = [{ id, departures: [{ line, product, direction, when,
    //                                 plannedWhen, delayMin, cancelled, platform }] }]
    //
    // Builds the display model and refreshes knownLines/knownDirections. The
    // catalogue is seeded from the previous values and only for currently
    // tracked stations, so it survives polls that return no departures while
    // dropping stations the user removed.
    function _parse(stations) {
        const byId = {}
        for (let i = 0; i < root.trackedStops.length; i++) {
            const s = root.trackedStops[i]
            if (!s || s.id === undefined || s.id === null)
                continue
            byId[String(s.id)] = s
        }

        const knownLines = {}
        const knownDir = {}
        const prevLines = root._copyLists(root.knownLines)
        const prevDir = root._copyDirectionMap(root.knownDirections)
        for (const key in byId) {
            const name = byId[key].name || ""
            knownLines[name] = prevLines[name] || []
            knownDir[name] = prevDir[name] || {}
        }

        // One bucket per tracked station, in the user's configured order.
        const result = []
        const bucketOf = {}
        for (let i = 0; i < root.trackedStops.length; i++) {
            const s = root.trackedStops[i]
            if (!s)
                continue
            const stationName = s.name || ""
            if (bucketOf[stationName])
                continue
            const bucket = { stationName: stationName, lines: [], _groups: {} }
            bucketOf[stationName] = bucket
            result.push(bucket)
        }

        const list = Array.isArray(stations) ? stations : []
        for (let i = 0; i < list.length; i++) {
            const st = list[i]
            if (!st || st.id === undefined || st.id === null)
                continue
            const stop = byId[String(st.id)]
            if (!stop)
                continue

            const stationName = stop.name || ""
            const bucket = bucketOf[stationName]
            if (!bucket)
                continue

            if (!knownLines[stationName])
                knownLines[stationName] = []
            if (!knownDir[stationName])
                knownDir[stationName] = {}
            const dirsForStation = knownDir[stationName]

            const lineFilter = Array.isArray(stop.lines) ? stop.lines : []
            const deps = Array.isArray(st.departures) ? st.departures : []

            for (let d = 0; d < deps.length; d++) {
                const dep = deps[d]
                if (!dep)
                    continue
                const lineName = dep.line || ""

                // Catalogue first: everything ever seen, before filtering.
                if (lineName) {
                    if (knownLines[stationName].indexOf(lineName) === -1)
                        knownLines[stationName].push(lineName)
                    if (!Array.isArray(dirsForStation[lineName]))
                        dirsForStation[lineName] = []
                    const direction = dep.direction || ""
                    if (direction && dirsForStation[lineName].indexOf(direction) === -1)
                        dirsForStation[lineName].push(direction)
                }

                // Then the user's filters.
                if (lineFilter.length > 0 && lineFilter.indexOf(lineName) === -1)
                    continue
                const direction = dep.direction || ""
                const userExcluded = (stop.directions || {})[lineName]
                if (Array.isArray(userExcluded) && direction && userExcluded.indexOf(direction) !== -1)
                    continue

                const product = dep.product === undefined ? null : dep.product
                const groupKey = lineName + "\u0000" + product + "\u0000" + direction
                let group = bucket._groups[groupKey]
                if (!group) {
                    group = { name: lineName, direction: direction, product: product, departures: [] }
                    bucket._groups[groupKey] = group
                    bucket.lines.push(group)
                }
                if (group.departures.length >= 3)
                    continue

                const cancelled = dep.cancelled === true
                group.departures.push({
                    countdown: root._countdown(cancelled ? dep.plannedWhen : (dep.when || dep.plannedWhen)),
                    timeReal: root._fmt(dep.when),
                    timePlanned: root._fmt(dep.plannedWhen),
                    cancelled: cancelled,
                    delayMin: dep.delayMin === undefined ? null : dep.delayMin
                })
            }
        }

        // Sort, then drop the scratch group map.
        for (let i = 0; i < result.length; i++) {
            const bucket = result[i]
            delete bucket._groups
            bucket.lines.sort(function (a, b) {
                const ra = root._rank(a.product)
                const rb = root._rank(b.product)
                if (ra !== rb)
                    return ra - rb
                const ca = a.departures.length > 0 ? root._sortValue(a.departures[0].countdown) : 1e9
                const cb = b.departures.length > 0 ? root._sortValue(b.departures[0].countdown) : 1e9
                if (ca !== cb)
                    return ca - cb
                if (a.name !== b.name)
                    return a.name < b.name ? -1 : 1
                if (a.direction !== b.direction)
                    return a.direction < b.direction ? -1 : 1
                return 0
            })
        }

        // Stable, alphabetical catalogue for the settings pickers.
        for (const stationName in knownLines)
            knownLines[stationName].sort()
        for (const stationName in knownDir) {
            const byLine = knownDir[stationName]
            for (const lineName in byLine)
                byLine[lineName].sort()
        }

        root.knownLines = knownLines
        root.knownDirections = knownDir
        return result
    }

    // raw = the helper's journeys array (ISO timestamps, minutes, legs).
    function _parseJourneys(raw) {
        const out = []
        const list = Array.isArray(raw) ? raw : []
        for (let i = 0; i < list.length; i++) {
            const j = list[i]
            if (!j) continue
            const depIso = j.departure || j.plannedDeparture
            const depTs = depIso ? Date.parse(depIso) : NaN
            out.push({
                departure: root._fmt(depIso),
                plannedDeparture: root._fmt(j.plannedDeparture),
                delayed: !!(j.departure && j.plannedDeparture && j.departure !== j.plannedDeparture),
                arrival: root._fmt(j.arrival || j.plannedArrival),
                durationMin: (j.durationMin === null || j.durationMin === undefined) ? 0 : j.durationMin,
                transfers: (j.transfers === null || j.transfers === undefined) ? 0 : j.transfers,
                departureTs: isNaN(depTs) ? 0 : depTs,
                legs: (Array.isArray(j.legs) ? j.legs : []).map(function (leg) {
                    return {
                        line: leg.line || "",
                        product: (leg.product === undefined) ? null : leg.product,
                        mode: leg.mode || null,
                        direction: leg.direction || "",
                        from: leg.from || "",
                        to: leg.to || "",
                        departure: root._fmt(leg.departure),
                        arrival: root._fmt(leg.arrival),
                        walking: leg.walking === true
                    }
                })
            })
        }
        return out
    }

    function _handleError(err) {
        const msg = (err && err.message) ? err.message : String(err)
        console.warn("[oebb] poll failed:", msg)
        if (err && err.rateLimited === true) {
            root._rateLimited = true
            root._rateLimitEndsMs = Date.now() + rateLimitBackoff.interval
            root.lastError = "Rate limited — retrying in 5:00"
            rateLimitBackoff.restart()
            countdownTicker.restart()
        } else {
            root.lastError = msg
        }
    }

    function refresh() {
        if (root._rateLimited)
            return
        const now = Date.now()
        if (now - root._lastFetchMs < root._minIntervalMs)
            return
        if (root.mode === "connection")
            root._refreshConnection()
        else
            root._refreshDepartures()
    }

    function _refreshDepartures() {
        const ids = root._collectIds()
        if (ids.length === 0) {
            root.departuresByStation = []
            root.lastError = ""
            return
        }
        root._lastFetchMs = Date.now()
        client.departures(ids, function (err, stations) {
            try {
                if (err) { root._handleError(err); return }
                root.lastError = ""
                root._rateLimited = false
                root.departuresByStation = root._parse(stations)
            } catch (e) {
                console.warn("[oebb] refresh callback error:", e)
            }
        })
    }

    function _refreshConnection() {
        const active = root._activeConnection()
        root.activeConnection = active
        if (!active || !active.from.id || !active.to.id) {
            root.journeys = []
            root.lastError = ""
            return
        }
        root._lastFetchMs = Date.now()
        client.journeys(String(active.from.id), String(active.to.id), function (err, journeys) {
            try {
                if (err) { root._handleError(err); return }
                root.lastError = ""
                root._rateLimited = false
                root.journeys = root._parseJourneys(journeys)
            } catch (e) {
                console.warn("[oebb] connection callback error:", e)
            }
        })
    }

    Component.onCompleted: {
        refresh()
    }

    Timer {
        interval: root.pollMs
        repeat: true
        running: true
        onTriggered: root.refresh()
    }

    Timer {
        id: activeSync
        interval: 30000
        repeat: true
        running: true
        onTriggered: root._syncActive()
    }

    Timer {
        id: settingsDebounce
        interval: 600
        repeat: false
        onTriggered: root.refresh()
    }

    Timer {
        id: rateLimitBackoff
        interval: 300000
        repeat: false
        onTriggered: {
            root._rateLimited = false
            countdownTicker.stop()
            root.refresh()
        }
    }

    Timer {
        id: countdownTicker
        interval: 1000
        repeat: true
        running: false
        onTriggered: {
            const remaining = Math.max(0, Math.ceil((root._rateLimitEndsMs - Date.now()) / 1000))
            const mins = Math.floor(remaining / 60)
            const secs = remaining % 60
            root.lastError = "Rate limited — retrying in " + mins + ":" + (secs < 10 ? "0" : "") + secs
        }
    }
}
