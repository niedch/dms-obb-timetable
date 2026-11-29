import QtQuick
import qs.Common
import qs.Services

// Async wrapper around the Node sidecar (helper/oebb.bundle.mjs).
//
// Every call shells out to `node helper/oebb.bundle.mjs <command> [...args]`, which
// prints exactly one line of JSON and sets the exit code. Callbacks follow the
// node style: cb(err) on failure, cb(null, payload) on success.
//
// Proc.runCommand keys its in-flight slot + callback by tag, so a shared tag
// would make concurrent calls clobber each other. Each request therefore gets
// its own incrementing tag.
QtObject {
    id: root

    // Resolve the helper's absolute filesystem path through the plugin registry.
    // `PluginService.getPluginPath(id)` returns the plugin's real directory, or ""
    // until the plugin has been discovered. Avoid `Qt.resolvedUrl(...).toString()`:
    // that yields a QML `url` (not a JS String) in this engine, so `.replace()`
    // throws at load time.
    readonly property string scriptPath: {
        const base = PluginService.getPluginPath("oebbTimetable")
        return base ? base + "/helper/oebb.bundle.mjs" : ""
    }

    property int _seq: 0

    // ---- internal helpers --------------------------------------------------

    function _makeError(message, code, rateLimited) {
        const err = new Error(message)
        err.code = code === undefined ? null : code
        err.rateLimited = rateLimited === true
        return err
    }

    // The helper always reports failures as { ok:false, error, code, rateLimited }
    // on stdout, so a non-zero exit still carries a usable message. Fall back to
    // a generic message when stdout is empty/unparseable (e.g. node missing).
    function _errorFromStdout(stdout, fallback) {
        let message = fallback
        let code = null
        let rateLimited = false
        try {
            const body = JSON.parse(String(stdout || "").trim())
            if (body && typeof body === "object") {
                if (typeof body.error === "string" && body.error.length > 0)
                    message = body.error
                if (body.code !== undefined)
                    code = body.code
                rateLimited = body.rateLimited === true
            }
        } catch (e) {
            // Non-JSON output: keep the generic message.
        }
        return root._makeError(message, code, rateLimited)
    }

    // Shared request/parse path. `key` is the array field of a successful
    // result ({ ok:true, stations|results|lines: [...] }).
    function _call(command, args, key, cb) {
        const script = root.scriptPath
        const tag = "oebbTimetable." + command + "." + (++root._seq)
        const argv = ["node", script, command].concat(args)

        Proc.runCommand(tag, argv, function (stdout, exitCode) {
            // The callback may fire after the plugin was reloaded/destroyed, in
            // which case touching `root` throws. Guard the whole body, and make
            // sure a throw from the consumer's callback is never re-reported as
            // a parse error.
            let reported = false
            try {
                if (exitCode !== 0) {
                    reported = true
                    cb(root._errorFromStdout(stdout, "ÖBB helper failed (exit code " + exitCode + ")"))
                    return
                }

                const result = JSON.parse(String(stdout || "").trim())
                if (!result || result.ok !== true) {
                    reported = true
                    const message = (result && typeof result.error === "string" && result.error.length > 0)
                        ? result.error
                        : "ÖBB helper returned an unexpected response"
                    const err = root._makeError(message, result ? result.code : null, result ? result.rateLimited === true : false)
                    cb(err)
                    return
                }

                reported = true
                cb(null, result[key] || [])
            } catch (e) {
                if (!reported) {
                    reported = true
                    cb(e)
                } else {
                    console.warn("[oebb] callback error:", e)
                }
            }
        }, 0, 15000)
    }

    // ---- public API -------------------------------------------------------

    // Fetch departures for one or more stop ids.
    // cb(null, stations[]) where stations = [{ id, departures: [...] }]
    function departures(ids, cb) {
        root._call("departures", ids || [], "stations", cb)
    }

    // Search stops by free-text query. cb(null, results[]) → [{ id, name, type }]
    function locations(query, cb) {
        root._call("locations", [query], "results", cb)
    }

    // List the lines served by a stop. cb(null, lines[]) → [{ name, product }]
    function lines(id, cb) {
        root._call("lines", [id], "lines", cb)
    }

    // Plan a connection between two stop ids. cb(null, journeys[]) where each
    // journey = { departure, plannedDeparture, arrival, plannedArrival, durationMin, transfers, legs:[...] }
    function journeys(fromId, toId, cb) {
        root._call("journeys", [String(fromId), String(toId)], "journeys", cb)
    }
}
