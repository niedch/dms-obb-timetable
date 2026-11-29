import QtQuick
import QtQuick.Controls
import qs.Common
import qs.Widgets
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "oebbTimetable"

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

    readonly property bool connectionMode: modeSelector.value === "connection"

    SelectionSetting {
        id: modeSelector
        settingKey: "mode"
        label: "View mode"
        description: "Show departures at tracked stations, or connections between two stations."
        options: [
            { label: "Departures", value: "departures" },
            { label: "Connection", value: "connection" }
        ]
        defaultValue: "departures"
    }

    SelectionSetting {
        settingKey: "pollInterval"
        label: "Poll interval"
        description: "How often to refresh departure times."
        options: [
            { label: "30 seconds",  value: "30" },
            { label: "1 minute",    value: "60" },
            { label: "2 minutes",   value: "120" },
            { label: "5 minutes",   value: "300" }
        ]
        defaultValue: "60"
    }

    StyledText {
        width: parent ? parent.width : 400
        visible: !root.connectionMode
        text: "Tracked Stations"
        font.pixelSize: Theme.fontSizeLarge
        font.weight: Font.Bold
        color: Theme.surfaceText
    }

    StyledText {
        width: parent ? parent.width : 400
        visible: !root.connectionMode
        text: "Search for a station and tap a result to track it. Tap a tracked station to choose which lines and directions to show — no line selected means all lines are tracked."
        color: Theme.surfaceVariantText
        font.pixelSize: Theme.fontSizeSmall
        wrapMode: Text.WordWrap
    }

    Item {
        id: picker
        width: parent ? parent.width : 400
        visible: !root.connectionMode
        implicitHeight: pickerCol.implicitHeight

        property var selectedStations: []
        property string searchText: ""
        property string expandedStation: ""
        property var searchResults: []
        property bool searching: false

        OebbHafasClient {
            id: client
        }

        Timer {
            id: searchTimer
            interval: 300
            repeat: false
            onTriggered: picker.doSearch()
        }

        function loadValue() {
            try {
                picker.selectedStations = JSON.parse(root.loadValue("trackedStopsJson", "[]"))
            } catch (e) {
                picker.selectedStations = []
            }
        }

        function save() {
            root.saveValue("trackedStopsJson", JSON.stringify(picker.selectedStations))
        }

        function trackedEntry(stationName) {
            for (let i = 0; i < picker.selectedStations.length; i++)
                if (picker.selectedStations[i].name === stationName)
                    return picker.selectedStations[i]
            return null
        }

        function addStation(st) {
            if (!st) return
            for (let i = 0; i < picker.selectedStations.length; i++) {
                const existing = picker.selectedStations[i]
                if (existing.id === st.id || existing.name === st.name)
                    return
            }
            const next = picker.selectedStations.slice()
            next.push({ id: st.id, name: st.name, lines: [], directions: {} })
            picker.selectedStations = next
            picker.save()
        }

        function removeStation(name) {
            picker.selectedStations = picker.selectedStations.filter(function(s) {
                return s.name !== name
            })
            if (picker.expandedStation === name)
                picker.expandedStation = ""
            picker.save()
        }

        function toggleLine(stationName, lineName) {
            const next = picker.selectedStations.slice()
            for (let i = 0; i < next.length; i++) {
                if (next[i].name !== stationName) continue
                const lines = (next[i].lines || []).slice()
                const li = lines.indexOf(lineName)
                const dirs = Object.assign({}, next[i].directions || {})
                if (li !== -1) {
                    lines.splice(li, 1)
                    delete dirs[lineName]
                } else {
                    lines.push(lineName)
                }
                next[i] = Object.assign({}, next[i], { lines: lines, directions: dirs })
                break
            }
            picker.selectedStations = next
            picker.save()
        }

        function isLineTracked(stationName, lineName) {
            const e = picker.trackedEntry(stationName)
            return e ? (e.lines || []).indexOf(lineName) !== -1 : false
        }

        // Toggle a direction in/out of the exclusion list for a line.
        function toggleDirection(stationName, lineName, towards) {
            const next = picker.selectedStations.slice()
            for (let i = 0; i < next.length; i++) {
                if (next[i].name !== stationName) continue
                const dirs = Object.assign({}, next[i].directions || {})
                const excl = (dirs[lineName] || []).slice()
                const pos = excl.indexOf(towards)
                if (pos !== -1) excl.splice(pos, 1)   // was excluded → re-include
                else excl.push(towards)               // was included → exclude
                if (excl.length === 0) delete dirs[lineName]
                else dirs[lineName] = excl
                next[i] = Object.assign({}, next[i], { directions: dirs })
                break
            }
            picker.selectedStations = next
            picker.save()
        }

        // Returns true if a direction is currently included (not excluded) for a line
        function isDirActive(stationName, lineName, towards) {
            const e = picker.trackedEntry(stationName)
            if (!e) return true
            const excl = (e.directions || {})[lineName]
            if (!excl) return true
            return excl.indexOf(towards) === -1
        }

        function availableLines(stationName) {
            const known = OebbTimetableService.knownLines || ({})
            return known[stationName] || []
        }

        function availableDirections(stationName, lineName) {
            const known = OebbTimetableService.knownDirections || ({})
            return (known[stationName] || ({}))[lineName] || []
        }

        function doSearch() {
            const q = picker.searchText.trim()
            if (q.length < 2) {
                picker.searching = false
                picker.searchResults = []
                return
            }
            picker.searching = true
            try {
                client.locations(q, function(err, results) {
                    try {
                        if (!picker) return
                        // Ignore responses for a query the user has already changed.
                        if (picker.searchText.trim() !== q) return
                        picker.searching = false
                        picker.searchResults = err ? [] : (results || [])
                    } catch (e) {
                        // picker was destroyed while the request was in flight
                    }
                })
            } catch (e) {
                picker.searching = false
                picker.searchResults = []
            }
        }

        Component.onCompleted: picker.loadValue()

        Column {
            id: pickerCol
            width: parent.width
            spacing: Theme.spacingXS

            // ---- Tracked stations ----
            Repeater {
                model: picker.selectedStations
                delegate: Column {
                    id: _trackedItem
                    required property var modelData
                    readonly property var station: modelData
                    readonly property bool expanded: picker.expandedStation === station.name

                    width: pickerCol.width
                    spacing: Theme.spacingXXS

                    Rectangle {
                        width: _trackedItem.width
                        implicitHeight: Math.max(40, _nameRow.implicitHeight + Theme.spacingS * 2)
                        radius: Theme.cornerRadius
                        color: Theme.surfaceContainerHigh

                        MouseArea {
                            anchors.fill: parent
                            anchors.rightMargin: 40
                            cursorShape: Qt.PointingHandCursor
                            onClicked: picker.expandedStation =
                                _trackedItem.expanded ? "" : _trackedItem.station.name
                        }

                        Flow {
                            id: _nameRow
                            anchors.left: parent.left
                            anchors.right: _removeBtn.left
                            anchors.leftMargin: Theme.spacingM
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Theme.spacingXS

                            StyledText {
                                text: _trackedItem.station.name
                                color: Theme.surfaceText
                                font.pixelSize: Theme.fontSizeSmall
                                font.weight: Font.Medium
                            }

                            // No explicit line filter → every line is tracked
                            StyledText {
                                visible: !_trackedItem.station.lines || _trackedItem.station.lines.length === 0
                                text: "All lines"
                                color: Theme.surfaceVariantText
                                font.pixelSize: Theme.fontSizeSmall - 1
                                font.italic: true
                            }

                            Repeater {
                                model: _trackedItem.station.lines || []
                                delegate: Rectangle {
                                    required property string modelData
                                    readonly property string lineName: modelData

                                    color: root.lineColor(lineName, "")
                                    radius: height / 2
                                    implicitWidth: _bt.implicitWidth + Theme.spacingS
                                    implicitHeight: _bt.implicitHeight + Theme.spacingXS

                                    StyledText {
                                        id: _bt
                                        anchors.centerIn: parent
                                        text: parent.lineName
                                        color: "white"
                                        font.pixelSize: Theme.fontSizeSmall - 1
                                        font.weight: Font.Bold
                                    }
                                }
                            }
                        }

                        Rectangle {
                            id: _removeBtn
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            width: 28; height: 28; radius: width / 2
                            color: _rmMouse.containsMouse ? Theme.errorHover : "transparent"
                            DankIcon { name: "close"; size: Theme.iconSizeSmall; color: Theme.error; anchors.centerIn: parent }
                            MouseArea {
                                id: _rmMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: picker.removeStation(_trackedItem.station.name)
                            }
                        }
                    }

                    // Expanded editor: line toggles + direction picker per line
                    Rectangle {
                        visible: _trackedItem.expanded
                        width: _trackedItem.width
                        implicitHeight: _editCol.implicitHeight + Theme.spacingM * 2
                        color: Theme.primaryBackground
                        radius: Theme.cornerRadius

                        Column {
                            id: _editCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Theme.spacingM
                            spacing: Theme.spacingS

                            StyledText {
                                width: _editCol.width
                                visible: picker.availableLines(_trackedItem.station.name).length === 0
                                text: "Line data will appear here after the first refresh."
                                color: Theme.surfaceVariantText
                                font.pixelSize: Theme.fontSizeSmall - 1
                                wrapMode: Text.WordWrap
                            }

                            StyledText {
                                width: _editCol.width
                                visible: picker.availableLines(_trackedItem.station.name).length > 0
                                    && (!_trackedItem.station.lines || _trackedItem.station.lines.length === 0)
                                text: "All lines tracked. Tap a line to show only selected lines."
                                color: Theme.surfaceVariantText
                                font.pixelSize: Theme.fontSizeSmall - 1
                                wrapMode: Text.WordWrap
                            }

                            // One row per available line: [badge toggle]  [dir chip] [dir chip] …
                            Repeater {
                                model: picker.availableLines(_trackedItem.station.name)
                                delegate: Flow {
                                    id: _lineRow
                                    required property string modelData
                                    readonly property string lineName: modelData
                                    readonly property bool tracked:
                                        picker.isLineTracked(_trackedItem.station.name, lineName)
                                    readonly property var availDirs:
                                        picker.availableDirections(_trackedItem.station.name, lineName)

                                    width: _editCol.width
                                    spacing: Theme.spacingS

                                    // Line badge — acts as the toggle
                                    Rectangle {
                                        color: _lineRow.tracked ? root.lineColor(_lineRow.lineName, "")
                                                                : Theme.surfaceContainerHighest
                                        radius: height / 2
                                        implicitWidth: _lt.implicitWidth + Theme.spacingM
                                        implicitHeight: _lt.implicitHeight + Theme.spacingS
                                        border.color: _lineRow.tracked ? "transparent"
                                                                       : Theme.outline
                                        border.width: 1
                                        StyledText {
                                            id: _lt
                                            anchors.centerIn: parent
                                            text: _lineRow.lineName
                                            color: _lineRow.tracked ? "white" : Theme.surfaceVariantText
                                            font.pixelSize: Theme.fontSizeSmall
                                            font.weight: Font.Bold
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: picker.toggleLine(
                                                _trackedItem.station.name, _lineRow.lineName)
                                        }
                                    }

                                    // Direction chips — only shown when the line is explicitly tracked
                                    Repeater {
                                        model: _lineRow.tracked ? _lineRow.availDirs : []
                                        delegate: Rectangle {
                                            id: _dirChip
                                            required property string modelData
                                            readonly property string towards: modelData
                                            readonly property bool active:
                                                picker.isDirActive(_trackedItem.station.name,
                                                                   _lineRow.lineName, towards)

                                            color: active ? Theme.primary : Theme.surfaceContainerHighest
                                            radius: height / 2
                                            implicitWidth: _dct.implicitWidth + Theme.spacingM
                                            implicitHeight: _dct.implicitHeight + Theme.spacingS
                                            border.color: active ? "transparent" : Theme.outline
                                            border.width: 1
                                            StyledText {
                                                id: _dct
                                                anchors.centerIn: parent
                                                width: Math.min(implicitWidth, _editCol.width - Theme.spacingM * 3)
                                                text: _dirChip.towards
                                                elide: Text.ElideRight
                                                wrapMode: Text.NoWrap
                                                color: _dirChip.active ? Theme.primaryText : Theme.surfaceVariantText
                                                font.pixelSize: Theme.fontSizeSmall - 1
                                            }
                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: picker.toggleDirection(
                                                    _trackedItem.station.name,
                                                    _lineRow.lineName,
                                                    _dirChip.towards)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ---- Search field ----
            DankTextField {
                id: _searchField
                width: pickerCol.width
                placeholderText: "Search station..."
                leftIconName: "search"
                showClearButton: true
                onTextEdited: {
                    picker.searchText = text
                    picker.expandedStation = ""
                    searchTimer.restart()
                }
            }

            // ---- Search state ----
            StyledText {
                visible: picker.searching
                width: pickerCol.width
                text: "Searching…"
                color: Theme.surfaceVariantText
                font.pixelSize: Theme.fontSizeSmall
                horizontalAlignment: Text.AlignHCenter
            }

            // ---- Search results ----
            Repeater {
                model: picker.searchResults
                delegate: Rectangle {
                    id: _searchResult
                    required property var modelData
                    readonly property var stationData: modelData
                    readonly property bool hasTracked:
                        picker.trackedEntry(stationData.name) !== null

                    width: pickerCol.width
                    implicitHeight: Math.max(38, _resRow.implicitHeight + Theme.spacingXS * 2)
                    radius: Theme.cornerRadius
                    color: _resMouse.containsMouse ? Theme.surfaceHover : "transparent"

                    Row {
                        id: _resRow
                        anchors.left: parent.left
                        anchors.right: _addIcon.left
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: Theme.spacingS
                        anchors.rightMargin: Theme.spacingS
                        spacing: Theme.spacingS

                        DankIcon {
                            visible: _searchResult.hasTracked
                            name: "check_circle"
                            size: Theme.iconSizeSmall
                            color: Theme.primary
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        StyledText {
                            width: Math.min(implicitWidth, _searchResult.width - Theme.spacingM * 3)
                            text: _searchResult.stationData.name
                            color: _searchResult.hasTracked ? Theme.primary : Theme.surfaceText
                            font.pixelSize: Theme.fontSizeSmall
                            elide: Text.ElideRight
                            wrapMode: Text.NoWrap
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    DankIcon {
                        id: _addIcon
                        anchors.right: parent.right
                        anchors.rightMargin: Theme.spacingM
                        anchors.verticalCenter: parent.verticalCenter
                        name: _searchResult.hasTracked ? "check" : "add"
                        size: Theme.iconSizeSmall
                        color: _searchResult.hasTracked ? Theme.primary : Theme.surfaceVariantText
                    }

                    MouseArea {
                        id: _resMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            picker.addStation(_searchResult.stationData)
                            searchTimer.stop()
                            const p = picker
                            const sf = _searchField
                            Qt.callLater(function() {
                                p.searchText = ""
                                p.searchResults = []
                                p.searching = false
                                sf.text = ""
                            })
                        }
                    }
                }
            }

            StyledText {
                visible: !picker.searching && picker.searchText.trim().length >= 2
                    && picker.searchResults.length === 0
                width: pickerCol.width
                text: "No stations found"
                color: Theme.surfaceVariantText
                font.pixelSize: Theme.fontSizeSmall
                horizontalAlignment: Text.AlignHCenter
            }

            StyledText {
                visible: picker.searchText.trim().length < 2
                width: pickerCol.width
                text: "Type at least 2 characters to search"
                color: Theme.surfaceVariantText
                font.pixelSize: Theme.fontSizeSmall
                horizontalAlignment: Text.AlignHCenter
            }
        }
    }

    // ---- Connection mode ----

    Column {
        id: connectionSection
        width: parent ? parent.width : 400
        visible: root.connectionMode
        spacing: Theme.spacingM

        StyledText {
            width: connectionSection.width
            text: "Connection"
            font.pixelSize: Theme.fontSizeLarge
            font.weight: Font.Bold
            color: Theme.surfaceText
        }

        StyledText {
            width: connectionSection.width
            text: "Pick a From and a To station to show the next connections between them."
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
            wrapMode: Text.WordWrap
        }

        ConnectionPointPicker {
            label: "From"
            storageKey: "fromStationJson"
        }
        ConnectionPointPicker {
            label: "To"
            storageKey: "toStationJson"
        }
    }

    component ConnectionPointPicker: Column {
        id: pointPicker
        property string label: ""
        property var value: null
        property string storageKey: ""
        property string searchText: ""
        property var searchResults: []
        property bool searching: false

        width: parent ? parent.width : 400
        spacing: Theme.spacingXS

        OebbHafasClient {
            id: pointClient
        }

        Timer {
            id: pointSearchTimer
            interval: 300
            repeat: false
            onTriggered: pointPicker.doSearch()
        }

        function loadStored() {
            try {
                pointPicker.value = JSON.parse(root.loadValue(storageKey, "null") || "null")
            } catch (e) {
                pointPicker.value = null
            }
        }

        function doSearch() {
            const q = pointPicker.searchText.trim()
            if (q.length < 2) {
                pointPicker.searching = false
                pointPicker.searchResults = []
                return
            }
            pointPicker.searching = true
            try {
                pointClient.locations(q, function(err, results) {
                    try {
                        if (!pointPicker) return
                        // Ignore responses for a query the user has already changed.
                        if (pointPicker.searchText.trim() !== q) return
                        pointPicker.searching = false
                        pointPicker.searchResults = err ? [] : (results || [])
                    } catch (e) {
                        // pointPicker was destroyed while the request was in flight
                    }
                })
            } catch (e) {
                pointPicker.searching = false
                pointPicker.searchResults = []
            }
        }

        function choose(result) {
            if (!result) return
            const picked = { id: result.id, name: result.name }
            pointPicker.value = picked
            root.saveValue(storageKey, JSON.stringify(picked))
            pointSearchTimer.stop()
            pointPicker.searchText = ""
            pointPicker.searchResults = []
            pointPicker.searching = false
            pointField.text = ""
        }

        function clearValue() {
            pointPicker.value = null
            root.saveValue(storageKey, "null")
        }

        Component.onCompleted: pointPicker.loadStored()

        // The settings host assigns pluginService after the children are built,
        // so reload once it becomes available and whenever stored data changes.
        readonly property bool settingsReady: root.pluginService !== null
        onSettingsReadyChanged: {
            if (settingsReady)
                pointPicker.loadStored()
        }

        Connections {
            target: root.pluginService
            function onPluginDataChanged(changedPluginId) {
                if (changedPluginId === root.pluginId)
                    pointPicker.loadStored()
            }
        }

        StyledText {
            width: pointPicker.width
            text: pointPicker.label
            color: Theme.surfaceText
            font.pixelSize: Theme.fontSizeSmall
            font.weight: Font.Bold
        }

        // Currently selected station
        Rectangle {
            width: pointPicker.width
            implicitHeight: Math.max(38, _selectedRow.implicitHeight + Theme.spacingXS * 2)
            radius: Theme.cornerRadius
            color: Theme.surfaceContainerHigh

            Row {
                id: _selectedRow
                anchors.left: parent.left
                anchors.right: _clearBtn.left
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Theme.spacingM
                anchors.rightMargin: Theme.spacingS
                spacing: Theme.spacingS

                DankIcon {
                    name: "place"
                    size: Theme.iconSizeSmall
                    color: pointPicker.value ? Theme.primary : Theme.surfaceVariantText
                    anchors.verticalCenter: parent.verticalCenter
                }
                StyledText {
                    width: Math.min(implicitWidth, pointPicker.width - Theme.spacingM * 3)
                    text: pointPicker.value && pointPicker.value.name
                        ? pointPicker.value.name : "Not set"
                    color: pointPicker.value ? Theme.surfaceText : Theme.surfaceVariantText
                    font.pixelSize: Theme.fontSizeSmall
                    elide: Text.ElideRight
                    wrapMode: Text.NoWrap
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Rectangle {
                id: _clearBtn
                visible: pointPicker.value !== null
                anchors.right: parent.right
                anchors.rightMargin: Theme.spacingS
                anchors.verticalCenter: parent.verticalCenter
                width: 28; height: 28; radius: width / 2
                color: _clearMouse.containsMouse ? Theme.errorHover : "transparent"
                DankIcon {
                    name: "close"
                    size: Theme.iconSizeSmall
                    color: Theme.error
                    anchors.centerIn: parent
                }
                MouseArea {
                    id: _clearMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: pointPicker.clearValue()
                }
            }
        }

        DankTextField {
            id: pointField
            width: pointPicker.width
            placeholderText: "Search station..."
            leftIconName: "search"
            showClearButton: true
            onTextEdited: {
                pointPicker.searchText = text
                pointSearchTimer.restart()
            }
        }

        StyledText {
            visible: pointPicker.searching
            width: pointPicker.width
            text: "Searching…"
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
            horizontalAlignment: Text.AlignHCenter
        }

        Repeater {
            model: pointPicker.searchResults
            delegate: Rectangle {
                id: _pointResult
                required property var modelData
                readonly property var stationData: modelData

                width: pointPicker.width
                implicitHeight: Math.max(38, _pointRow.implicitHeight + Theme.spacingXS * 2)
                radius: Theme.cornerRadius
                color: _pointMouse.containsMouse ? Theme.surfaceHover : "transparent"

                Row {
                    id: _pointRow
                    anchors.left: parent.left
                    anchors.right: _pointAddIcon.left
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: Theme.spacingS
                    anchors.rightMargin: Theme.spacingS
                    spacing: Theme.spacingS

                    StyledText {
                        width: Math.min(implicitWidth, _pointResult.width - Theme.spacingM * 3)
                        text: _pointResult.stationData.name
                        color: Theme.surfaceText
                        font.pixelSize: Theme.fontSizeSmall
                        elide: Text.ElideRight
                        wrapMode: Text.NoWrap
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                DankIcon {
                    id: _pointAddIcon
                    anchors.right: parent.right
                    anchors.rightMargin: Theme.spacingM
                    anchors.verticalCenter: parent.verticalCenter
                    name: "add"
                    size: Theme.iconSizeSmall
                    color: Theme.surfaceVariantText
                }

                MouseArea {
                    id: _pointMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: pointPicker.choose(_pointResult.stationData)
                }
            }
        }

        StyledText {
            visible: !pointPicker.searching && pointPicker.searchText.trim().length >= 2
                && pointPicker.searchResults.length === 0
            width: pointPicker.width
            text: "No stations found"
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
            horizontalAlignment: Text.AlignHCenter
        }
    }
}
