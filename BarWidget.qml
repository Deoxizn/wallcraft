import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Bar icon + settings panel for the folder-backed background service.
//
// The widget exists mainly so the settings have somewhere to live: shell.json
// plugin settings can only be persisted through `setBarWidget`, which targets
// entries in bar.layout.*. Everything here writes through that IPC rather than
// touching shell.json, so the shell stays the only writer.
//
// The service reads the same entry from shell.json, so a saved change reaches
// the wallpaper without a restart.
Panel {
  id: root
  moduleName: "pizza.dirty.wallcraft"
  ipcTarget: "pizza.dirty.wallcraft"
  manageIpc: false

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property bool perDisplay: setting("perDisplay", true) === true
  readonly property int intervalSec: Math.max(0, Number(setting("intervalSec", 0)) || 0)
  readonly property bool shuffleOnWake: setting("shuffleOnWake", false) === true
  readonly property bool autoTheme: setting("autoTheme", false) === true
  readonly property string primaryDisplay: String(setting("primaryDisplay", "")).trim()
  readonly property string themeMode: String(setting("themeMode", "dark")) === "light" ? "light" : "dark"

  readonly property string autoDisplayLabel: "Automatic (first display)"

  // ---------------------------------------------------- per-display config

  readonly property bool perDisplayConfig: setting("perDisplayConfig", false) === true
  readonly property var displayConfig: setting("displayConfig", null)

  // Which display's settings the panel is showing. Empty means the shared
  // "all" entry, which is also what every display reads when the per-display
  // toggle is off.
  property string editing: ""

  // Must resolve exactly as editingTabLabel() does. `editing` stays empty until
  // a display tab is actually clicked, and falling back to "all" here while the
  // tab row already highlights the first display meant that a change made
  // before any click landed on the shared entry rather than on the display
  // shown as selected: the setting saved, the panel updated to match, and
  // nothing happened on screen.
  readonly property string editingKey: {
    if (!perDisplayConfig) return "all"
    var tabs = displayTabs()
    if (editing !== "" && tabs.indexOf(editing) !== -1) return editing
    return tabs.length ? tabs[0] : "all"
  }

  // The same resolution the service performs, so the panel shows what is
  // actually in effect rather than what was last typed. Legacy top-level
  // folder/recursive are the fallback, which is what makes an older settings
  // file open correctly instead of looking empty.
  function configFor(key) {
    var dc = displayConfig
    var c = (dc && typeof dc === "object" && dc[key] && typeof dc[key] === "object") ? dc[key] : null
    if (!c && dc && dc.all && typeof dc.all === "object") c = dc.all
    var pick = function(k, legacy) {
      return (c && c[k] !== undefined && c[k] !== null) ? c[k] : legacy
    }
    var mode = String(pick("mode", "shuffle"))
    var scaling = String(pick("scaling", "zoom"))
    return {
      folder: String(pick("folder", setting("folder", ""))),
      recursive: pick("recursive", setting("recursive", true)) === true,
      mode: mode === "single" ? "single" : "shuffle",
      pinned: String(pick("pinned", "")),
      scaling: ["zoom", "fitHeight", "fitWidth", "stretch", "actual"].indexOf(scaling) !== -1 ? scaling : "zoom",
      locked: pick("locked", false) === true
    }
  }

  readonly property var current: configFor(editingKey)

  // Home, expanded the same way the service expands it. The widget used to
  // hand a literal "~/..." to find(1) inside a quoted argument, where the
  // shell never expands it, so a typed ~/Pictures folder shuffled fine (the
  // service expands it) while the thumbnail picker came up empty.
  readonly property string homeDir: Quickshell.env("HOME")

  function expandHome(path, home) {
    var base = home || homeDir
    path = String(path || "").trim()
    if (path === "~") return base
    if (path.indexOf("~/") === 0) return base + path.substring(1)
    if (path !== "" && path.indexOf("/") !== 0) return base + "/" + path
    return path
  }

  // What this display is actually showing right now, from the service's
  // status reply. Used to pin the current image when switching to Single,
  // instead of leaving pinned empty (which is why a shuffle-then-single
  // image vanished on the next shell restart: nothing had been saved).
  function currentShown() {
    // Only this display's own pick: falling back to the first non-empty
    // screen pinned another monitor's image onto this one (e.g. DP-4's
    // wallpaper pinned to HDMI-A-2 when HDMI had no pick yet).
    var key = editingKey
    if (screenPicks && screenPicks[key]) return String(screenPicks[key])
    return ""
  }

  function pinCurrent() {
    // Only when a folder is actually set: pinning a theme background by
    // accident would make Single stick to an image outside the folder.
    if (String(current.folder || "").trim() === "") return ""
    var shown = currentShown()
    // Never pin a video: single mode cannot display one in the panel, so
    // the pin would freeze the HWE video in place (Fix 4) and the display
    // would go black on the next rescan. The button hides for videos too.
    if (shown === "" || root.isVideoPath(shown)) return ""
    root.persistDisplay("pinned", shown)
    return shown
  }

  // Pending whole-object shadow, see persistDisplayChanges.
  property var _pendingDisplayConfig: null

  // Writes the whole displayConfig back, because setBarWidget replaces a key
  // rather than merging into it. Seeding from the resolved config also folds
  // any legacy top-level settings into the new shape on the first edit, which
  // is the only migration this needs.
  function persistDisplay(key, value) {
    var changes = ({})
    changes[key] = value
    persistDisplayChanges(changes)
  }

  // Atomic multi-key version of persistDisplay. Two sequential
  // persistDisplay calls are NOT atomic: each builds its snapshot from the
  // panel's last-known displayConfig, and saves land asynchronously, so the
  // second snapshot is built before the first has landed and overwrites it.
  // That is what made Single latch back to Shuffle: switching to Single
  // saved mode=single, then pinCurrent() saved pinned=... from the stale
  // pre-click snapshot (mode=shuffle), and the pin save overwrote the mode
  // save. Once any display had a shown image to pin, every Single click was
  // undone by its own follow-up save, on both monitors.
  // The shadow keeps every queued edit: a later call builds on the pending
  // snapshot instead of the stale settings, so mode+pinned land together.
  // It clears once the settings catch up (onDisplayConfigChanged).
  function persistDisplayChanges(changes) {
    var dc = ({})
    var existing = _pendingDisplayConfig || displayConfig
    if (existing && typeof existing === "object") {
      for (var k in existing) {
        if (existing[k] && typeof existing[k] === "object") {
          var copy = ({})
          for (var f in existing[k]) copy[f] = existing[k][f]
          dc[k] = copy
        }
      }
    }
    if (!dc[editingKey]) dc[editingKey] = configFor(editingKey)
    for (var key in changes) dc[editingKey][key] = changes[key]
    _pendingDisplayConfig = JSON.parse(JSON.stringify(dc))
    persist("displayConfig", dc)
  }

  readonly property var scalingOptions: [
    { key: "zoom", label: "Zoom" },
    { key: "fitHeight", label: "Fit ↕" },
    { key: "fitWidth", label: "Fit ↔" },
    { key: "stretch", label: "Stretch" },
    { key: "actual", label: "Actual" }
  ]

  function scalingLabels() {
    var out = []
    for (var i = 0; i < scalingOptions.length; i++) out.push(scalingOptions[i].label)
    return out
  }

  function scalingLabelFor(key) {
    for (var i = 0; i < scalingOptions.length; i++)
      if (scalingOptions[i].key === key) return scalingOptions[i].label
    return "Zoom"
  }

  function scalingKeyFor(label) {
    for (var i = 0; i < scalingOptions.length; i++)
      if (scalingOptions[i].label === label) return scalingOptions[i].key
    return "zoom"
  }

  // Primary first, so the display driving the theme reads as the default.
  function displayTabs() {
    var out = []
    var primary = resolvedPrimary
    if (primary !== "" && displays.indexOf(primary) !== -1) out.push(primary)
    for (var i = 0; i < displays.length; i++)
      if (String(displays[i]) !== primary) out.push(String(displays[i]))
    return out
  }

  function displayTabLabels() {
    var tabs = displayTabs()
    var out = []
    for (var i = 0; i < tabs.length; i++)
      out.push(tabs[i] === resolvedPrimary ? "★ " + tabs[i] : tabs[i])
    return out
  }

  function tabLabelToDisplay(label) {
    return String(label).replace(/^★ /, "")
  }

  // Which group of settings is on show.
  property string tab: "displays"

  function tabLabel() {
    if (tab === "shuffling") return "Shuffling"
    if (tab === "theme") return "Theme"
    return "Displays"
  }

  function editingTabLabel() {
    var tabs = displayTabs()
    var name = editing !== "" && tabs.indexOf(editing) !== -1 ? editing : (tabs.length ? tabs[0] : "")
    return name === resolvedPrimary ? "★ " + name : name
  }

  // ------------------------------------------------------------- the picker

  property var pickerImages: []

  // Listed by the widget rather than taken from the service's pool: the pool
  // holds only what the *service* is configured to use, and the picker has to
  // show the folder being edited, which may be a different display's.
  function loadPicker() {
    var folder = expandHome(String(current.folder || ""))
    if (folder === "" || pickerProc.running) { pickerImages = []; return }
    pickerProc.command = ["bash", "-c",
      "find -L " + Util.shellQuote(folder) + (current.recursive ? "" : " -maxdepth 1") +
      " -type f \\( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.gif'" +
      " -o -iname '*.bmp' -o -iname '*.webp' -o -iname '*.mp4' -o -iname '*.m4v'" +
      " -o -iname '*.mov' -o -iname '*.webm' -o -iname '*.mkv' -o -iname '*.avi' \\) 2>/dev/null | sort | head -500"]
    pickerProc.running = true
  }

  Process {
    id: pickerProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.pickerImages = String(text || "").split("\n").filter(function(p) { return p !== "" })
      }
    }
  }

  // Video thumbnails: first frame, cached on disk. The picker delegate is a
  // plain Image, which cannot decode video, so video cells were blank.
  // bin/wallcraft-video-thumb prints the cached thumbnail path
  // (generating it on first sight) or nothing on failure, and the cell
  // stays blank exactly as before.
  LocalPath {
    id: localPath
  }

  readonly property string videoThumbScript: localPath.fromUrl(Qt.resolvedUrl("bin/wallcraft-video-thumb"))

  // Same extension list as the service's isVideoPath (Background.qml);
  // the widget cannot call the service's function, so the one-liner is
  // duplicated here rather than shared.
  function isVideoPath(path) {
    return /\.(mp4|m4v|mov|webm|mkv|avi)$/i.test(String(path || ""))
  }

  // The picker shows the folder of whichever display is being edited, so it
  // has to reload when either changes -- not only when single mode is chosen.
  // Guarded: both fire while the component is still being built, before the
  // `current` binding has produced anything to read.
  onEditingChanged: if (current && current.mode === "single") loadPicker()
  onDisplayConfigChanged: {
    if (_pendingDisplayConfig && JSON.stringify(displayConfig) === JSON.stringify(_pendingDisplayConfig)) _pendingDisplayConfig = null
    if (current && current.mode === "single") loadPicker()
  }

  // Reported by the service, so the picker lists the outputs it will actually
  // choose between rather than the bar's own view of them.
  property var displays: []
  property string resolvedPrimary: ""

  // -1 until the check has run, so the warning below is not shown in the moment
  // before we know either way.
  property int matugenPresent: -1

  function displayOptions() {
    var out = [autoDisplayLabel]
    for (var i = 0; i < displays.length; i++) out.push(String(displays[i]))
    return out
  }

  function displayValue() {
    return primaryDisplay === "" ? autoDisplayLabel : primaryDisplay
  }

  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: Style.font.family

  property int poolSize: -1
  property var screenPicks: ({})
  property var nextPicks: ({})

  property int skipped: 0
  readonly property string version: serviceVersion.version
  readonly property string wakeDescription: wakeDetails.text

  ServiceVersion {
    id: serviceVersion
    shell: bar ? bar.shell : null
    moduleName: root.moduleName
  }

  WakeDescription {
    id: wakeDetails
    backgroundStatusParsed: root.backgroundStatusParsed
    wakeSourcesReady: root.wakeSourcesReady
  }

  property bool backgroundStatusParsed: false
  property bool wakeSourcesReady: true

  // Which display keys are in play. Before the service has reported its
  // outputs -- and whenever displays share one configuration -- that is the
  // single "all" entry.
  function displayKeysInUse() {
    if (!perDisplayConfig || !displays.length) return ["all"]
    var out = []
    for (var i = 0; i < displays.length; i++) out.push(String(displays[i]))
    return out
  }

  // Whether there is a next image to fetch at all. A display in single mode
  // keeps its pinned image, so with every display pinned -- or with no folder
  // set -- the button would do nothing and is hidden instead.
  readonly property bool canAdvance: {
    var keys = displayKeysInUse()
    for (var i = 0; i < keys.length; i++) {
      var c = configFor(keys[i])
      if (c.mode === "shuffle" && String(c.folder).trim() !== "") return true
    }
    return false
  }

  readonly property bool anyFolderSet: {
    var keys = displayKeysInUse()
    for (var i = 0; i < keys.length; i++)
      if (String(configFor(keys[i]).folder).trim() !== "") return true
    return false
  }

  // Sorted, because the service reports its outputs in whatever order
  // Quickshell hands them over and a card that reorders itself between
  // restarts is hard to read.
  readonly property var nextEntries: {
    var names = []
    for (var n in nextPicks) names.push(n)
    names.sort()
    var out = []
    for (var i = 0; i < names.length; i++) {
      var p = String(nextPicks[names[i]] || "")
      if (p === "") continue
      out.push({ screen: names[i], path: p, file: p.substring(p.lastIndexOf("/") + 1) })
    }
    return out
  }

  readonly property string previewTitle: "wallcraft" + (version === "" ? "" : " v" + version)

  // Only when there is nothing to list; otherwise the images speak for
  // themselves.
  readonly property string previewNote: {
    if (!canAdvance)
      return anyFolderSet
        ? "Every display is pinned to one image."
        : "Using the current theme's backgrounds."
    if (!nextEntries.length) return "No images to deal yet."
    return ""
  }

  readonly property string statusLine: {
    if (current.folder === "") return "No folder set — using the current theme's backgrounds."
    if (poolSize < 0) return "Scanning…"
    if (poolSize === 0)
      return skipped > 0
        ? "No usable images — " + skipped + (skipped === 1 ? " file" : " files")
          + " could not be decoded."
        : "No images found in that folder."
    var line = poolSize + (poolSize === 1 ? " image" : " images") + " found."
    if (skipped > 0)
      line += " " + skipped + (skipped === 1 ? " image was" : " images were")
        + " skipped as undecodable; rescan to retry."
    return line
  }

  // ------------------------------------------------------------- persistence

  property var _saveQueue: []

  function persist(key, value) {
    _saveQueue = _saveQueue.concat([[key, value]])
    drainSaves()
  }

  function drainSaves() {
    if (saveProc.running || !_saveQueue.length) return
    var job = _saveQueue[0]
    _saveQueue = _saveQueue.slice(1)
    saveProc.command = ["hexciri-shell", "shell", "setBarWidget",
      root.moduleName, String(job[0]), JSON.stringify(job[1]), "{}"]
    saveProc.running = true
  }

  Process {
    id: saveProc
    onExited: function(code, status) {
      if (code !== 0) console.warn("wallcraft: failed to save setting (exit " + code + ")")
      root.drainSaves()
      if (!root._saveQueue.length) refreshTimer.restart()
    }
  }

  // ------------------------------------------------------------------ status

  // quiet leaves poolSize alone: the hover refresh below runs behind an open
  // panel, and resetting it there would flash "Scanning…" over a count that
  // was already correct.
  function refreshStatus(quiet) {
    if (statusProc.running) return
    if (quiet !== true) root.poolSize = -1
    statusProc.running = true
  }

  // No -q here: the hexciri-shell wrapper's quiet mode suppresses stdout
  // entirely, so the reply would arrive as an empty string and parse into a
  // poolSize of 0 — the panel would report "no images found" for a folder
  // that had just scanned hundreds. Quiet mode is only right for the
  // fire-and-forget calls below, whose output nobody reads.
  Process {
    id: statusProc
    command: ["hexciri-shell", "background", "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (raw === "") return
        var data = null
        try { data = JSON.parse(raw) } catch (e) { return }
        if (!data || data.poolSize === undefined) return
        root.poolSize = Number(data.poolSize)
        root.skipped = Number(data.skipped || 0)
        root.screenPicks = data.screens || ({})
        root.nextPicks = data.next || ({})
        root.displays = Array.isArray(data.displays) ? data.displays : []
        root.resolvedPrimary = String(data.primaryDisplay || "")
        root.wakeSourcesReady = data.wakeSourcesReady === true
        root.backgroundStatusParsed = true
      }
    }
  }

  // Settings land asynchronously (write -> shell.json -> service rescan), so
  // give the service a beat before asking it what it found.
  Timer {
    id: refreshTimer
    interval: 400
    repeat: false
    onTriggered: root.refreshStatus()
  }

  // ----------------------------------------------------------------- actions

  // Browse, without a hard dependency on any one file manager or dialog.
  //
  // Upstream Browse… was zenity-only. On a system where zenity's dialog
  // is routed through the xdg-desktop-portal FileChooser (Strata's portal
  // is installed here), clicking Browse just opens Strata itself, with no
  // way to actually select a folder. So Browse now opens the built-in
  // directory browser in this panel directly, every time: no zenity, no
  // portal, no file manager. It needs nothing but find(1).
  property string pickerError: ""
  property bool browseOpen: false
  property string browseDir: ""
  property var browseDirs: []

  function openBuiltinBrowse() {
    root.browseOpen = true
    var start = expandHome(root.current.folder)
    root.browseDir = start !== "" ? start : homeDir
    loadBrowseDirs()
  }

  function loadBrowseDirs() {
    if (browseDirProc.running || root.browseDir === "") { root.browseDirs = []; return }
    browseDirProc.command = ["bash", "-c",
      "find -L " + Util.shellQuote(root.browseDir) +
      " -maxdepth 1 -mindepth 1 -type d 2>/dev/null | sort | head -100"]
    browseDirProc.running = true
  }

  function browseParent() {
    var dir = String(root.browseDir)
    if (dir === "/" || dir === "") return
    var cut = dir.lastIndexOf("/")
    root.browseDir = cut <= 0 ? "/" : dir.substring(0, cut)
    loadBrowseDirs()
  }

  function browseUse() {
    if (root.browseDir === "") return
    root.folderEdited = false
    root.browseOpen = false
    root.pickerError = ""
    root.persistDisplay("folder", root.browseDir)
  }

  Process {
    id: browseDirProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.browseDirs = String(text || "").split("\n").filter(function(p) { return p !== "" })
      }
    }
  }

  function browse() {
    // Choosing a folder supersedes anything half-typed in the field.
    root.folderEdited = false
    root.pickerError = ""
    openBuiltinBrowse()
  }

  // Quickshell.execDetached with an argv array, NOT Util.execDetached: that
  // helper takes a command *string* and wraps it in `bash -lc`, so an array
  // silently stringifies to "hexciri-shell,-q,background,next" and the button
  // does nothing.
  //
  // "next", not "shuffle": the pool is dealt from a queue that only reshuffles
  // once it empties, so this hands out the following image rather than
  // re-randomising what is left. It is a no-op when nothing shuffles.
  function nextImage() {
    Quickshell.execDetached(["hexciri-shell", "-q", "background", "next"])
    refreshTimer.restart()
  }

  function rescanNow() {
    Quickshell.execDetached(["hexciri-shell", "-q", "background", "rescan"])
    refreshTimer.restart()
  }

  function generateThemeNow() {
    Quickshell.execDetached(["hexciri-shell", "-q", "background", "generateTheme"])
  }

  // The generator is useless without matugen, and its absence is the one
  // failure a user can actually fix, so surface it in the panel rather than
  // only in the shell log when a run fails.
  Process {
    id: matugenProbe
    command: ["bash", "-c", "command -v matugen >/dev/null && echo yes || echo no"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.matugenPresent = String(text || "").trim() === "yes" ? 1 : 0
    }
  }

  // True only while the user has typed something not yet committed. Guards the
  // field's write-back so it can never resurrect a stale path.
  property bool folderEdited: false

  // The setting changes from more places than this field: the file dialog, the
  // CLI, or this same panel on another monitor. Mirror it back unless the user
  // is part-way through typing something else.
  // The folder can change from the file dialog, the CLI, or by switching to
  // another display's tab. Mirror it back unless the user is mid-edit.
  onCurrentChanged: {
    if (!folderEdited && folderField) folderField.text = current.folder
    // Opening the panel in Single mode used to show an empty grid until
    // something else changed: nothing called loadPicker() on open.
    if (current && current.mode === "single" && current.folder !== "") loadPicker()
  }

  onOpenedChanged: if (opened) {
    folderEdited = false
    folderField.text = root.current.folder
    refreshStatus()
    if (!matugenProbe.running) matugenProbe.running = true
    if (current && current.mode === "single") loadPicker()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  // The bar is instantiated once per screen, so on a multi-monitor setup this
  // registers twice and Quickshell logs "another handler is registered for
  // target pizza.dirty.wallcraft". First one wins, the panel still opens, and the
  // stock hexciri.power / hexciri.dropbox widgets emit the same warning — it
  // is the house pattern, not a fault here.
  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function next(): string { root.nextImage(); return "ok" }
    function shuffle(): string { root.nextImage(); return "ok" }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰸉"
    // No tooltipText: the bar's tooltip is a single line of text, and the card
    // below shows the images instead.
    active: root.opened
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.MiddleButton) root.nextImage()
      else root.toggle()
    }
  }

  // ------------------------------------------------------------ hover preview
  //
  // A card of our own rather than the bar's tooltip, which takes text and
  // nothing else. Being our own popup also keeps it out of the bar's popout
  // coordinator, which closes whatever panel is open when a new one is
  // requested -- fine for a click, wrong for a pointer merely crossing an icon.
  property bool previewShown: false

  Timer {
    id: previewDelay
    interval: 400
    repeat: false
    onTriggered: root.previewShown = button.tooltipHovered && !root.opened
  }

  Connections {
    target: button
    function onTooltipHoveredChanged() {
      if (!button.tooltipHovered) {
        previewDelay.stop()
        root.previewShown = false
        return
      }
      // The images go stale as soon as anything shuffles; the reply lands well
      // inside the delay below.
      root.refreshStatus(true)
      previewDelay.restart()
    }
  }

  PopupWindow {
    id: preview

    readonly property var anchorWindow: button.QsWindow ? button.QsWindow.window : null
    readonly property int gap: Style.space(6)
    readonly property string barPosition: root.bar ? root.bar.position : "top"

    visible: root.previewShown && !!anchorWindow
    color: "transparent"
    implicitWidth: Math.ceil(previewCard.implicitWidth)
    implicitHeight: Math.ceil(previewCard.implicitHeight)

    // The placement the bar gives its own tooltip: off the bar's inner edge,
    // centred on the icon, slid back inside the screen rather than hanging
    // over an edge.
    anchor {
      id: previewAnchor
      window: preview.anchorWindow
      adjustment: PopupAdjustment.Slide
      edges: Edges.Top | Edges.Left
      gravity: Edges.Bottom | Edges.Right
      rect.width: 1
      rect.height: 1

      onAnchoring: {
        var window = preview.anchorWindow
        if (!window) return

        var w = preview.implicitWidth
        var h = preview.implicitHeight
        var localX = button.width / 2 - w / 2
        var localY = button.height + preview.gap

        if (preview.barPosition === "bottom") {
          localY = -h - preview.gap
        } else if (preview.barPosition === "left") {
          localX = button.width + preview.gap
          localY = button.height / 2 - h / 2
        } else if (preview.barPosition === "right") {
          localX = -w - preview.gap
          localY = button.height / 2 - h / 2
        }

        var point = window.contentItem.mapFromItem(button, localX, localY)
        if (preview.barPosition === "top" || preview.barPosition === "bottom")
          point.x = Math.max(preview.gap, Math.min(point.x, window.width - w - preview.gap))
        else
          point.y = Math.max(preview.gap, Math.min(point.y, window.height - h - preview.gap))

        previewAnchor.rect.x = Math.round(point.x)
        previewAnchor.rect.y = Math.round(point.y)
      }
    }

    BorderSurface {
      id: previewCard

      readonly property color text: Commons.Color.tooltip.text
      readonly property color dim: Qt.darker(Commons.Color.tooltip.text, 1.5)

      implicitWidth: previewColumn.width + contentLeftInset + contentRightInset
      implicitHeight: previewColumn.implicitHeight + contentTopInset + contentBottomInset
      padding: Style.space(10)
      color: Commons.Color.tooltip.background
      borderSpec: Border.surfaceSpec("tooltip", "border", Commons.Color.tooltip.border, 1)
      radius: Style.cornerRadius

      Column {
        id: previewColumn
        x: previewCard.contentLeftInset
        y: previewCard.contentTopInset
        width: Style.space(250)
        spacing: Style.space(8)

        Text {
          text: root.previewTitle
          color: previewCard.text
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: true
        }

        Text {
          visible: root.previewNote !== ""
          width: parent.width
          text: root.previewNote
          color: previewCard.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        Text {
          visible: root.nextEntries.length > 0
          text: "Next Images"
          color: previewCard.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Repeater {
          model: root.nextEntries

          Row {
            id: entry
            required property var modelData
            width: previewColumn.width
            spacing: Style.space(8)

            // Video rows show a cached first-frame thumbnail, same as the
            // picker grid: a plain Image cannot decode video, so a video
            // in "Next Images" showed blank. bin/wallcraft-video-thumb
            // prints the cached thumbnail path (generating it on first
            // sight) or nothing on failure, and the row stays blank
            // exactly as before.
            readonly property bool isVideo: root.isVideoPath(modelData.path)
            property string previewThumbSource: ""
            property string previewThumbRequestedFor: ""

            // The Repeater rebinds delegates when nextEntries changes, so
            // a video row can be rebound to a different file while its
            // thumbnail process is still running. Resetting here keeps
            // the old thumbnail off the new row, and the script prints
            // the source path alongside the thumbnail so a late result
            // for the old file is discarded rather than applied.
            onModelDataChanged: {
              previewThumbSource = ""
              previewThumbRequestedFor = ""
              requestPreviewThumb()
            }

            Component.onCompleted: requestPreviewThumb()

            function requestPreviewThumb() {
              if (!isVideo || previewThumbRequestedFor === String(modelData.path)) return
              previewThumbRequestedFor = String(modelData.path)
              if (previewThumbProc.running) previewThumbProc.running = false
              previewThumbProc.command = ["bash", root.videoThumbScript, String(modelData.path)]
              previewThumbProc.running = true
            }

            // Decoded at thumbnail size, not full resolution: a 4K wallpaper
            // decoded to fill 90 pixels would cost tens of megabytes to draw
            // something the size of a postage stamp.
            Rectangle {
              width: Style.space(90)
              height: Math.round(width * 9 / 16)
              color: "transparent"
              clip: true

              Image {
                anchors.fill: parent
                source: previewThumbSource !== "" ? Util.fileUrl(previewThumbSource) : (isVideo ? "" : Util.fileUrl(entry.modelData.path))
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                cache: true
                sourceSize.width: 240
              }
            }

            Process {
              id: previewThumbProc
              stdout: StdioCollector {
                waitForEnd: true
                onStreamFinished: {
                  var parts = String(text || "").trim().split("\t")
                  if (parts.length === 2 && parts[1] === String(modelData.path)) previewThumbSource = parts[0]
                }
              }
            }

            Column {
              width: previewColumn.width - Style.space(98)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              Text {
                width: parent.width
                text: entry.modelData.screen
                color: previewCard.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
              }

              Text {
                width: parent.width
                text: entry.modelData.file
                color: previewCard.text
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideMiddle
              }
            }
          }
        }

        Text {
          visible: root.canAdvance
          width: parent.width
          text: "middle click to change to next image"
          color: previewCard.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    // No cap. The cap is a maximum, not a scroll viewport, so content taller
    // than it spills past the panel's border rather than becoming reachable --
    // which is what the old 620 did once the theme section was added. The stock
    // panels whose content is a fixed set of controls (clock, weather) also
    // pass no cap and let fittedContentHeight clamp to the screen instead;
    // the ones that do cap are those listing an unbounded number of devices.
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // Typing in the folder field must reach the field, not the panel's
      // single-key shortcuts.
      blocked: folderField.activeFocus
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "n" || t === "N") root.nextImage()
        else if (t === "r" || t === "R") root.rescanNow()
        else if (t === "b" || t === "B") root.browse()
        else if (t === "t" || t === "T") root.generateThemeNow()
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(12)

        // Three groups of settings, one visible at a time. The panel outgrew a
        // single scroll of controls once displays could be configured
        // individually, and the cap on its height is a clamp rather than a
        // viewport -- content past it spills outside the border instead of
        // becoming reachable.
        ButtonGroup {
          width: parent.width
          options: ["Displays", "Shuffling", "Theme"]
          value: root.tabLabel()
          foreground: root.fg
          fontFamily: root.fontFamily
          onChanged: function(v) { root.tab = String(v).toLowerCase() }
        }

        // ═══════════════════════════════════════════════════════ displays

        Column {
          visible: root.tab === "displays"
          width: parent.width
          spacing: Style.space(12)

          Dropdown {
            width: parent.width
            label: "Primary display"
            options: root.displayOptions()
            value: root.displayValue()
            foreground: root.fg
            fontFamily: root.fontFamily
            onChanged: function(v) {
              root.persist("primaryDisplay", v === root.autoDisplayLabel ? "" : String(v))
            }
          }

          Toggle {
            width: parent.width
            label: "Configure each display separately"
            description: "Off: one configuration shared by every display."
            checked: root.perDisplayConfig
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.persist("perDisplayConfig", !root.perDisplayConfig)
          }

          ButtonGroup {
            visible: root.perDisplayConfig && root.displays.length > 0
            width: parent.width
            options: root.displayTabLabels()
            value: root.editingTabLabel()
            foreground: root.fg
            fontFamily: root.fontFamily
            onChanged: function(v) { root.editing = root.tabLabelToDisplay(v) }
          }

          Text {
            visible: !root.perDisplayConfig
            width: parent.width
            text: "All displays"
            color: Qt.darker(root.fg, 1.5)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          PanelSectionHeader {
            text: "FOLDER"
            foreground: root.fg
            fontFamily: root.fontFamily
          }

          Row {
            width: parent.width
            spacing: Style.space(8)

            TextField {
              id: folderField
              width: parent.width - browseButton.implicitWidth - parent.spacing
              foreground: root.fg
              placeholderText: "~/Pictures/wallpapers"
              // Only a keystroke counts as an edit. Assigning text from the
              // setting must not arm the write-back.
              onTextChanged: if (activeFocus) root.folderEdited = true
              onAccepted: {
                root.folderEdited = false
                root.persistDisplay("folder", root.expandHome(text.trim()))
              }
              // editingFinished fires on any focus loss, including the panel
              // being dismissed because the file dialog took focus. Writing
              // back unconditionally there is what made Browse… look broken:
              // the field still held the old path and overwrote the one just
              // chosen.
              onEditingFinished: {
                if (!root.folderEdited) return
                root.folderEdited = false
                if (root.expandHome(text.trim()) !== root.current.folder) root.persistDisplay("folder", root.expandHome(text.trim()))
              }
            }

            Button {
              id: browseButton
              text: "Browse…"
              bordered: true
              foreground: root.fg
              fontFamily: root.fontFamily
              anchors.verticalCenter: parent.verticalCenter
              onClicked: root.browse()
            }
          }

          Text {
            visible: root.pickerError !== ""
            width: parent.width
            text: root.pickerError
            color: Commons.Color.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          // Built-in folder browser: no zenity, no file manager, no portal
          // config required. Click a subfolder to go into it, Up/Home to
          // move, then "Use this folder" to save it.
          Column {
            visible: root.browseOpen
            width: parent.width
            spacing: Style.space(8)

            Text {
              width: parent.width
              text: root.browseDir
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideMiddle
            }

            Row {
              width: parent.width
              spacing: Style.space(8)

              Button {
                text: "Up"
                bordered: true
                foreground: root.fg
                fontFamily: root.fontFamily
                onClicked: root.browseParent()
              }

              Button {
                text: "Home"
                bordered: true
                foreground: root.fg
                fontFamily: root.fontFamily
                onClicked: { root.browseDir = root.homeDir; root.loadBrowseDirs() }
              }

              Button {
                text: "Use this folder"
                bordered: true
                foreground: root.fg
                fontFamily: root.fontFamily
                onClicked: root.browseUse()
              }

              Button {
                text: "Close"
                bordered: true
                foreground: root.fg
                fontFamily: root.fontFamily
                onClicked: root.browseOpen = false
              }
            }

            Rectangle {
              width: parent.width
              height: Style.space(180)
              color: "transparent"
              border.width: Style.normalBorderWidth
              border.color: Qt.darker(root.fg, 2.0)

              ListView {
                anchors.fill: parent
                anchors.margins: Style.space(4)
                clip: true
                model: root.browseDirs

                delegate: Item {
                  required property var modelData
                  width: parent.width
                  height: 28

                  Text {
                    anchors.fill: parent
                    anchors.leftMargin: Style.space(4)
                    verticalAlignment: Text.AlignVCenter
                    text: String(modelData).substring(String(modelData).lastIndexOf("/") + 1)
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    elide: Text.ElideMiddle
                  }

                  MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: { root.browseDir = String(modelData); root.loadBrowseDirs() }
                  }
                }
              }
            }

            Text {
              visible: root.browseDirs.length === 0
              width: parent.width
              text: "No subfolders here. Use this folder, or go Up."
              color: Qt.darker(root.fg, 1.5)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          Text {
            width: parent.width
            text: root.statusLine
            color: Qt.darker(root.fg, 1.5)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          Button {
            visible: root.current.folder !== ""
            text: "Clear folder (use theme backgrounds)"
            bordered: true
            leftAlign: true
            width: parent.width
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.persistDisplay("folder", "")
          }

          Toggle {
            width: parent.width
            label: "Search subfolders"
            description: "Include images nested below the chosen folder."
            checked: root.current.recursive
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.persistDisplay("recursive", !root.current.recursive)
          }

          PanelSectionHeader {
            text: "MODE"
            foreground: root.fg
            fontFamily: root.fontFamily
          }

          ButtonGroup {
            width: parent.width
            options: ["Shuffle", "Single"]
            value: root.current.mode === "single" ? "Single" : "Shuffle"
            foreground: root.fg
            fontFamily: root.fontFamily
            onChanged: function(v) {
              var mode = String(v).toLowerCase()
              if (mode === "single") {
                // The shuffle-then-single workflow, made real: save the
                // image on screen as the pin, so a shell restart restores
                // it instead of dropping back to a fresh shuffle.
                // One atomic save: mode and pinned together. Two sequential
                // persistDisplay calls race (see persistDisplayChanges):
                // the pin save was built from the stale pre-click snapshot
                // and overwrote mode=single with mode=shuffle.
                var changes = { mode: "single" }
                if (String(root.current.folder || "").trim() !== "") {
                  var shown = root.currentShown()
                  // Never pin a video: single mode cannot display one in
                  // the panel, so the pin would freeze the HWE video in
                  // place (Fix 4). An older still pin stays untouched;
                  // an empty pin lets the service deal a still instead.
                  if (shown !== "" && !root.isVideoPath(shown)) changes.pinned = shown
                }
                root.persistDisplayChanges(changes)
                root.loadPicker()
              } else {
                root.persistDisplay("mode", mode)
              }
            }
          }

          // Explicit version of the same thing, for when Single was already
          // on and the pin was never saved (the pre-fix behaviour).
          Button {
            visible: root.current.mode === "single" && root.current.pinned === "" && root.currentShown() !== "" && !root.isVideoPath(root.currentShown())
            text: "Pin current wallpaper"
            bordered: true
            leftAlign: true
            width: parent.width
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.pinCurrent()
          }

          // The picker. Thumbnails come straight off disk, and GridView only
          // instantiates the delegates in view, so a folder of hundreds costs
          // a screenful of decodes rather than hundreds.
          Rectangle {
            visible: root.current.mode === "single"
            width: parent.width
            height: Style.space(220)
            color: "transparent"
            border.width: Style.normalBorderWidth
            border.color: Qt.darker(root.fg, 2.0)

            GridView {
              id: picker
              anchors.fill: parent
              anchors.margins: Style.space(4)
              anchors.rightMargin: Style.space(14)
              clip: true
              cellWidth: Math.floor((width - 1) / 3)
              cellHeight: Math.round(cellWidth * 9 / 16)
              model: root.pickerImages

              delegate: Item {
                required property var modelData
                width: picker.cellWidth
                height: picker.cellHeight

                // Video cells show a cached first-frame thumbnail instead
                // of blank: the delegate is a plain Image and cannot decode
                // video. bin/wallcraft-video-thumb prints the cached
                // thumbnail path (generating it on first sight) or nothing
                // on failure, and the cell stays blank exactly as before.
                // One short-lived process per visible video cell; GridView
                // only instantiates delegates in view, and a cached
                // thumbnail returns in milliseconds.
                readonly property bool isVideo: root.isVideoPath(modelData)
                property string thumbSource: ""
                property string thumbRequestedFor: ""

                // GridView recycles delegates while scrolling, so a video
                // cell can be rebound to a different file while its
                // thumbnail process is still running. Resetting here keeps
                // the old thumbnail off the new cell, and the script prints
                // the source path alongside the thumbnail so a late result
                // for the old file is discarded rather than applied.
                onModelDataChanged: {
                  thumbSource = ""
                  thumbRequestedFor = ""
                  requestThumb()
                }

                Component.onCompleted: requestThumb()

                function requestThumb() {
                  if (!isVideo || thumbRequestedFor === String(modelData)) return
                  thumbRequestedFor = String(modelData)
                  if (thumbProc.running) thumbProc.running = false
                  thumbProc.command = ["bash", root.videoThumbScript, String(modelData)]
                  thumbProc.running = true
                }

                Image {
                  anchors.fill: parent
                  anchors.margins: Style.space(3)
                  // Util.fileUrl, not "file://" + path: a raw concatenation
                  // breaks on spaces, #, % and other characters that are
                  // legal in filenames, which is why thumbnails went blank
                  // for folders whose names contained them. The hover
                  // preview already used fileUrl; the picker did not.
                  source: thumbSource !== "" ? Util.fileUrl(thumbSource) : (isVideo ? "" : Util.fileUrl(modelData))
                  fillMode: Image.PreserveAspectCrop
                  asynchronous: true
                  cache: true
                  // Decode at thumbnail size rather than full resolution:
                  // without this a grid of 4K wallpapers would decode hundreds
                  // of megabytes to draw a few hundred pixels.
                  sourceSize.width: 320
                  clip: true

                  Rectangle {
                    anchors.fill: parent
                    color: "transparent"
                    border.width: Style.normalBorderWidth * 2
                    border.color: Commons.Color.accent
                    visible: root.current.pinned === modelData
                  }
                }

                Process {
                  id: thumbProc
                  stdout: StdioCollector {
                    waitForEnd: true
                    onStreamFinished: {
                      var parts = String(text || "").trim().split("\t")
                      if (parts.length === 2 && parts[1] === String(modelData)) thumbSource = parts[0]
                    }
                  }
                }

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.persistDisplay("pinned", String(modelData))
                }
              }
            }

            // A visible scrollbar for the picker: with 200+ images the
            // wheel-only grid gave no hint there was more below the fold.
            // Shows only when the grid actually overflows, and drag/click
            // jumps through it. Hand-rolled, same as the Nyxiri settings
            // card, instead of pulling in QtQuick.Controls styling.
            Item {
              id: pickerScrollBar
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.bottom: parent.bottom
              anchors.margins: Style.space(4)
              width: Style.space(10)
              visible: picker.contentHeight > picker.height

              readonly property real thumbHeight: Math.max(Style.space(28), picker.height * picker.height / picker.contentHeight)
              readonly property real thumbY: picker.contentHeight > picker.height
                ? picker.contentY / (picker.contentHeight - picker.height) * (picker.height - thumbHeight)
                : 0

              function scrollTo(y) {
                var maxY = picker.contentHeight - picker.height
                var ratio = Math.max(0, Math.min(1, (y - thumbHeight / 2) / (picker.height - thumbHeight)))
                picker.contentY = ratio * maxY
              }

              Rectangle {
                anchors.fill: parent
                anchors.leftMargin: Style.space(3)
                anchors.rightMargin: Style.space(1)
                color: root.fg
                opacity: 0.10
                radius: width / 2
              }

              Rectangle {
                x: Style.space(3)
                y: pickerScrollBar.thumbY
                width: Style.space(6)
                height: pickerScrollBar.thumbHeight
                color: root.fg
                opacity: 0.45
                radius: width / 2
              }

              MouseArea {
                anchors.fill: parent
                onPressed: function(mouse) { pickerScrollBar.scrollTo(mouse.y) }
                onPositionChanged: function(mouse) { if (pressed) pickerScrollBar.scrollTo(mouse.y) }
              }
            }
          }

          Text {
            visible: root.current.mode === "single" && root.pickerImages.length === 0 && root.current.folder !== ""
            width: parent.width
            text: "No thumbnails loaded — check the folder path, then press Rescan. A blank grid used to be the only sign anything was wrong."
            color: Commons.Color.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          Text {
            visible: root.current.mode === "single"
            width: parent.width
            text: root.current.pinned === ""
              ? "No image chosen yet."
              : root.current.pinned.substring(root.current.pinned.lastIndexOf("/") + 1)
            color: Qt.darker(root.fg, 1.5)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideMiddle
          }

          PanelSectionHeader {
            text: "SCALING"
            foreground: root.fg
            fontFamily: root.fontFamily
          }

          ButtonGroup {
            width: parent.width
            options: root.scalingLabels()
            value: root.scalingLabelFor(root.current.scaling)
            foreground: root.fg
            fontFamily: root.fontFamily
            onChanged: function(v) { root.persistDisplay("scaling", root.scalingKeyFor(v)) }
          }

          Toggle {
            width: parent.width
            label: "Lock image"
            description: "Shuffle leaves this display alone."
            checked: root.current.locked === true
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.persistDisplay("locked", !(root.current.locked === true))
          }

        }

        // ══════════════════════════════════════════════════════ shuffling

        Column {
          visible: root.tab === "shuffling"
          width: parent.width
          spacing: Style.space(12)

          NumberField {
            label: "Auto-shuffle every (seconds, 0 = off)"
            value: root.intervalSec
            from: 0
            to: 86400
            stepSize: 60
            foreground: root.fg
            fontFamily: root.fontFamily
            onModified: function(v) { root.persist("intervalSec", v) }
          }

          Toggle {
            width: parent.width
            label: "Shuffle on unlock or wake"
            description: root.wakeDescription
            checked: root.shuffleOnWake
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.persist("shuffleOnWake", !root.shuffleOnWake)
          }

          Toggle {
            // With each display configured separately this has no meaning:
            // every display already draws from its own folder.
            visible: !root.perDisplayConfig
            width: parent.width
            label: "Different image per display"
            description: "Off mirrors one image across every display."
            checked: root.perDisplay
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.persist("perDisplay", !root.perDisplay)
          }

          Text {
            width: parent.width
            text: "Displays set to Single keep their image and are left alone."
            color: Qt.darker(root.fg, 1.6)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }
        }

        // ══════════════════════════════════════════════════════════ theme

        Column {
          visible: root.tab === "theme"
          width: parent.width
          spacing: Style.space(12)

          Toggle {
            width: parent.width
            label: "Generate theme from wallpaper"
            description: "Build an 'wallcraft' theme from the primary display's image and switch to it."
            checked: root.autoTheme
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.persist("autoTheme", !root.autoTheme)
          }

          Text {
            visible: root.matugenPresent === 0
            width: parent.width
            text: "matugen is not installed — run: sudo pacman -S matugen"
            color: Commons.Color.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          Toggle {
            width: parent.width
            label: "Light theme"
            description: "Generate a light palette instead of a dark one."
            checked: root.themeMode === "light"
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.persist("themeMode", root.themeMode === "light" ? "dark" : "light")
          }

          Text {
            width: parent.width
            text: root.resolvedPrimary === ""
              ? "Built from your primary display."
              : "Built from " + root.resolvedPrimary + ", your primary display."
            color: Qt.darker(root.fg, 1.6)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }
        }

        // ════════════════════════════════════════════ always visible

        PanelSeparator {}

        Row {
          width: parent.width
          spacing: Style.space(8)

          // Hidden rather than disabled when every display is pinned: there is
          // no next image to fetch, and a greyed button invites a click that
          // was never going to do anything.
          Button {
            visible: root.canAdvance
            text: "Next image"
            bordered: true
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.nextImage()
          }

          Button {
            text: "Rescan"
            bordered: true
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.rescanNow()
          }

          Button {
            text: "Generate theme"
            bordered: true
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.generateThemeNow()
          }
        }

        Column {
          width: parent.width
          spacing: Style.space(2)

          Repeater {
            model: {
              var out = []
              for (var name in root.screenPicks) {
                var p = String(root.screenPicks[name] || "")
                out.push({ screen: name, file: p.substring(p.lastIndexOf("/") + 1) })
              }
              return out
            }
            Text {
              required property var modelData
              width: column.width
              text: modelData.screen + "  ·  " + modelData.file
              color: Qt.darker(root.fg, 1.6)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideMiddle
            }
          }
        }
      }
    }
  }
}
