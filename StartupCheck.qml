import QtQuick
import qs.Common
import qs.Services

// Blocks activation unless Node.js and the oebb-hafas dependency are available.
QtObject {
    function check(done) {
        const base = PluginService.getPluginPath("oebbTimetable")
        if (!base) {
            done({ title: "ÖBB Timetable not found", details: "The plugin directory could not be resolved." })
            return
        }
        const helper = base + "/helper/oebb.bundle.mjs"
        Proc.runCommand("oebbTimetable.depCheck", ["node", helper, "health"], function (stdout, exitCode) {
            if (exitCode === 0) {
                done(null)
                return
            }
            done({
                title: "Node.js required",
                details: "This plugin needs Node.js on your PATH."
            })
        }, 0, 15000)
    }
}
