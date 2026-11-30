import QtQuick
import QtQuick.Controls
import qs.Common
import qs.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    // ---- Settings (from OebbTimetableSettings.qml via pluginData) ----
    readonly property var trackedStops: {
        try { return JSON.parse(pluginData.trackedStopsJson || "[]") }
        catch (_) { return [] }
    }
    readonly property int pollMs: Math.max(30000, parseInt(pluginData.pollInterval || "60") * 1000)
    readonly property string mode: pluginData.mode === "connection" ? "connection" : "departures"
    readonly property var connections: {
        try { return JSON.parse(pluginData.connectionsJson || "[]") }
        catch (_) { return [] }
    }

    // Push settings into the singleton whenever they change.
    // All screen instances share the same pluginData so the values are always identical.
    function _pushSettings() {
        OebbTimetableService.configure(trackedStops, pollMs, mode, connections)
    }
    Component.onCompleted: _pushSettings()
    onTrackedStopsChanged: _pushSettings()
    onPollMsChanged: _pushSettings()
    onModeChanged: _pushSettings()
    onConnectionsChanged: _pushSettings()

    // ---- Pill empty state ----
    // In connection mode with no active time window there is nothing to show at
    // all, so the bar pill collapses to zero size.
    readonly property bool _pillEmpty: root.mode === "connection"
        && OebbTimetableService.activeConnection === null

    // ---- Blink state for the "now" indicator ----
    // True while any displayed departure has countdown 0. The 500 ms timer only
    // runs then, so countdown labels don't re-evaluate twice per second otherwise.
    readonly property bool _hasZeroCountdown: {
        const stations = OebbTimetableService.departuresByStation || []
        for (let i = 0; i < stations.length; i++) {
            const lines = stations[i].lines || []
            for (let j = 0; j < lines.length; j++) {
                const deps = lines[j].departures || []
                for (let k = 0; k < deps.length; k++)
                    if (deps[k].countdown === 0) return true
            }
        }
        return false
    }
    property bool _blinkState: false
    Timer {
        interval: 500
        repeat: true
        running: root._hasZeroCountdown || root._hasZeroConnection
        onTriggered: root._blinkState = !root._blinkState
    }
    function countdownText(cd, suffix) {
        if (cd === null || cd === undefined) return "—"
        return cd === 0 ? (root._blinkState ? "* " : " *") : (cd + (suffix !== undefined ? suffix : "′"))
    }

    // ---- Connection (journey) helpers ----
    function connectionCountdown(j) {
        if (!j || !j.departureTs) return null
        return Math.max(0, Math.round((j.departureTs - Date.now()) / 60000))
    }
    readonly property bool _hasZeroConnection: {
        const j = (OebbTimetableService.journeys && OebbTimetableService.journeys.length > 0)
            ? OebbTimetableService.journeys[0] : null
        return j ? root.connectionCountdown(j) === 0 : false
    }
    function connectionPillText(j) {
        if (!j) return ""
        const cd = root.connectionCountdown(j)
        const cdText = (cd === null || cd === undefined) ? ""
            : (cd === 0 ? (root._blinkState ? "* " : " *") : "in " + cd + "′")
        return cdText + " · " + j.departure
    }

    function connectionUrl(j) {
        const active = OebbTimetableService.activeConnection
        if (!j || !j.departureTs || !active || !active.from || !active.to)
            return ""
        const d = new Date(j.departureTs)
        if (isNaN(d.getTime()))
            return ""
        const pad = function (n) { return (n < 10 ? "0" : "") + n }
        const date = pad(d.getDate()) + "." + pad(d.getMonth() + 1) + "." + d.getFullYear()
        const time = pad(d.getHours()) + ":" + pad(d.getMinutes())
        return "https://fahrplan.oebb.at/webapp/?"
            + "S=" + encodeURIComponent(active.from.name || "")
            + "&Z=" + encodeURIComponent(active.to.name || "")
            + "&date=" + date + "&time=" + time + "&timeSel=1"
    }

    function openConnection(j) {
        const url = root.connectionUrl(j)
        if (url)
            Qt.openUrlExternally(url)
    }

    // ---- Helpers ----

    function lineColor(name, product) {
        if (product === "subway" || (name && name.charAt(0) === "U")) {
            switch (name) {
                case "U1": return "#e2001a"
                case "U2": return "#9b2f83"
                case "U3": return "#f47d00"
                case "U4": return "#006f3c"
                case "U6": return "#9b6b34"
                default:   return "#444444"
            }
        }
        if (product === "nationalExpress" || product === "national"
                || product === "interregional")
            return "#e2001a"
        if (product === "regional") return "#00659b"
        if (product === "suburban") return "#24649c"
        if (product === "tram")     return "#cd1518"
        if (product === "bus")      return "#1d5a96"
        if (product === "ferry")    return "#5a6b7a"
        return "#5a6b7a"
    }

    // ---- Inline components ----

    component LineBadge: Rectangle {
        id: badge
        required property string lineName
        property string lineProduct: ""
        property int fontSize: Theme.fontSizeSmall

        readonly property color _bg: root.lineColor(lineName, lineProduct)
        color: _bg
        radius: height / 2
        implicitWidth: _label.implicitWidth + Theme.spacingS
        implicitHeight: _label.implicitHeight + Theme.spacingXS

        StyledText {
            id: _label
            anchors.centerIn: parent
            text: badge.lineName
            color: "white"
            font.pixelSize: badge.fontSize
            font.weight: Font.Bold
        }
    }

    // ---- Bar pills ----

    horizontalBarPill: Component {
        Item {
            id: hpillRoot
            implicitWidth: root._pillEmpty ? 0 : hpill.implicitWidth
            implicitHeight: root._pillEmpty ? 0 : hpill.implicitHeight

            Row {
                id: hpill
                visible: !root._pillEmpty
                spacing: Theme.spacingS

                DankIcon {
                    name: "train"
                    size: Theme.iconSizeSmall
                    color: root.trackedStops.length === 0
                        ? Theme.surfaceVariantText : Theme.surfaceText
                    anchors.verticalCenter: parent.verticalCenter
                }

                Row {
                    visible: root.mode === "connection"
                    spacing: Theme.spacingXS
                    anchors.verticalCenter: parent.verticalCenter
                    readonly property var next: (OebbTimetableService.journeys && OebbTimetableService.journeys.length > 0)
                        ? OebbTimetableService.journeys[0] : null
                    readonly property var firstLeg: next ? ((next.legs || []).find(function(l){ return l && !l.walking }) || null) : null

                    StyledText {
                        visible: !parent.next
                        text: "No route"
                        color: Theme.surfaceVariantText
                        font.pixelSize: Theme.fontSizeMedium
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    LineBadge {
                        visible: !!(parent.next && parent.firstLeg && parent.firstLeg.line)
                        lineName: parent.firstLeg ? parent.firstLeg.line : ""
                        lineProduct: parent.firstLeg ? (parent.firstLeg.product || "") : ""
                        fontSize: Theme.fontSizeSmall
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    StyledText {
                        visible: parent.next
                        text: root.connectionPillText(parent.next)
                        color: Theme.surfaceText
                        font.pixelSize: Theme.fontSizeSmall
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                StyledText {
                    visible: root.mode !== "connection" && root.trackedStops.length === 0
                    text: "No stops"
                    color: Theme.surfaceVariantText
                    font.pixelSize: Theme.fontSizeMedium
                    anchors.verticalCenter: parent.verticalCenter
                }

                Repeater {
                    visible: root.mode !== "connection"
                    model: root.mode === "connection"
                        ? [] : (OebbTimetableService.departuresByStation || [])
                    delegate: Row {
                        id: stationChips
                        required property var modelData
                        required property int index
                        spacing: Theme.spacingXS
                        anchors.verticalCenter: parent ? parent.verticalCenter : undefined

                        // Top 2 lines for this station
                        Repeater {
                            model: modelData.lines ? modelData.lines.slice(0, 2) : []
                            delegate: Row {
                                required property var modelData
                                spacing: Theme.spacingXXS
                                anchors.verticalCenter: parent ? parent.verticalCenter : undefined

                                LineBadge {
                                    lineName: modelData.name
                                    lineProduct: modelData.product || ""
                                    fontSize: Theme.fontSizeSmall
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                StyledText {
                                    text: (modelData.departures && modelData.departures.length > 0)
                                        ? root.countdownText(modelData.departures[0].countdown)
                                        : "—"
                                    color: Theme.surfaceText
                                    font.pixelSize: Theme.fontSizeSmall
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                        }

                        // No departures yet for this station
                        StyledText {
                            visible: !modelData.lines || modelData.lines.length === 0
                            text: modelData.stationName + " —"
                            color: Theme.surfaceVariantText
                            font.pixelSize: Theme.fontSizeSmall
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                }
            }
        }
    }

    verticalBarPill: Component {
        Item {
            id: vpillRoot
            implicitWidth: root._pillEmpty ? 0 : vpill.implicitWidth
            implicitHeight: root._pillEmpty ? 0 : vpill.implicitHeight

            Column {
                id: vpill
                visible: !root._pillEmpty
                spacing: Theme.spacingXXS
                DankIcon {
                    name: "train"
                    size: Theme.iconSizeSmall
                    color: root.trackedStops.length === 0
                        ? Theme.surfaceVariantText : Theme.surfaceText
                    anchors.horizontalCenter: parent.horizontalCenter
                }
                StyledText {
                    text: root.trackedStops.length.toString()
                    color: Theme.surfaceVariantText
                    font.pixelSize: Theme.fontSizeSmall
                    anchors.horizontalCenter: parent.horizontalCenter
                }
            }
        }
    }

    // ---- Popout ----

    popoutContent: Component {
        FocusScope {
            id: contentFocusScope
            width: parent ? parent.width : 0
            implicitHeight: mainContent.implicitHeight
            focus: true

            property var closePopout: null
            property var parentPopout: null

            PopoutComponent {
                id: mainContent
                width: parent.width
                closePopout: contentFocusScope.closePopout
                headerText: "ÖBB Timetable"
                detailsText: ""
                showCloseButton: true

                Flickable {
                    width: parent.width
                    height: Math.min(580, boardCol.implicitHeight)
                    contentHeight: boardCol.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    Column {
                        id: boardCol
                        width: parent.width
                        spacing: Theme.spacingL
                        topPadding: Theme.spacingS
                        bottomPadding: Theme.spacingS

                        // Error banner
                        Rectangle {
                            visible: (OebbTimetableService.lastError || "").length > 0
                            width: boardCol.width
                            height: errText.implicitHeight + Theme.spacingS * 2
                            radius: Theme.cornerRadius
                            color: Qt.rgba(Theme.error.r, Theme.error.g, Theme.error.b, 0.1)
                            border.color: Qt.rgba(Theme.error.r, Theme.error.g, Theme.error.b, 0.3)
                            border.width: 1

                            StyledText {
                                id: errText
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: Theme.spacingS
                                anchors.rightMargin: Theme.spacingS
                                text: OebbTimetableService.lastError || ""
                                color: Theme.error
                                font.pixelSize: Theme.fontSizeSmall
                                wrapMode: Text.WordWrap
                            }
                        }

                        // ---- Departures board ----
                        Column {
                            id: departuresCol
                            visible: root.mode !== "connection"
                            width: boardCol.width
                            spacing: Theme.spacingL

                            // Empty state
                            StyledText {
                                visible: root.trackedStops.length === 0
                                width: departuresCol.width
                                text: "Open Settings → Plugins → ÖBB Timetable to add stops."
                                color: Theme.surfaceVariantText
                                font.pixelSize: Theme.fontSizeSmall
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                            }

                            // One section per tracked station
                            Repeater {
                                model: OebbTimetableService.departuresByStation || []
                                delegate: Column {
                                    required property var modelData
                                    width: departuresCol.width
                                    spacing: Theme.spacingXS

                                    // Station header
                                    Item {
                                        width: departuresCol.width
                                        height: _stationHeader.implicitHeight

                                        Row {
                                            id: _stationHeader
                                            spacing: Theme.spacingXS
                                            anchors.left: parent.left
                                            anchors.leftMargin: Theme.spacingXS
                                            anchors.verticalCenter: parent.verticalCenter

                                            DankIcon {
                                                name: "place"
                                                size: Theme.iconSizeSmall
                                                color: Theme.primary
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                            StyledText {
                                                text: modelData.stationName
                                                color: Theme.primary
                                                font.pixelSize: Theme.fontSizeMedium
                                                font.weight: Font.Bold
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                        }
                                    }

                                    Item {
                                        width: departuresCol.width
                                        height: _noDeps.implicitHeight
                                        visible: !modelData.lines || modelData.lines.length === 0

                                        StyledText {
                                            id: _noDeps
                                            anchors.left: parent.left
                                            anchors.leftMargin: Theme.spacingM
                                            text: "No departures available"
                                            color: Theme.surfaceVariantText
                                            font.pixelSize: Theme.fontSizeSmall
                                        }
                                    }

                                    // Line rows
                                    Repeater {
                                        model: modelData.lines || []
                                        delegate: Item {
                                            id: _lineRow
                                            required property var modelData
                                            readonly property var lineData: modelData
                                            width: departuresCol.width
                                            height: Math.max(36, _towards.implicitHeight + Theme.spacingXS * 2)

                                            LineBadge {
                                                id: _badge
                                                lineName: _lineRow.lineData.name
                                                lineProduct: _lineRow.lineData.product || ""
                                                anchors.left: parent.left
                                                anchors.leftMargin: Theme.spacingM
                                                anchors.verticalCenter: parent.verticalCenter
                                            }

                                            StyledText {
                                                id: _towards
                                                text: _lineRow.lineData.direction || ""
                                                color: Theme.surfaceText
                                                font.pixelSize: Theme.fontSizeSmall
                                                elide: Text.ElideRight
                                                anchors.left: _badge.right
                                                anchors.leftMargin: Theme.spacingS
                                                anchors.right: _countdowns.left
                                                anchors.rightMargin: Theme.spacingS
                                                anchors.verticalCenter: parent.verticalCenter
                                            }

                                            Row {
                                                id: _countdowns
                                                spacing: Theme.spacingXS
                                                anchors.right: parent.right
                                                anchors.rightMargin: Theme.spacingM
                                                anchors.verticalCenter: parent.verticalCenter

                                                Repeater {
                                                    model: (_lineRow.lineData.departures || []).slice(0, 3)
                                                    delegate: StyledText {
                                                        required property var modelData
                                                        required property int index

                                                        readonly property bool lineCancelled:
                                                            _lineRow.lineData.departures
                                                            && _lineRow.lineData.departures.length > 0
                                                            && _lineRow.lineData.departures[0].cancelled

                                                        text: (index > 0 ? "/ " : "")
                                                            + (index === 0 && lineCancelled ? "⚠ " : "")
                                                            + root.countdownText(modelData.countdown, " min")
                                                        color: index === 0
                                                            ? ((lineCancelled || (modelData.countdown != null && modelData.countdown <= 1)) ? Theme.error
                                                                : (modelData.countdown != null && modelData.countdown <= 3) ? Theme.warning
                                                                : Theme.surfaceVariantText)
                                                            : Theme.surfaceVariantText
                                                        font.pixelSize: Theme.fontSizeSmall
                                                        font.weight: index === 0 ? Font.Bold : Font.Normal
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // ---- Connection board ----
                        Column {
                            id: connCol
                            visible: root.mode === "connection"
                            width: boardCol.width
                            spacing: Theme.spacingM

                            // Route summary
                            StyledText {
                                width: connCol.width
                                visible: OebbTimetableService.activeConnection !== null
                                readonly property var active: OebbTimetableService.activeConnection
                                text: (active ? active.from.name : "?")
                                    + "  →  " + (active ? active.to.name : "?")
                                color: Theme.primary
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.Bold
                                elide: Text.ElideRight
                                wrapMode: Text.NoWrap
                            }

                            // Empty state: only when no connection is configured at all.
                            // Configured-but-inactive connections render nothing.
                            StyledText {
                                width: connCol.width
                                visible: OebbTimetableService.connections.length === 0
                                text: "Add a connection in Settings."
                                color: Theme.surfaceVariantText
                                font.pixelSize: Theme.fontSizeSmall
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                            }

                            // Journeys
                            Repeater {
                                model: OebbTimetableService.journeys || []
                                delegate: Column {
                                    id: _journeyRow
                                    required property var modelData
                                    width: connCol.width
                                    spacing: Theme.spacingXS

                                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                                    TapHandler { onTapped: root.openConnection(_journeyRow.modelData) }

                                    Row {
                                        spacing: Theme.spacingXS

                                        StyledText {
                                            text: _journeyRow.modelData.departure || ""
                                            color: _journeyRow.modelData.delayed
                                                ? Theme.warning : Theme.surfaceText
                                            font.pixelSize: Theme.fontSizeMedium
                                            font.weight: Font.Bold
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        StyledText {
                                            text: "→"
                                            color: Theme.surfaceVariantText
                                            font.pixelSize: Theme.fontSizeSmall
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        StyledText {
                                            text: _journeyRow.modelData.arrival || ""
                                            color: Theme.surfaceText
                                            font.pixelSize: Theme.fontSizeMedium
                                            font.weight: Font.Bold
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        StyledText {
                                            text: "· " + (_journeyRow.modelData.durationMin || 0) + " min"
                                            color: Theme.surfaceVariantText
                                            font.pixelSize: Theme.fontSizeSmall
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        StyledText {
                                            text: "· " + ((_journeyRow.modelData.transfers > 0)
                                                ? _journeyRow.modelData.transfers
                                                    + " transfer"
                                                    + (_journeyRow.modelData.transfers > 1 ? "s" : "")
                                                : "direct")
                                            color: Theme.surfaceVariantText
                                            font.pixelSize: Theme.fontSizeSmall
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        DankIcon {
                                            name: "open_in_new"
                                            size: Theme.iconSizeSmall
                                            color: Theme.surfaceVariantText
                                            anchors.verticalCenter: parent.verticalCenter
                                            visible: OebbTimetableService.activeConnection !== null
                                        }
                                    }

                                    // Leg badges (wraps when the journey is long)
                                    Flow {
                                        width: connCol.width
                                        height: childrenRect.height
                                        spacing: Theme.spacingXS

                                        Repeater {
                                            model: _journeyRow.modelData.legs || []
                                            delegate: Row {
                                                required property var modelData
                                                required property int index
                                                readonly property var leg: modelData
                                                spacing: Theme.spacingXXS

                                                StyledText {
                                                    visible: index > 0
                                                    text: "→"
                                                    color: Theme.surfaceVariantText
                                                    font.pixelSize: Theme.fontSizeSmall - 1
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                LineBadge {
                                                    visible: parent.leg && !parent.leg.walking && !!parent.leg.line
                                                    lineName: parent.leg && parent.leg.line ? parent.leg.line : ""
                                                    lineProduct: parent.leg ? (parent.leg.product || "") : ""
                                                    fontSize: Theme.fontSizeSmall - 1
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                StyledText {
                                                    visible: parent.leg && parent.leg.walking
                                                    text: "walk"
                                                    color: Theme.surfaceVariantText
                                                    font.pixelSize: Theme.fontSizeSmall - 1
                                                    font.italic: true
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    popoutWidth: 420
    popoutHeight: 540
}
