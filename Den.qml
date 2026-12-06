import Quickshell
import Quickshell.Io
import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import Quickshell.Services.SystemTray
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "DenModel.js" as DenModel

// Den — a Windows-style overflow flyout for the Omarchy bar.
//
// Clicking the chevron drops down a compact grid of icon tiles: every tray
// app that is not pinned on the stock tray, plus any bar plugins hidden here.
// It is purely a declutter tool — nothing in this widget enables, disables,
// or removes anything.
//
// Gestures:
//   - Press-and-hold a bar widget anywhere on the bar and drop it on the
//     chevron (or the open card) to tuck it away.
//   - Inside the grid, press-and-hold a tile and release it on the eject
//     strip at the top of the card ("Release to show") to send it back:
//     plugins return to the bar layout, tray apps get pinned on the bar.
//   - Left-click a tile to activate the app / toggle the plugin's panel;
//     right-click opens the app's real menu (submenus included) or sends a
//     plugin tile straight back to the bar.
BarWidget {
  id: root
  moduleName: "so.den"

  // Omarchy 4.0.3 injects PluginBarApi into third-party widgets. Den is a
  // container and needs the actual host to mount widgets and manage layout.
  // This local compatibility bridge relies on the shared visual parent tree;
  // it is not a public plugin API. Do not overwrite the injected bar facade.
  readonly property var hostBar: {
    if (root.bar && "barWidgetRegistry" in root.bar) return root.bar
    // PanelWindow separates the host from its visual children. Find a
    // built-in sibling widget, which still receives the real host Bar.
    var top = root.parent
    while (top && top.parent) top = top.parent
    var queue = top ? [top] : []
    for (var i = 0; i < queue.length; i++) {
      var item = queue[i]
      if (item === root) continue
      if (item !== root && "bar" in item && item.bar
          && "barWidgetRegistry" in item.bar
          && "pluginBarApiFor" in item.bar) return item.bar
      var children = item.children || []
      for (var j = 0; j < children.length; j++) queue.push(children[j])
    }
    return null
  }

  Component { id: drawerBarApiComponent; DrawerBarApi {} }

  function barForWidget(id, slot, widget) {
    var host = root.hostBar
    if (!host) return root.bar
    var manifest = root.pluginManifest(id)
    if (manifest && manifest.__isFirstParty) return host
    // A hidden widget is not in the stock bar's moduleSlots. An API from
    // pluginBarApiFor() would be pruned on the next visible layout change.
    slot.ownedBarApi = drawerBarApiComponent.createObject(slot, {
      host: host, widget: widget, pluginId: id, moduleName: id,
      shell: host.shell.pluginShellForId(id), denOwner: root
    })
    return slot.ownedBarApi
  }

  function togglePanel() { if (root.menuOpen) root.close(); else root.open() }

  IpcHandler {
    target: "so.den"
    function toggle(): void { root.togglePanel() }
    function status(): string {
      return JSON.stringify({hostAvailable: root.hostBar !== null,
        configured: root.configuredIds, hidden: root.hiddenIds,
        mounted: Object.keys(root.mountedMap),
        widgetBars: root.hiddenIds.map(function(id) {
          var w = root.mountedItem(id)
          return {id: id, barPresent: !!(w && w.bar)}
        }), open: root.menuOpen})
    }
  }

  // --- shared lookups --------------------------------------------------------

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Per-widget inline settings from this layout entry in shell.json.
  //   icons: { "<plugin-id>": "<glyph or image path>" } — manual overrides.
  //   captureOverflow: write unpinned-but-not-hidden tray ids into the stock
  //     tray's hidden list so its own expander stays empty (default true).
  readonly property var iconOverrides: {
    var m = root.setting("icons", {})
    return m && typeof m === "object" ? m : {}
  }
  readonly property bool captureOverflow: root.setting("captureOverflow", true) !== false

  // --- plugin registry -------------------------------------------------------

  readonly property var registryWidgets: root.hostBar && root.hostBar.barWidgetRegistry
    ? root.hostBar.barWidgetRegistry.widgets : ({})

  // Raw configured list, read from the live in-memory config so rapid
  // successive changes never read a stale settings snapshot.
  readonly property var configuredIds: {
    var rev = root.manageRevision
    void rev
    var list = null
    var shell = root.hostBar && root.hostBar.shell
    var config = shell ? shell.shellConfig : null
    if (config && config.bar && config.bar.layout) {
      var sections = DenModel.sections()
      for (var s = 0; s < sections.length; s++) {
        var arr = DenModel.sectionEntries(config, sections[s])
        for (var i = 0; i < arr.length; i++) {
          if (arr[i] && DenModel.entryId(arr[i]) === root.moduleName) {
            if (Array.isArray(arr[i].widgets)) list = arr[i].widgets
            break
          }
        }
        if (list) break
      }
    }
    if (!Array.isArray(list)) {
      var defaults = root.defaultsFor(root.moduleName)
      list = defaults && Array.isArray(defaults.widgets) ? defaults.widgets : []
    }
    return DenModel.stringList(list)
  }

  readonly property var hiddenIds: {
    var out = []
    var configured = root.configuredIds
    for (var i = 0; i < configured.length; i++) {
      var id = String(configured[i] || "")
      if (id && root.registryWidgets[id]) out.push(id)
    }
    return out
  }

  function defaultsFor(id) {
    var entry = root.registryWidgets[id]
    if (entry && entry.metadata && entry.metadata.defaults) return entry.metadata.defaults
    var manifest = root.pluginManifest(id)
    return manifest && manifest.barWidget && manifest.barWidget.defaults
      ? manifest.barWidget.defaults : ({})
  }

  // The widget's real inline settings (layout entry, else its plugins[] entry),
  // mirroring how Bar.qml injects settings; falls back to manifest defaults.
  function settingsFor(id) {
    void root.manageRevision
    var shell = root.hostBar && root.hostBar.shell
    var s = shell ? DenModel.entrySettings(shell.shellConfig, id) : null
    return s !== null ? s : root.defaultsFor(id)
  }

  // Re-inject settings into every mounted widget — called when the card
  // closes, so edits made through a tucked plugin's own panel apply on the
  // next open.
  function refreshMountedSettings() {
    for (var id in root.mountedMap) {
      var w = root.mountedMap[id]
      if (w && "settings" in w) w.settings = root.settingsFor(id)
    }
  }

  function displayName(id) {
    var entry = root.registryWidgets[id]
    if (entry && entry.metadata && entry.metadata.displayName) return String(entry.metadata.displayName)
    var manifest = root.pluginManifest(id)
    if (manifest && manifest.name) return String(manifest.name)
    return id
  }

  function pluginManifest(id) {
    var reg = root.hostBar && root.hostBar.shell && root.hostBar.shell.pluginRegistry
    return reg && reg.installedPlugins ? (reg.installedPlugins[String(id || "")] || null) : null
  }

  // --- tray state ------------------------------------------------------------

  readonly property var trayState: {
    var rev = root.manageRevision
    void rev
    var shell = root.hostBar && root.hostBar.shell
    var config = shell ? shell.shellConfig : null
    return DenModel.trayEntrySettings(config)
  }

  readonly property var trayPinnedIds: DenModel.stringList(trayState.pinned)
  readonly property var trayHiddenIds: DenModel.stringList(trayState.hidden)
  // Keep an app that explicitly asks for attention reachable without turning
  // it into a permanently pinned tray item. By default this is WeChat; the
  // matching ids can be changed with Den's `revealAttentionIds` setting.
  //
  // WeChat does not use the StatusNotifier NeedsAttention state. It leaves
  // Status as Active and emits NewIcon every 500ms while unread messages make
  // its icon blink, so we also track recent icon updates for these ids.
  readonly property var revealAttentionIds: DenModel.stringList(
    root.setting("revealAttentionIds", ["wechat"]))
  property var recentAttentionIconIds: ({})
  readonly property var attentionTrayItems: {
    var out = []
    var items = root.liveTrayItems
    for (var i = 0; i < items.length; i++) {
      var item = items[i]
      var itemId = String(item.id || "")
      if (item.status !== Status.NeedsAttention && recentAttentionIconIds[itemId] !== true) continue
      for (var j = 0; j < root.revealAttentionIds.length; j++) {
        if (DenModel.itemNamed(item, root.revealAttentionIds[j])) {
          out.push(item)
          break
        }
      }
    }
    return out
  }

  function watchesAttention(item) {
    for (var i = 0; i < root.revealAttentionIds.length; i++) {
      if (DenModel.itemNamed(item, root.revealAttentionIds[i])) return true
    }
    return false
  }

  function noteAttentionIconChange(item) {
    if (!item || !root.watchesAttention(item)) return
    var itemId = String(item.id || "")
    if (!itemId) return
    var next = {}
    for (var id in root.recentAttentionIconIds) next[id] = root.recentAttentionIconIds[id]
    next[itemId] = true
    root.recentAttentionIconIds = next
    attentionQuietTimer.restart()
  }

  // A normal WeChat icon does not update on its own. Once the 500ms blink
  // stream stops, let its temporary button disappear shortly afterwards.
  Timer {
    id: attentionQuietTimer
    interval: 1250
    onTriggered: root.recentAttentionIconIds = ({})
  }

  function trayItemName(item) {
    var t = String(item.title || "").trim()
    if (t) return t
    var tt = String(item.tooltipTitle || "").trim()
    if (tt) return tt
    var id = String(item.id || "")
    var slash = id.lastIndexOf("/")
    return slash !== -1 ? id.substring(slash + 1) : (id || "Unknown")
  }

  // Tray apps are untrusted local inputs (StatusNotifierItem D-Bus), and every
  // string they supply reaches Image.source verbatim. Use an allowlist, not a
  // blocklist: only non-string values (QIcon objects), Quickshell-resolved
  // image:// URLs, and bare icon/theme names pass through. Any other URI scheme
  // (file:, data:, qrc:, http(s):, ftp(s):, …) and anything path-like is
  // rejected, so a malicious notifier can never make the shared shell fetch,
  // load, or decode an arbitrary remote or local resource.
  function safeIconSource(v) {
    if (typeof v !== "string") return v
    var s = v || ""
    if (!s) return ""
    if (/^image:\/\//i.test(s)) return s
    if (/^[a-z][a-z0-9+.-]*:/i.test(s)) return ""
    if (/^(\/|\.\.?\/|~)/.test(s)) return ""
    return s
  }

  // Plugin face icons are semi-trusted: they resolve from manifests of plugins
  // the user installed themselves and must keep loading real files from disk.
  // Block everything that isn't needed for that (embedded qrc/data payloads,
  // network schemes) while absolute paths and file: URLs keep working.
  function safeFaceSource(v) {
    if (typeof v !== "string") return v
    var s = v || ""
    if (!s) return ""
    if (/^(https?|ftps?|data|qrc|blob):/i.test(s)) return ""
    return s
  }

  // Live tray items, excluding passives and omarchy-owned pseudo-items.
  readonly property var liveTrayItems: {
    var values = SystemTray.items.values
    var out = []
    for (var i = 0; i < values.length; i++) {
      var item = values[i]
      if (item.status === Status.Passive) continue
      if (DenModel.ownedByOmarchy(item, root.hostBar && root.hostBar.layoutConfig)) continue
      out.push(item)
    }
    return out
  }

  // Windows-style overflow membership: everything NOT pinned lives here.
  // Persisted hidden ids come first (stable order), unclassified follow.
  readonly property var trayOverflowItems: {
    var byId = {}
    for (var i = 0; i < root.liveTrayItems.length; i++)
      byId[String(root.liveTrayItems[i].id || "")] = root.liveTrayItems[i]
    var out = []
    var ids = root.trayHiddenIds
    for (var j = 0; j < ids.length; j++) {
      if (byId[ids[j]]) { out.push(byId[ids[j]]); delete byId[ids[j]] }
    }
    for (var key in byId) {
      if (root.trayPinnedIds.indexOf(key) === -1) out.push(byId[key])
    }
    return out
  }

  function trayItemById(id) {
    var items = root.liveTrayItems
    for (var i = 0; i < items.length; i++) {
      if (String(items[i].id || "") === id) return items[i]
    }
    return null
  }

  function persistTrayState(pinned, hidden) {
    var shell = root.hostBar && root.hostBar.shell
    if (!shell || typeof shell.updateEntryInline !== "function") return
    shell.updateEntryInline("omarchy.tray", { id: "omarchy.tray", pinned: pinned, hidden: hidden })
  }

  // Auto-capture: unpinned ids that are not yet in the hidden list are added
  // there once, so the stock tray's expander stays empty and the overflow
  // lives solely in this drawer. Only ever appends; ejecting pins instead.
  readonly property string overflowSignature: {
    var ids = []
    for (var i = 0; i < root.trayOverflowItems.length; i++) ids.push(String(root.trayOverflowItems[i].id || ""))
    return ids.join("|")
  }

  onOverflowSignatureChanged: reconcileTrayTimer.restart()

  Timer {
    id: reconcileTrayTimer
    interval: 400
    onTriggered: root.captureOverflowIfNeeded()
  }

  function captureOverflowIfNeeded() {
    if (!root.captureOverflow) return
    var missing = []
    for (var i = 0; i < root.trayOverflowItems.length; i++) {
      var iid = String(root.trayOverflowItems[i].id || "")
      if (iid && root.trayHiddenIds.indexOf(iid) === -1) missing.push(iid)
    }
    if (missing.length === 0) return
    root.persistTrayState(root.trayPinnedIds, root.trayHiddenIds.concat(missing))
  }

  // --- eject / drag-out gestures -----------------------------------------------
  //
  // Pressing a tile arms nothing; a drag only starts once movement passes the
  // threshold, so plain clicks can never flash drag visuals or get swallowed.
  //
  // While a PLUGIN tile is dragged, a lightweight hyprctl cursorpos poller
  // tracks the global cursor and compares it against every visible bar slot's
  // screen rectangle (via the bar's own windowScreenPoint mapping). The
  // nearest slot becomes the live drop target, previewed in the footer;
  // releasing over the bar inserts the plugin exactly there. Releasing on the
  // top strip keeps the plain end-of-right eject. Tray tiles never target the
  // bar — their strip release pins them back on the stock tray.

  property string dragKind: ""
  property string dragId: ""
  property bool dragActive: false
  property int selectedIndex: -1
  property bool ejectArmed: false
  property real dragGhostX: 0
  property real dragGhostY: 0
  property real grabOffX: 0
  property real grabOffY: 0
  readonly property real dragThreshold: Style.space(6)
  readonly property real tileSize: Style.space(32)
  readonly property real gridSpacing: Style.space(6)
  readonly property real ejectStripHeight: Style.space(26)
  readonly property int denTileCount: trayOverflowItems.length + hiddenIds.length

  // Card body height follows tile rows. Deterministic from tile count +
  // actual content width — never reads Flow.implicitHeight, which doesn't
  // update synchronously when the Repeater model changes.
  function gridBodyHeight() {
    if (root.denTileCount <= 0) {
      var hint = emptyHint && emptyHint.implicitHeight ? emptyHint.implicitHeight : Style.space(56)
      return Math.max(Style.space(56), hint)
    }
    var w = bodyContent ? bodyContent.width : root.popupWidthPx
    if (w <= 0) w = root.popupWidthPx
    var cell = root.tileSize + root.gridSpacing
    var cols = Math.max(1, Math.floor((w + root.gridSpacing) / cell))
    var rows = Math.ceil(root.denTileCount / cols)
    return Math.min(rows * root.tileSize + Math.max(0, rows - 1) * root.gridSpacing, root.popupBodyMaxPx)
  }

  // --- popup size (configurable) --------------------------------------------
  //
  // Width/height of the dropdown card, in Omarchy "space" units (the same
  // scale the rest of the UI uses, so they track DPI). Resized by dragging the
  // card's bottom / right / bottom-right edges: sizes snap to whole tile
  // columns and rows so a half-cut tile never shows, and the result is saved
  // once on release. Double-clicking an edge resets that axis to the default.
  property real popupWidth: root.setting("popupMaxWidth", 184)
  property real popupHeight: root.setting("popupMaxHeight", 340)
  readonly property real popupWidthPx: Style.space(root.popupWidth)
  readonly property real popupHeightPx: Style.space(root.popupHeight)

  // Smooth, window-like resizing: any change to the chosen size (stepper-free
  // edge drag is instant because resizeAxis is set; config edits and shell.json
  // reloads glide). All downstream geometry derives from popupWidth/Height, so
  // the card, grid cap and body reveal animate together.
  Behavior on popupWidth {
    enabled: !root.resizeAxis
    NumberAnimation { duration: Style.duration(80); easing.type: Easing.OutCubic }
  }
  Behavior on popupHeight {
    enabled: !root.resizeAxis
    NumberAnimation { duration: Style.duration(80); easing.type: Easing.OutCubic }
  }

  // Clamp range (space units).
  readonly property real popupMinSize: 120
  readonly property real popupMaxSize: 600

  readonly property real popupInsetPx: menuPopup.padding * 2
    + Style.space(2) * 2 + 2

  // Pitch of one grid column/row: a tile plus one gap.
  readonly property real gridPitchPx: root.tileSize + root.gridSpacing

  function clampPopupUnits(units) {
    return Math.max(root.popupMinSize, Math.min(root.popupMaxSize, Math.round(units)))
  }

  // Window size that fits exactly `cols` tile columns / `rows` tile rows.
  function snapWidthToCols(cols) {
    var innerPx = Math.max(1, Math.round(cols)) * root.gridPitchPx - root.gridSpacing
    return root.clampPopupUnits((innerPx + root.popupInsetPx)
      / Math.max(Style.spacing.scale, 0.01))
  }

  function snapHeightToRows(rows) {
    var bodyPx = Math.max(1, Math.round(rows)) * root.gridPitchPx - root.gridSpacing
    return root.clampPopupUnits((bodyPx + footerRow.height + Style.space(8)
      + root.popupInsetPx) / Math.max(Style.spacing.scale, 0.01))
  }

  // Inverse mappings (fractional) used as drag starting points.
  function colsForUnits(units) {
    var innerPx = units * Style.spacing.scale - root.popupInsetPx
    return (innerPx + root.gridSpacing) / root.gridPitchPx
  }

  function rowsForUnits(units) {
    var bodyPx = units * Style.spacing.scale - root.popupInsetPx
      - footerRow.height - Style.space(8)
    return (bodyPx + root.gridSpacing) / root.gridPitchPx
  }

  // Body (scroll area) cap for the CURRENT height: whatever the window offers
  // beyond chrome, footer and the column's spacings.
  readonly property real popupBodyMaxPx: Math.max(
    Style.space(72),
    root.popupHeightPx - root.popupInsetPx - footerRow.height - Style.space(8))

  // --- edge resize -----------------------------------------------------------
  //
  property string resizeAxis: "" // "", "w", "h", "wh"
  property real resizeStartW: 0  // space units at baseline capture
  property real resizeStartH: 0
  property real resizeWSign: 0
  property real resizeHSign: 0
  property real resizeScreenX0: 0
  property real resizeScreenY0: 0

  readonly property string barPos: root.hostBar ? String(root.hostBar.position || "top") : "top"

  function resizeBegin(axis, wSign, hSign, screenX, screenY) {
    if (root.resizeAxis) return
    root.resizeAxis = axis
    root.resizeWSign = wSign
    root.resizeHSign = hSign
    root.resizeScreenX0 = screenX
    root.resizeScreenY0 = screenY
    root.resizeStartW = root.popupWidth
    root.resizeStartH = root.popupHeight
  }

  function resizePointerMove(screenX, screenY) {
    if (!root.resizeAxis) return
    root.resizeMove((screenX - root.resizeScreenX0) * root.resizeWSign,
      (screenY - root.resizeScreenY0) * root.resizeHSign)
  }

  function resizeMove(dxPx, dyPx) {
    var scale = Math.max(Style.spacing.scale, 0.01)
    var axis = root.resizeAxis
    if (!axis) return
    if (axis.indexOf("w") !== -1) {
      var newW = root.resizeStartW + dxPx / scale
      var cols = Math.max(1, Math.round(root.colsForUnits(newW)))
      root.popupWidth = root.snapWidthToCols(cols)
    }
    if (axis.indexOf("h") !== -1) {
      var newH = root.resizeStartH + dyPx / scale
      var rows = Math.max(1, Math.round(root.rowsForUnits(newH)))
      root.popupHeight = root.snapHeightToRows(rows)
    }
  }

  // On release: snap to nearest grid position, persist, let Behavior ease.
  function resizeEnd(commit) {
    var axis = root.resizeAxis
    root.resizeAxis = ""
    if (!commit || !axis) return
    if (axis.indexOf("w") !== -1) {
      var snappedW = root.snapWidthToCols(root.colsForUnits(root.popupWidth))
      root.popupWidth = snappedW
      root.persistSetting("popupMaxWidth", Math.round(snappedW))
    }
    if (axis.indexOf("h") !== -1) {
      var snappedH = root.snapHeightToRows(root.rowsForUnits(root.popupHeight))
      root.popupHeight = snappedH
      root.persistSetting("popupMaxHeight", Math.round(snappedH))
    }
  }

  function resizeReset(axis) {
    axis = String(axis || "")
    if (axis.indexOf("w") !== -1) {
      root.popupWidth = 184
      root.persistSetting("popupMaxWidth", 184)
    }
    if (axis.indexOf("h") !== -1) {
      root.popupHeight = 340
      root.persistSetting("popupMaxHeight", 340)
    }
  }

  function persistSetting(name, value) {
    root.mutateConfig(function(c) {
      DenModel.setEntrySetting(c, root.moduleName, name, value)
    })
    var next = {}
    var prev = root.settings
    if (prev && typeof prev === "object") {
      for (var k in prev) next[k] = prev[k]
    }
    next[name] = value
    root.settings = next
  }

  function tileDragStart(kind, id, handle, mx, my) {
    root.grabOffX = mx
    root.grabOffY = my
    root.dragKind = kind
    root.dragId = id
    root.dragActive = true
    root.ejectArmed = false
    root.trackDrag(handle, mx, my)
  }

  function trackDrag(handle, mx, my) {
    var popPoint
    try {
      popPoint = keyCatcher.mapFromItem(handle, mx, my)
    } catch (e) {
      return
    }
    root.dragGhostX = popPoint.x - root.grabOffX
    root.dragGhostY = popPoint.y - root.grabOffY
  }

  function tileDragMove(handle, mx, my) {
    if (!root.dragActive) return
    root.trackDrag(handle, mx, my)
    var popPoint
    try {
      popPoint = keyCatcher.mapFromItem(handle, mx, my)
    } catch (e) {
      return
    }
    root.updateEject(popPoint)
    if (root.dragKind === "plugin") {
      try {
        var screenPoint = handle.mapToItem(null, mx, my)
        root.updateBarDropTarget(screenPoint.x, screenPoint.y)
      } catch (e) {
      }
    }
    if (root.ejectArmed) {
      root.reorderTargetKey = ""
      root.reorderAfter = false
      return
    }
    var rp
    try {
      rp = bodyContent.mapFromItem(handle, mx, my)
    } catch (e) {
      return
    }
    root.computeReorderTargetFromPoint(rp)
  }

  function updateEject(p) {
    var pos = root.barPos
    var overFooter = p.x >= -8 && p.x <= keyCatcher.width + 8 && p.y >= footerRow.y - Style.space(2)
    var pastBarEdge = pos === "bottom" ? p.y > keyCatcher.height
      : pos === "left" ? p.x < 0
      : pos === "right" ? p.x > keyCatcher.width
      : p.y < 0
    root.ejectArmed = overFooter || pastBarEdge
  }

  // Live bar drop target while dragging a plugin tile: { region, anchorName,
  // after } or null.
  property var barDropTarget: null

  // Reorder preview while hovering the grid: the same-kind tile whose slot
  // the dragged tile would take.
  property string reorderTargetKey: ""
  property bool reorderAfter: false
  property real reorderBestDist: Infinity

  function computeReorderTargetFromPoint(rp) {
    var marginX = Style.space(10)
    var marginY = Style.space(10)
    if (rp.x < -marginX || rp.x > bodyContent.width + marginX
        || rp.y < -marginY || rp.y > bodyContent.height + marginY) {
      root.reorderTargetKey = ""
      root.reorderBestDist = Infinity
      return
    }

    var kindIsTray = root.dragKind === "tray"
    var cell = root.tileSize + root.gridSpacing
    var cols = Math.max(1, Math.floor((bodyContent.width + root.gridSpacing) / cell))
    var best = null
    var bestDist = Infinity
    var kids = bodyContent.children
    for (var i = 0; i < kids.length; i++) {
      var t = kids[i]
      if (t.tileIsTray === undefined || !t.visible) continue
      if (t.tileIsTray !== kindIsTray) continue
      if (String(t.key) === String(root.dragId)) continue
      var cx = t.x + t.width / 2
      var cy = t.y + t.height / 2
      var dx = rp.x - cx
      var dy = rp.y - cy
      var d = dx * dx + dy * dy
      if (d < bestDist) {
        bestDist = d
        var sameRow = Math.abs(dy) < root.tileSize / 2
        best = { key: String(t.key), after: sameRow ? dx > 0 : dy > 0 }
      }
    }

    var deadzone = cell * 0.55
    if (!best || bestDist > deadzone * deadzone) {
      root.reorderTargetKey = ""
      root.reorderBestDist = Infinity
      return
    }

    // Hysteresis: keep previous target if new dist isn't significantly closer
    if (root.reorderTargetKey && best.key !== root.reorderTargetKey
        && bestDist > root.reorderBestDist + Style.space(6) * Style.space(6)) {
      return
    }

    root.reorderTargetKey = best.key
    root.reorderAfter = best.after
    root.reorderBestDist = bestDist
  }

  function commitReorder(id, anchorKey, after) {
    if (!id || !anchorKey) return
    if (root.dragKind === "plugin") reorderPluginInList(id, anchorKey, after)
    else reorderTrayAppInList(id, anchorKey, after)
  }

  function reorderPluginInList(id, anchorId, after) {
    var list = root.configuredIds.slice()
    var fi = list.indexOf(String(id))
    var ti = list.indexOf(String(anchorId))
    if (fi === -1 || ti === -1) return
    list.splice(fi, 1)
    var idx = list.indexOf(String(anchorId))
    if (idx === -1) return
    var insertAt = Math.max(0, Math.min(after ? idx + 1 : idx, list.length))
    if (list[insertAt] === String(id)) return
    list.splice(insertAt, 0, String(id))
    root.persistWidgets(list)
  }

  function reorderTrayAppInList(id, anchorId, after) {
    // Overflow order is the persisted hidden order (captureOverflow keeps all
    // members there). A brand-new app may not be persisted yet, so pull any
    // missing overflow members in first; pinned ids stay excluded.
    var list = root.trayHiddenIds.slice()
    var members = root.trayOverflowItems
    for (var m = 0; m < members.length; m++) {
      var mid = String(members[m].id || "")
      if (!mid) continue
      if (root.trayPinnedIds.indexOf(mid) !== -1) continue
      if (list.indexOf(mid) === -1) list.push(mid)
    }
    var fi = list.indexOf(String(id))
    var ti = list.indexOf(String(anchorId))
    if (fi === -1 || ti === -1) return
    list.splice(fi, 1)
    var idx = list.indexOf(String(anchorId))
    if (idx === -1) return
    var insertAt = Math.max(0, Math.min(after ? idx + 1 : idx, list.length))
    if (list[insertAt] === String(id)) return
    list.splice(insertAt, 0, String(id))
    root.persistTrayState(root.trayPinnedIds, list)
  }

  function tileDragEnd() {
    // Capture every piece of drag state first — tileDragCancel() wipes it all.
    var kind = root.dragKind
    var id = root.dragId
    var target = root.barDropTarget
    var eject = root.ejectArmed
    var rAnchor = root.reorderTargetKey
    var rAfter = root.reorderAfter
    root.tileDragCancel()
    if (!id) return
    if (kind === "plugin") {
      if (target) {
        root.ejectPlugin(id, String(target.region), String(target.anchorName), target.after === true)
        return
      }
      if (eject) {
        root.ejectPlugin(id, "", "", false)
        return
      }
    } else {
      if (eject) {
        root.ejectTrayIcon(id)
        return
      }
    }
    if (rAnchor) {
      if (kind === "plugin") root.reorderPluginInList(id, rAnchor, rAfter)
      else root.reorderTrayAppInList(id, rAnchor, rAfter)
    }
  }

  function tileDragCancel() {
    root.dragKind = ""
    root.dragId = ""
    root.dragActive = false
    root.ejectArmed = false
    root.barDropTarget = null
    root.reorderTargetKey = ""
    root.reorderAfter = false
    root.reorderBestDist = Infinity
  }

  function ejectPlugin(id, region, anchorName, after) {
    var key = String(id || "")
    if (!key || key === root.moduleName) return
    var list = root.configuredIds.slice()
    var idx = list.indexOf(key)
    if (idx !== -1) list.splice(idx, 1)
    root.ejectToLayout(key, region, anchorName, after, list)
  }

  function ejectTrayIcon(id) {
    var key = String(id || "")
    if (!key) return
    var p = root.trayPinnedIds.slice()
    if (p.indexOf(key) === -1) p.push(key)
    var h = root.trayHiddenIds.slice()
    var idx = h.indexOf(key)
    if (idx !== -1) h.splice(idx, 1)
    root.persistTrayState(p, h)
  }

  // --- drag-out engine (plugins only) ------------------------------------------

  function updateBarDropTarget(lx, ly) {
    var win = button.QsWindow ? button.QsWindow.window : null
    if (!root.hostBar || !win) return

    var origin
    try {
      origin = root.hostBar.windowScreenPoint({ x: 0, y: 0 }, win)
    } catch (e) {
      return
    }

    var slots = root.hostBar.moduleSlots || []
    var best = null
    var bestDist = Infinity
    for (var i = 0; i < slots.length; i++) {
      var slot = slots[i]
      if (!slot || !slot.visible || slot.width <= 0 || slot.height <= 0) continue
      var name = String(slot.moduleName || "")
      if (!name || name === root.moduleName || name === root.dragId) continue

      var scene
      try {
        scene = slot.mapToItem(null, 0, 0)
      } catch (e2) {
        continue
      }
      var rx = origin.x + scene.x
      var ry = origin.y + scene.y

      var dx = Math.max(rx - lx, 0, lx - (rx + slot.width))
      var dy = Math.max(ry - ly, 0, ly - (ry + slot.height))
      var dist = dx * dx + dy * dy
      if (dist < bestDist) {
        bestDist = dist
        best = {
          region: String(slot.region || ""),
          anchorName: name,
          after: root.vertical ? ly > ry + slot.height / 2 : lx > rx + slot.width / 2,
          dist: dist
        }
      }
    }

    root.barDropTarget = best && bestDist <= Style.space(28) * Style.space(28) ? best : null
  }

  // --- external drop zone ------------------------------------------------------
  //
  // The bar natively press-drags any module (barDragSource + scene coords in
  // bar-window space). While such a drag is live we treat two regions as the
  // drawer's drop zone: the chevron itself, and — while the card is open —
  // the strip of screen just below the bar where the card sits. When the drag
  // ends over either, the source module is tucked into the drawer. A drop
  // exactly on our slot makes the bar try to reorder next to us first, which
  // is a safe no-op once the module left the layout.

  readonly property bool extDragActive: root.hostBar ? root.hostBar.barDragSource !== null : false
  property string extDragId: ""
  property bool extOverZone: false

  onExtDragActiveChanged: {
    if (root.extDragActive) {
      var slot = root.hostBar ? root.hostBar.barDragSource : null
      root.extDragId = slot && slot.moduleName ? String(slot.moduleName) : ""
      root.extOverZone = false
      return
    }
    var id = root.extDragId
    var over = root.extOverZone
    root.extDragId = ""
    root.extOverZone = false
    if (over && id && id !== root.moduleName && root.registryWidgets[id] && root.layoutHasId(id))
      root.setDrawer(id, true)
  }

  function updateExtZone() {
    if (!root.extDragActive || !root.hostBar) return
    var x = root.hostBar.barDragSceneX
    var y = root.hostBar.barDragSceneY

    // Chevron hit area, padded a little for forgiving drops.
    var pad = Style.space(3)
    var local
    try {
      local = button.mapFromItem(null, x, y)
    } catch (e) {
      return
    }
    if (local.x >= -pad && local.x <= button.width + pad
        && local.y >= -pad && local.y <= button.height + pad) {
      root.extOverZone = true
      return
    }

    if (!root.menuOpen) {
      root.extOverZone = false
      return
    }
    var win = button.QsWindow ? button.QsWindow.window : null
    var sx = x
    var sy = y
    if (win && typeof root.hostBar.windowScreenPoint === "function") {
      try {
        var sp = root.hostBar.windowScreenPoint({ x: x, y: y }, win)
        sx = sp.x
        sy = sp.y
      } catch (e2) {
      }
    }
    var cw = menuPopup.contentWidth
    var ch = menuPopup.drawnHeight
    var cardX = menuPopup.cardOrigin.x
    var cardY = menuPopup.cardOrigin.y
    root.extOverZone = sx >= cardX && sx <= cardX + cw && sy >= cardY - Style.space(4)
      && sy <= cardY + ch
  }

  Connections {
    target: root.hostBar
    function onBarDragSceneXChanged() { root.updateExtZone() }
    function onBarDragSceneYChanged() { root.updateExtZone() }
  }

  // --- icons -------------------------------------------------------------------
  //
  // There is no icon field in Omarchy's plugin system, so plugin faces come
  // from a fallback chain:
  //   1. "icons" overrides map on our layout entry,
  //   2. optional manifest icon (glyph string or image path),
  //   3. the widget's real bar glyph, extracted from the mounted instance,
  //   4. a builtin guess from the plugin's id/name,
  //   5. a letter avatar.
  // Tray tiles always use the item's real icon.

  function isPrivateUse(cp) {
    return (cp >= 0xE000 && cp <= 0xF8FF)
      || (cp >= 0xF0000 && cp <= 0xFFFFD)
      || (cp >= 0x100000 && cp <= 0x10FFFD)
  }

  function isSymbolChar(cp) {
    // Arrows and up: U+2000–U+218F is punctuation ("‹", "…") — not icon material.
    return (cp >= 0x2190 && cp <= 0x2BFF)
      || (cp >= 0x1F000 && cp <= 0x1FAFF)
      || (cp >= 0xFE00 && cp <= 0xFE0F) // variation selectors ("⌨️")
  }

  // Kept for override/manifest checks: a pure nerd-font glyph string.
  function isGlyphString(s) {
    if (!s || s.length === 0 || s.length > 8) return false
    var pts = root.codePoints(s)
    for (var i = 0; i < pts.length; i++) if (!root.isPrivateUse(pts[i])) return false
    return true
  }

  function codePoints(s) {
    var pts = []
    for (var i = 0; i < s.length; i++) {
      var cp = s.codePointAt(i)
      if (cp > 0xFFFF) i++
      pts.push(cp)
    }
    return pts
  }

  // Rank one candidate string: 0 = pure nerd-font glyph, 1 = glyph run that
  // can be stripped out of mixed text ("󰁁 Notifications" → "󰁁"),
  // 2 = plain Unicode symbol the font renders ("⌨"), -1 = unusable.
  function glyphTier(s) {
    var t = String(s || "")
    if (!t || t.length > 12) return { tier: -1, value: "" }
    var pts = root.codePoints(t)
    var allPua = true, anyPua = false, allUsable = true
    for (var i = 0; i < pts.length; i++) {
      if (root.isPrivateUse(pts[i])) anyPua = true
      else allPua = false
      if (!(root.isPrivateUse(pts[i]) || root.isSymbolChar(pts[i]))) allUsable = false
    }
    if (allPua) return { tier: 0, value: t }
    if (anyPua) {
      var stripped = ""
      for (var j = 0; j < pts.length; j++)
        if (root.isPrivateUse(pts[j])) stripped += String.fromCodePoint(pts[j])
      if (stripped) return { tier: 1, value: stripped }
    }
    if (allUsable && pts.length <= 2) return { tier: 2, value: t }
    return { tier: -1, value: "" }
  }

  // Breadth-first so the widget's main button glyph wins over nested ones;
  // among candidates, the lowest tier anywhere in the tree wins (first found
  // breaks ties).
  function findGlyphBFS(inst) {
    if (!inst) return null
    var queue = [inst]
    var best = null
    for (var qi = 0; qi < queue.length && (!best || best.tier > 0); qi++) {
      var item = queue[qi]
      if (!item || typeof item !== "object") continue
      var props = ["text", "iconText", "glyph", "icon"]
      for (var p = 0; p < props.length; p++) {
        var v = item[props[p]]
        if (typeof v !== "string") continue
        var c = root.glyphTier(v)
        if (c.tier !== -1 && (!best || c.tier < best.tier)) best = c
      }
      var kids = item.children
      if (kids) for (var i = 0; i < kids.length; i++) queue.push(kids[i])
    }
    return best ? best.value : ""
  }

  // Last-resort guesses for widgets with no discoverable icon at all,
  // matched against the plugin id and display name. The "icons" override map
  // always wins over these.
  readonly property var builtinGlyphs: {
    var m = {}
    m["keyboard"] = "\uf11c"
    m["window"] = "\uf2d0"
    m["scratch"] = "\uf120"
    m["terminal"] = "\uf120"
    m["notification"] = "\uf0a2"
    m["hotspot"] = "\uf1eb"
    m["wifi"] = "\uf1eb"
    m["network"] = "\uf0ac"
    m["wallpaper"] = "\uf03e"
    m["image"] = "\uf03e"
    m["theme"] = "\uf042"
    m["stats"] = "\uf2db"
    m["cpu"] = "\uf2db"
    m["system"] = "\uf2db"
    m["update"] = "\uf021"
    m["clipboard"] = "\uf0ea"
    m["media"] = "\uf001"
    m["music"] = "\uf001"
    m["translate"] = "\uf1ab"
    m["quran"] = "\uf636"
    // Brand-style icons drawn as vector shapes by their plugins — no glyph
    // exists in the widget tree to extract, so guess from the name instead.
    m["tailscale"] = "\uf00a" // FA "th": 3×3 grid, matches the dot-grid mark
    m["cloudflare"] = "\uf0c2"
    m["warp"] = "\uf0c2"
    m["cloud"] = "\uf0c2"
    m["vpn"] = "\uf3ed"
    m["dock"] = "\uf120"
    m["emoji"] = "\uf118"
    return m
  }

  function builtinGlyphFor(id, name) {
    var hay = (String(id || "") + " " + String(name || "")).toLowerCase()
    for (var key in root.builtinGlyphs) {
      if (hay.indexOf(key) !== -1) return root.builtinGlyphs[key]
    }
    return ""
  }

  function absoluteIconPath(id, value) {
    var v = String(value || "")
    if (v.indexOf("/") === 0 || v.indexOf("file:") === 0) return v
    var manifest = root.pluginManifest(id)
    var dir = manifest && manifest.__sourceDir ? String(manifest.__sourceDir) : ""
    return dir ? dir + "/" + v : v
  }

  function avatarLetter(name) {
    var n = String(name || "")
    for (var i = 0; i < n.length; i++) {
      var c = n.charAt(i)
      if (/[A-Za-z0-9]/.test(c)) return c.toUpperCase()
    }
    return "?"
  }

  function resolvePluginIcon(id) {
    void root.iconRevision
    var overrideValue = root.iconOverrides[String(id || "")]
    var declared = String(overrideValue || "")
    if (!declared) {
      var manifest = root.pluginManifest(id)
      declared = String((manifest && manifest.icon) || (manifest && manifest.barWidget && manifest.barWidget.icon) || "")
    }
    if (declared) {
      if (root.isGlyphString(declared)) return { kind: "glyph", value: declared }
      return { kind: "image", value: root.absoluteIconPath(id, declared) }
    }
    var cached = root.iconCache[String(id || "")]
    if (cached) return cached
    var guessed = root.builtinGlyphFor(id, root.displayName(id))
    if (guessed) return { kind: "glyph", value: guessed }
    return { kind: "letter", value: root.avatarLetter(root.displayName(id)) }
  }

  property var iconCache: ({})

  function computePluginIcon(key, item) {
    var extracted = root.findGlyphBFS(item || root.mountedItem(key))
    if (extracted) return { kind: "glyph", value: extracted }
    var guessed = root.builtinGlyphFor(key, root.displayName(key))
    if (guessed) return { kind: "glyph", value: guessed }
    return { kind: "letter", value: root.avatarLetter(root.displayName(key)) }
  }

  function refreshPluginIcon(id, item) {
    var key = String(id || "")
    if (!key) return
    var next = Object.assign({}, root.iconCache)
    next[key] = root.computePluginIcon(key, item)
    root.iconCache = next
  }

  function refreshAllPluginIcons() {
    var next = Object.assign({}, root.iconCache)
    for (var i = 0; i < root.hiddenIds.length; i++) {
      var key = String(root.hiddenIds[i] || "")
      if (key) next[key] = root.computePluginIcon(key, null)
    }
    root.iconCache = next
  }

  // Bumped whenever the card opens so dynamic glyphs (mute states, VPN icons)
  // are re-extracted fresh instead of frozen at mount time.
  property int iconRevision: 0

  // --- menu state --------------------------------------------------------------

  property bool menuOpen: false
  readonly property bool opened: menuOpen

  function open() {
    root.tileDragCancel()
    root.resizeEnd(false)
    root.hoveredTileLabel = ""
    root.selectedIndex = -1
    if (root.trayMenuMode) root.closeTrayMenu()
    root.iconRevision++
    root.refreshAllPluginIcons()
    // Land on the tile grid even if shell.json holds an off-grid size; the
    // persisted values are only rewritten by an actual resize gesture.
    root.popupWidth = root.snapWidthToCols(root.colsForUnits(root.popupWidth))
    root.popupHeight = root.snapHeightToRows(root.rowsForUnits(root.popupHeight))
    root.menuOpen = true
  }

  function close() {
    root.tileDragCancel()
    root.resizeEnd(false)
    root.hoveredTileLabel = ""
    if (root.trayMenuMode) root.closeTrayMenu()
    root.menuOpen = false
    root.refreshMountedSettings()
    root.manageRevision++
    root.selectedIndex = -1
  }

  property bool popoutSwitchClosing: false

  function closeForPopoutSwitch() {
    root.popoutSwitchClosing = true
    root.close()
    Qt.callLater(function() { root.popoutSwitchClosing = false })
  }

  // Kept as the cheap "config changed" tick used by the live-config readers.
  property int manageRevision: 0

  // --- layout ------------------------------------------------------------------

  implicitWidth: barContent.implicitWidth
  implicitHeight: barContent.implicitHeight

  // The chevron points toward wherever the overflow appears, based purely on
  // where the bar sits: top bar -> down, bottom -> up, left -> right,
  // right -> left.
  readonly property string chevronGlyph: root.vertical
    ? (bar && bar.position === "left" ? "\uf054" : "\uf053")
    : (bar && bar.position === "bottom" ? "\uf077" : "\uf078")

  ListModel { id: hiddenSlotModel }

  function syncHiddenSlots() {
    var ids = root.configuredIds || []
    var wanted = {}
    for (var i = 0; i < ids.length; i++) wanted[ids[i]] = true
    for (var r = hiddenSlotModel.count - 1; r >= 0; r--) {
      if (!wanted[hiddenSlotModel.get(r).widgetId]) hiddenSlotModel.remove(r)
    }
    var present = {}
    for (var p = 0; p < hiddenSlotModel.count; p++) present[hiddenSlotModel.get(p).widgetId] = true
    for (var a = 0; a < ids.length; a++) {
      if (!present[ids[a]]) hiddenSlotModel.append({ widgetId: ids[a] })
    }
  }

  onConfiguredIdsChanged: root.syncHiddenSlots()

  // Invisible host at the button's spot: tucked-away plugins stay mounted here
  // so their services keep running and their panels can be toggled anchored
  // under the drawer.
  Item {
    id: hiddenHost
    x: barContent.x + button.x
    y: barContent.y + button.y
    width: button.width
    height: button.height
    visible: false

    Repeater {
      model: hiddenSlotModel
      DrawerWidget {}
    }
  }

  // Listen to the live StatusNotifier objects even while their tiles are
  // tucked into Den. This catches WeChat's NewIcon-driven unread blink.
  Instantiator {
    model: root.liveTrayItems
    delegate: Connections {
      required property var modelData
      target: modelData
      function onIconChanged() {
        root.noteAttentionIconChange(modelData)
      }
    }
  }

  Row {
    id: barContent
    anchors.verticalCenter: parent.verticalCenter

    Repeater {
      model: root.attentionTrayItems
      AttentionTrayButton {}
    }

    BarIconButton {
      id: button
      bar: root.hostBar
      scale: root.extOverZone ? 1.18 : 1.0
      Behavior on scale {
        NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
      }
      text: root.chevronGlyph
      textRotation: root.menuOpen ? 180 : 0
      Behavior on textRotation {
        NumberAnimation { duration: Style.duration(180); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
      }
      tooltipText: "Den"
      onPressed: function(b) {
        if (b !== Qt.LeftButton) return
        if (root.menuOpen) root.close()
        else root.open()
      }
    }
  }

  Rectangle {
    x: barContent.x + button.x
    y: barContent.y + button.y
    width: button.width
    height: button.height
    anchors.margins: -Style.space(2)
    radius: Math.max(4, Style.cornerRadius)
    color: Util.alpha(Commons.Color.accent, root.extOverZone ? 0.45 : 0.22)
    border.width: root.extOverZone ? 1.5 : 1
    border.color: Commons.Color.accent
    visible: root.extOverZone || root.extDragActive
  }

  property var mountedMap: ({})

  function registerMounted(id, item) {
    var m = root.mountedMap
    m[id] = item
    root.mountedMap = m
    root.refreshPluginIcon(id, item)
  }

  function unregisterMounted(id) {
    var m = root.mountedMap
    delete m[id]
    root.mountedMap = m
  }

  function mountedItem(id) {
    return root.mountedMap[id]
  }

  function openWidget(id) {
    id = String(id || "")
    var w = root.mountedItem(id)
    if (w) {
      var toggled = false
      if (typeof w.toggle === "function") {
        w.toggle()
        toggled = true
      } else if ("popupOpen" in w) {
        w.popupOpen = !w.popupOpen
        toggled = true
      } else if ("opened" in w && typeof w.open === "function" && typeof w.close === "function") {
        if (w.opened) w.close()
        else w.open()
        toggled = true
      } else if ("menuOpen" in w && typeof w.open === "function" && typeof w.close === "function") {
        if (w.menuOpen) w.close()
        else w.open()
        toggled = true
      } else if (typeof w.open === "function" && typeof w.close === "function") {
        w.open()
        toggled = true
      }
      if (!toggled && root.hostBar && typeof root.hostBar.shell.toggle === "function") {
        root.hostBar.shell.toggle(id, "{}")
      }
    }
    if (root.menuOpen) root.close()
  }

  component DrawerWidget: Item {
    id: slot
    required property int index
    required property string widgetId
    property var ownedBarApi: null
    readonly property var registryEntry: root.registryWidgets[widgetId] || null
    readonly property var component: registryEntry ? registryEntry.component : null
    readonly property string entryUrl: {
      if (component || !registryEntry) return ""
      var reg = root.hostBar && root.hostBar.shell && root.hostBar.shell.pluginRegistry
      var manifest = root.pluginManifest(widgetId)
      return reg && manifest ? String(reg.entryPointUrl(manifest, "barWidget") || "") : ""
    }

    function syncLoader() {
      if (slot.component) {
        if (loader.sourceComponent !== slot.component) loader.sourceComponent = slot.component
      } else if (slot.entryUrl) {
        if (String(loader.source) !== slot.entryUrl) loader.source = slot.entryUrl
      } else {
        loader.sourceComponent = null
        loader.source = ""
      }
    }

    onComponentChanged: syncLoader()
    onEntryUrlChanged: syncLoader()
    Component.onCompleted: syncLoader()

    implicitWidth: loader.item ? loader.item.implicitWidth : button.implicitWidth
    implicitHeight: loader.item ? loader.item.implicitHeight : button.implicitHeight

    Loader {
      id: loader
      anchors.fill: parent
      asynchronous: true
      onItemChanged: {
        if (!item) {
          root.unregisterMounted(slot.widgetId)
          if (slot.ownedBarApi) slot.ownedBarApi.destroy()
          slot.ownedBarApi = null
        }
      }
      onLoaded: {
        var w = loader.item
        if (!w) return
        if ("bar" in w) w.bar = root.barForWidget(slot.widgetId, slot, w)
        if ("moduleName" in w) w.moduleName = slot.widgetId
        if ("settings" in w) w.settings = root.settingsFor(slot.widgetId)
        if ("anchorItem" in w) w.anchorItem = root.button
        root.registerMounted(slot.widgetId, w)
      }
    }

    Component.onDestruction: {
      if (root) root.unregisterMounted(slot.widgetId)
    }
  }

  // Edge/corner resize affordance: an invisible strip along one side of the
  // card that lights up with a soft accent pill on hover and drags the given
  // axis live. Each instance declares wSign/hSign (+1 or -1) indicating which
  // direction dragging grows the popup. Screen-space cursor tracking lives at
  // root level — this component just tells root which axis+direction to use.
  component ResizeEdge: MouseArea {
    id: edge
    property string axis: "h"
    property real wSign: 0
    property real hSign: 0
    property bool horizontalPill: true

    z: 40
    enabled: root.menuOpen && !root.dragActive && !root.extDragActive
    acceptedButtons: Qt.LeftButton
    hoverEnabled: true
    preventStealing: true

    onPressed: function(mouse) {
      var p = edge.mapToItem(null, mouse.x, mouse.y)
      root.resizeBegin(edge.axis, edge.wSign, edge.hSign, p.x, p.y)
    }
    onPositionChanged: function(mouse) {
      if (!pressed) return
      var p = edge.mapToItem(null, mouse.x, mouse.y)
      root.resizePointerMove(p.x, p.y)
    }
    onReleased: root.resizeEnd(true)
    onCanceled: root.resizeEnd(false)
    onDoubleClicked: root.resizeReset(edge.axis)

    Rectangle {
      anchors.centerIn: parent
      width: edge.horizontalPill ? Style.space(30) : Style.space(3)
      height: edge.horizontalPill ? Style.space(3) : Style.space(30)
      radius: Math.min(width, height) / 2
      color: Util.alpha(Commons.Color.accent, edge.pressed ? 0.70 : 0.32)
      opacity: edge.containsMouse || edge.pressed ? 1 : 0
      Behavior on opacity {
        NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
      }
    }
  }

  // --- dropdown card -----------------------------------------------------------

  KeyboardPanel {
    id: menuPopup
    anchorItem: button
    owner: root
    bar: root.hostBar
    open: root.menuOpen
    focusTarget: keyCatcher
    // Tighter than the shell default (14): the tile grid should hug the card.
    padding: Style.space(3)
    // Click-away dismissal routes through owner.close(), but a lost release
    // (e.g. the shell restarting mid-gesture) could otherwise leave the eject
    // strip stuck on screen.
    onVisibleChanged: {
      if (!visible) {
        if (root.dragActive) root.tileDragEnd()
        else root.tileDragCancel()
        root.resizeEnd(false)
      }
    }
    contentWidth: menuPopup.fittedContentWidth(root.popupWidthPx)
    // Desired height accounts for header visibility: when collapsed the grid
    // tiles sit right under the card's top edge.
    contentHeight: menuPopup.fittedContentHeight(
      (headerRow.visible ? headerRow.height + menuColumn.spacing : 0)
      + bodyFlick.height
      + (footerRow.visible ? menuColumn.spacing + footerRow.height : 0),
      root.popupHeightPx)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: {
        if (root.trayMenuMode) {
          if (root.submenuDepth > 0) root.leaveSubmenu()
          else root.closeTrayMenu()
        } else root.close()
      }
      onMoveRequested: function(dx, dy) { root.moveKeyboardSelection(dx, dy) }
      onActivateRequested: root.activateKeyboardSelection()

    // --- edge resize handles -------------------------------------------------
    // All four edges and four corners. Each edge declares its own growth
    // direction: dragging outward from the popup center = grow.
    // Corners (z:41) take priority over edges (z:40) in overlap areas.

    // Top edge — drag up grows taller
    ResizeEdge {
      axis: "h"
      hSign: -1
      horizontalPill: true
      cursorShape: Qt.SizeVerCursor
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.topMargin: -menuPopup.padding
      height: Style.space(7)
    }

    // Bottom edge — drag down grows taller
    ResizeEdge {
      axis: "h"
      hSign: 1
      horizontalPill: true
      cursorShape: Qt.SizeVerCursor
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.bottomMargin: -menuPopup.padding
      height: Style.space(7)
    }

    // Left edge — drag left grows wider
    ResizeEdge {
      axis: "w"
      wSign: -1
      horizontalPill: false
      cursorShape: Qt.SizeHorCursor
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      anchors.left: parent.left
      anchors.leftMargin: -menuPopup.padding
      width: Style.space(7)
    }

    // Right edge — drag right grows wider
    ResizeEdge {
      axis: "w"
      wSign: 1
      horizontalPill: false
      cursorShape: Qt.SizeHorCursor
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      anchors.right: parent.right
      anchors.rightMargin: -menuPopup.padding
      width: Style.space(7)
    }

    // Top-left corner — drag up-left grows both
    ResizeEdge {
      axis: "wh"
      wSign: -1
      hSign: -1
      cursorShape: Qt.SizeFDiagCursor
      z: 41
      anchors.left: parent.left
      anchors.top: parent.top
      anchors.leftMargin: -menuPopup.padding
      anchors.topMargin: -menuPopup.padding
      width: Style.space(14)
      height: Style.space(14)
    }

    // Top-right corner — drag up-right grows both
    ResizeEdge {
      axis: "wh"
      wSign: 1
      hSign: -1
      cursorShape: Qt.SizeBDiagCursor
      z: 41
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.rightMargin: -menuPopup.padding
      anchors.topMargin: -menuPopup.padding
      width: Style.space(14)
      height: Style.space(14)
    }

    // Bottom-left corner — drag down-left grows both
    ResizeEdge {
      axis: "wh"
      wSign: -1
      hSign: 1
      cursorShape: Qt.SizeBDiagCursor
      z: 41
      anchors.left: parent.left
      anchors.bottom: parent.bottom
      anchors.leftMargin: -menuPopup.padding
      anchors.bottomMargin: -menuPopup.padding
      width: Style.space(14)
      height: Style.space(14)
    }

    // Bottom-right corner — drag down-right grows both
    ResizeEdge {
      axis: "wh"
      wSign: 1
      hSign: 1
      cursorShape: Qt.SizeFDiagCursor
      z: 41
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.rightMargin: -menuPopup.padding
      anchors.bottomMargin: -menuPopup.padding
      width: Style.space(14)
      height: Style.space(14)
    }

    Column {
      id: menuColumn
      anchors.fill: parent
      spacing: Style.space(4)

      Item {
        id: headerRow
        width: menuColumn.width
        visible: root.trayMenuMode
        height: root.trayMenuMode ? Style.space(28) : 0
        implicitHeight: Style.space(28)

        Rectangle {
          id: backBtn
          visible: root.trayMenuMode
          anchors.verticalCenter: parent.verticalCenter
          anchors.verticalCenterOffset: -Style.space(2)
          anchors.left: parent.left
          width: backBtnText.implicitWidth + Style.space(12)
          height: Style.space(22)
          radius: Math.max(3, Style.cornerRadius)
          color: backBtnMouse.containsMouse ? Style.hoverFillFor(root.foreground, root.foreground) : "transparent"
          Behavior on color { ColorAnimation { duration: Style.duration(80) } }

          Text {
            id: backBtnText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: "\u2039 Back"
            color: backBtnMouse.containsMouse ? root.foreground : Qt.darker(root.foreground, 1.2)
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          MouseArea {
            id: backBtnMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              if (root.menuLevelSettling) return
              if (root.submenuDepth > 0) {
                bodyFlick.contentY = 0
                root.leaveSubmenu()
              } else {
                root.closeTrayMenu()
              }
            }
          }
        }

        Item {
          id: titleRow
          visible: root.trayMenuMode
          anchors.verticalCenter: backBtn.verticalCenter
          anchors.left: backBtn.right
          anchors.leftMargin: Style.space(8)
          anchors.right: parent.right
          anchors.rightMargin: Style.space(6)
          height: Style.space(22)

          Text {
            id: titleText
            visible: root.trayMenuMode
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, Math.max(0, titleRow.width - (headerIcon.visible ? headerIcon.width + Style.space(5) : 0)))
            horizontalAlignment: Text.AlignRight
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: root.submenuDepth > 0 ? root.currentTitle : root.activeTrayName
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.bold: true
          }

          TrayIcon {
            id: headerIcon
            visible: root.trayMenuMode && root.submenuDepth === 0 && !!root.activeTrayItem
            anchors.right: titleText.left
            anchors.rightMargin: Style.space(5)
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(14)
            height: Style.space(14)
            icon: root.activeTrayItem ? root.activeTrayItem.icon : ""
          }
        }

        Rectangle {
          visible: root.trayMenuMode
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          height: 1
          color: Commons.Color.popups.border
          opacity: 0.35
        }
      }

      Flickable {
        id: bodyFlick
        width: menuColumn.width
        height: {
          if (root.trayMenuMode)
            return Math.min(menuCol.implicitHeight, root.popupBodyMaxPx)
          // gridBodyHeight() already caps at popupBodyMaxPx (the persisted/
          // resized ceiling) and floors at the empty-state hint height, so
          // this shrinks to fit a handful of tiles while still respecting
          // a manually resized (or default) maximum.
          return root.gridBodyHeight()
        }
        contentWidth: width
        contentHeight: Math.max(root.trayMenuMode
          ? menuCol.implicitHeight
          : (root.denTileCount > 0 ? bodyContent.implicitHeight : emptyHint.implicitHeight), height)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height && !root.dragActive

        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        // Icon-grid view.
        Column {
          id: gridCol
          enabled: !root.trayMenuMode
          visible: opacity > 0
          opacity: root.trayMenuMode ? 0 : 1
          x: root.trayMenuMode ? -Style.space(8) : 0
          Behavior on opacity {
            NumberAnimation { duration: Style.duration(150); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }
          Behavior on x {
            NumberAnimation { duration: Style.duration(150); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }
          width: bodyFlick.width
          spacing: 0

          Flow {
            id: bodyContent
            width: gridCol.width
            spacing: root.gridSpacing
            move: Transition {
              NumberAnimation { properties: "x,y"; duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
            }

            Repeater {
              model: root.trayOverflowItems
              DrawerTile { tileIsTray: true }
            }

            Repeater {
              model: root.hiddenIds
              DrawerTile { tileIsTray: false }
            }
          }

          Text {
            id: emptyHint
            visible: root.denTileCount === 0
            width: gridCol.width
            text: "Nothing tucked away.\nHold a bar widget and drop it\non the chevron to hide it."
            horizontalAlignment: Text.AlignHCenter
            color: Qt.darker(root.foreground, 1.5)
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.italic: true
            wrapMode: Text.WordWrap
          }
        }

        // Inline app-menu view: swaps in for the grid when a tray tile's
        // menu is opened, submenus drill down in place.
        Column {
          id: menuCol
          enabled: root.trayMenuMode
          visible: opacity > 0
          opacity: root.trayMenuMode ? 1 : 0
          x: root.trayMenuMode ? 0 : Style.space(8)
          Behavior on opacity {
            NumberAnimation { duration: Style.duration(150); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }
          Behavior on x {
            NumberAnimation { duration: Style.duration(150); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }
          width: bodyFlick.width
          spacing: 0

          Repeater {
            model: root.currentChildren
            TrayMenuRow {}
          }
        }
      }

      Item {
        id: footerRow
        visible: !root.trayMenuMode
        width: menuColumn.width
        height: root.trayMenuMode ? 0 : Style.space(22)

        Text {
          id: footerLabel
          anchors.verticalCenter: parent.verticalCenter
          anchors.left: parent.left
          anchors.right: countLabel.visible ? countLabel.left : parent.right
          anchors.rightMargin: Style.space(8)
          height: parent.height
          verticalAlignment: Text.AlignVCenter
          horizontalAlignment: Text.AlignHCenter
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: root.hoveredTileLabel
          color: Qt.darker(root.foreground, 1.35)
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          opacity: root.dragActive ? 0 : 1
          Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
        }

        Text {
          id: countLabel
          visible: !root.trayMenuMode
          anchors.verticalCenter: parent.verticalCenter
          anchors.right: parent.right
          textFormat: Text.PlainText
          text: {
            var total = root.trayOverflowItems.length + root.hiddenIds.length
            return total > 0 ? String(total) : ""
          }
          color: Qt.darker(root.foreground, 1.5)
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          opacity: root.dragActive ? 0 : 1
          Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
        }

        Rectangle {
          id: ejectStrip
          anchors.fill: parent
          radius: Math.max(3, Style.cornerRadius)
          color: Util.alpha(Commons.Color.accent, root.ejectArmed || root.barDropTarget ? 0.36 : 0.14)
          border.width: root.ejectArmed || root.barDropTarget ? 1.5 : 1
          border.color: Commons.Color.accent
          opacity: root.dragActive ? 1 : 0
          visible: opacity > 0
          Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
          Behavior on color { ColorAnimation { duration: Style.duration(100) } }

          Text {
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: Style.space(6)
            anchors.rightMargin: Style.space(6)
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: {
              if (root.dragKind === "plugin") {
                var t = root.barDropTarget
                if (t) return (t.after ? "After " : "Before ") + root.displayName(String(t.anchorName))
                if (root.ejectArmed) return "Release to show on bar"
              }
              if (root.dragKind === "tray" && root.ejectArmed) return "Release to pin on bar"
              if (root.reorderTargetKey) return "Move here"
              return "Drop here or drag to bar"
            }
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: root.ejectArmed || !!root.barDropTarget
          }
        }
      }
    }

    EdgeMist {
      z: 20
      x: menuColumn.x + bodyFlick.x
      y: menuColumn.y + bodyFlick.y
      width: bodyFlick.width
      height: Style.space(18)
      tint: Commons.Color.popups.background
      opacity: bodyFlick.contentY > 2 ? 1 : 0
      visible: opacity > 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }
    }

    EdgeMist {
      z: 20
      edge: "bottom"
      x: menuColumn.x + bodyFlick.x
      y: menuColumn.y + bodyFlick.y + bodyFlick.height - height
      width: bodyFlick.width
      height: Style.space(18)
      tint: Commons.Color.popups.background
      opacity: bodyFlick.contentHeight > bodyFlick.height && bodyFlick.contentY + bodyFlick.height < bodyFlick.contentHeight - 2 ? 1 : 0
      visible: opacity > 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }
    }

    Rectangle {
      id: dragGhost
      visible: root.dragActive
      z: 35
      x: root.dragGhostX
      y: root.dragGhostY
      width: root.tileSize
      height: root.tileSize
      radius: Math.max(4, Style.cornerRadius)
      color: Util.alpha(Commons.Color.accent, 0.30)
      border.width: 1.5
      border.color: Commons.Color.accent
      opacity: root.ejectArmed ? 0.75 : 0.95
      scale: root.dragActive ? 1.06 : 1.0
      Behavior on scale {
        NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
      }

      TileFace {
        id: ghostFace
        anchors.fill: parent
        faceKind: root.dragKind
        faceItem: root.dragKind === "tray" ? root.trayItemById(root.dragId) : null
        faceInfo: root.dragKind === "plugin" ? root.resolvePluginIcon(root.dragId) : null
      }
    }
    }
  }


  property string hoveredTileLabel: ""

  function tileAtSelection(index) {
    var tiles = bodyContent.children
    for (var i = 0; i < tiles.length; i++) {
      var tile = tiles[i]
      if (tile.tileIsTray === undefined || !tile.visible) continue
      var slot = tile.tileIsTray ? tile.index : root.trayOverflowItems.length + tile.index
      if (slot === index) return tile
    }
    return null
  }

  function ensureSelectionVisible(item) {
    if (!item || bodyFlick.contentHeight <= bodyFlick.height) return
    var top = item.y
    var bottom = top + item.height
    var maxY = Math.max(0, bodyFlick.contentHeight - bodyFlick.height)
    if (top < bodyFlick.contentY) bodyFlick.contentY = Math.max(0, top)
    else if (bottom > bodyFlick.contentY + bodyFlick.height) bodyFlick.contentY = Math.min(maxY, bottom - bodyFlick.height)
  }

  function moveKeyboardSelection(dx, dy) {
    if (root.trayMenuMode) {
      var rows = menuCol.children
      var eligible = []
      var rowByIndex = {}
      for (var i = 0; i < rows.length; i++) {
        var row = rows[i]
        if (row.index !== undefined && row.visible && !row.modelData.isSeparator && row.modelData.enabled) {
          eligible.push(row.index)
          rowByIndex[row.index] = row
        }
      }
      if (!eligible.length) return
      var current = eligible.indexOf(root.selectedIndex)
      var next = current < 0 ? 0 : Math.max(0, Math.min(eligible.length - 1, current + (dy || dx)))
      root.selectedIndex = eligible[next]
      root.ensureSelectionVisible(rowByIndex[root.selectedIndex])
      return
    }
    var count = root.denTileCount
    if (!count) return
    var cell = root.tileSize + root.gridSpacing
    var cols = Math.max(1, Math.floor((bodyContent.width + root.gridSpacing) / cell))
    var currentIndex = root.selectedIndex
    var nextIndex = currentIndex < 0 ? 0 : Math.max(0, Math.min(count - 1, currentIndex + dx + dy * cols))
    root.selectedIndex = nextIndex
    var tile = root.tileAtSelection(nextIndex)
    if (tile) {
      root.hoveredTileLabel = tile.tileLabel
      root.ensureSelectionVisible(tile)
    }
  }

  function activateKeyboardSelection() {
    if (root.trayMenuMode) {
      var rows = menuCol.children
      for (var i = 0; i < rows.length; i++) {
        var row = rows[i]
        if (row.index !== root.selectedIndex || !row.visible || row.modelData.isSeparator || !row.modelData.enabled) continue
        if (root.menuLevelSettling) return
        if (row.modelData.hasChildren) {
          bodyFlick.contentY = 0
          root.enterSubmenu(row.modelData, row.rowText)
        } else {
          row.modelData.triggered()
          root.close()
        }
        return
      }
      return
    }
    var tile = root.tileAtSelection(root.selectedIndex)
    if (!tile) return
    if (tile.tileIsTray) {
      if (tile.modelData.onlyMenu) root.openTrayMenu(tile.modelData, tile, { x: tile.width / 2, y: tile.height / 2 })
      else tile.modelData.activate()
    } else root.openWidget(tile.pluginId)
  }

  // --- tile components ---------------------------------------------------------

  component TileFace: Item {
    id: face
    property string faceKind: ""
    property var faceItem: null
    property var faceInfo: null

    TrayIcon {
      anchors.centerIn: parent
      width: Style.space(19)
      height: Style.space(19)
      icon: face.faceItem ? face.faceItem.icon : ""
      visible: face.faceKind === "tray"
    }

    Image {
      visible: face.faceKind === "plugin" && face.faceInfo && face.faceInfo.kind === "image"
      anchors.centerIn: parent
      width: Style.space(20)
      height: Style.space(20)
      fillMode: Image.PreserveAspectFit
      sourceSize.width: Math.round(width * Screen.devicePixelRatio)
      sourceSize.height: Math.round(height * Screen.devicePixelRatio)
      // Plugin faces need real file access (file:, paths) but reject embedded
      // payloads (data:, qrc:, blob:) and network schemes.
      source: face.faceInfo && face.faceInfo.kind === "image"
        ? String(root.safeFaceSource(face.faceInfo.value) || "") : ""
    }

    OpticalGlyph {
      visible: face.faceKind === "plugin" && face.faceInfo && face.faceInfo.kind === "glyph"
      anchors.fill: parent
      text: face.faceInfo && face.faceInfo.kind === "glyph" ? String(face.faceInfo.value || "") : ""
      color: root.foreground
      paintedSize: Style.space(18)
      fontSize: Math.round(root.tileSize * 0.56)
      fontFamily: root.fontFamily
    }

    Rectangle {
      visible: face.faceKind === "plugin" && face.faceInfo && face.faceInfo.kind === "letter"
      anchors.centerIn: parent
      width: Style.space(24)
      height: Style.space(24)
      radius: width / 2
      color: Util.alpha(Commons.Color.accent, 0.32)

      Text {
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: face.faceInfo && face.faceInfo.kind === "letter" ? String(face.faceInfo.value || "?") : "?"
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Math.round(root.tileSize * 0.38)
        font.bold: true
      }
    }
  }

  component DrawerTile: Rectangle {
    id: tile
    required property int index
    required property var modelData
    property bool tileIsTray: false

    // Which Repeater this delegate came from; tray items are objects with an
    // .id, plugin entries are plain id strings.
    readonly property string trayId: tileIsTray ? String(modelData.id || "") : ""
    readonly property string pluginId: !tileIsTray ? String(modelData || "") : ""
    readonly property string key: tileIsTray ? trayId : pluginId
    readonly property string tileLabel: tileIsTray
      ? root.trayItemName(modelData)
      : root.displayName(pluginId)

    width: root.tileSize
    height: root.tileSize
    radius: Math.max(4, Style.cornerRadius)
    color: root.dragActive
      ? (root.dragId === key ? Util.alpha(Commons.Color.accent, 0.30) : "transparent")
      : (tileMouse.containsMouse
          ? Style.hoverFillFor(root.foreground, root.foreground)
          : "transparent")
    Behavior on color { ColorAnimation { duration: Style.duration(100) } }
    scale: tileMouse.pressed && !root.dragActive ? 0.92 : 1.0
    Behavior on scale { NumberAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }
    border.width: root.dragActive && root.dragId === key ? 1.5 : 0
    border.color: Commons.Color.accent

    opacity: root.dragActive && root.dragId === key ? 0.45 : 1.0

    Rectangle {
      anchors.fill: parent
      radius: tile.radius
      color: "transparent"
      border.width: 1.5
      border.color: Commons.Color.accent
      visible: !root.trayMenuMode && root.selectedIndex === (tile.tileIsTray ? tile.index : root.trayOverflowItems.length + tile.index)
      z: 2
    }

    Rectangle {
      x: root.reorderAfter ? parent.width - width : 0
      width: 2
      height: parent.height
      radius: 1
      color: Commons.Color.accent
      visible: root.dragActive && root.reorderTargetKey === tile.key
      z: 3
    }

    TileFace {
      anchors.fill: parent
      faceKind: tile.tileIsTray ? "tray" : "plugin"
      faceItem: tile.tileIsTray ? tile.modelData : null
      faceInfo: tile.tileIsTray ? null : root.resolvePluginIcon(tile.pluginId)
    }

    MouseArea {
      id: tileMouse
      anchors.fill: parent
      hoverEnabled: true
      preventStealing: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      cursorShape: root.dragActive ? Qt.ClosedHandCursor : Qt.PointingHandCursor

      property real pressX: 0
      property real pressY: 0
      property bool moved: false

      onEntered: {
        root.selectedIndex = -1
        root.hoveredTileLabel = tile.tileLabel
      }
      onExited: if (root.hoveredTileLabel === tile.tileLabel) root.hoveredTileLabel = ""

      onPressed: function(mouse) {
        if (mouse.button !== Qt.LeftButton) return
        tileMouse.moved = false
        tileMouse.pressX = mouse.x
        tileMouse.pressY = mouse.y
      }

      onPositionChanged: function(mouse) {
        if (!(mouse.buttons & Qt.LeftButton)) return
        if (!tileMouse.moved) {
          var dist = Math.abs(mouse.x - tileMouse.pressX) + Math.abs(mouse.y - tileMouse.pressY)
          if (dist < root.dragThreshold) return
          tileMouse.moved = true
          // Arming happens lazily: a plain click never touches drag state.
          root.tileDragStart(tile.tileIsTray ? "tray" : "plugin", tile.key, tileMouse, mouse.x, mouse.y)
        }
        root.tileDragMove(tileMouse, mouse.x, mouse.y)
      }

      onReleased: {
        if (root.dragActive) root.tileDragEnd()
      }

      onCanceled: root.tileDragCancel()

      onClicked: function(mouse) {
        if (mouse.button === Qt.RightButton) {
          mouse.accepted = true
          if (tileMouse.moved) return
          if (tile.tileIsTray) root.openTrayMenu(tile.modelData, tile, mouse)
          else root.ejectPlugin(tile.pluginId)
        } else if (mouse.button === Qt.MiddleButton) {
          if (tile.tileIsTray) tile.modelData.secondaryActivate()
        } else if (!tileMouse.moved) {
          if (tile.tileIsTray) {
            if (tile.modelData.onlyMenu) root.openTrayMenu(tile.modelData, tile, mouse)
            else tile.modelData.activate()
          } else {
            root.openWidget(tile.pluginId)
          }
        }
      }

      onWheel: function(wheel) {
        if (tile.tileIsTray) tile.modelData.scroll(wheel.angleDelta.y, false)
      }
    }
  }

  // Renders a tray icon, recoloring symbolic icons to the foreground.
  component TrayIcon: Item {
    id: trayIconRoot
    required property var icon
    readonly property bool symbolic: root.iconIsSymbolic(icon)

    Image {
      id: trayIconImage
      anchors.fill: parent
      fillMode: Image.PreserveAspectFit
      sourceSize.width: Math.round(Math.min(width, height) * Screen.devicePixelRatio)
      sourceSize.height: Math.round(Math.min(width, height) * Screen.devicePixelRatio)
      source: root.safeIconSource(trayIconRoot.icon)
      visible: !trayIconRoot.symbolic
      layer.enabled: trayIconRoot.symbolic
    }

    MultiEffect {
      anchors.fill: trayIconImage
      source: trayIconImage
      visible: trayIconRoot.symbolic
      colorization: 1.0
      colorizationColor: root.foreground
    }
  }

  // An attention-requesting hidden tray item sits immediately before Den's
  // chevron. It still uses the app's live StatusNotifier icon, so WeChat's
  // own blink animation remains visible, and disappears as soon as the app
  // returns to Active.
  component AttentionTrayButton: BarIconButton {
    id: attentionButton
    required property var modelData
    bar: root.hostBar
    tooltipText: root.trayTooltip(modelData)
    iconComponent: Component {
      TrayIcon {
        width: Style.space(12)
        height: Style.space(12)
        icon: attentionButton.modelData.icon
      }
    }
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton) attentionButton.modelData.secondaryActivate()
      else if (attentionButton.modelData.onlyMenu) {
        root.openTrayMenu(attentionButton.modelData, attentionButton, { x: width / 2, y: height / 2 })
      } else if (mouseButton === Qt.LeftButton) {
        attentionButton.modelData.activate()
      }
    }
    onWheelMoved: function(delta) {
      attentionButton.modelData.scroll(delta, false)
    }
  }

  // --- tray menus (inline) ------------------------------------------------------
  //
  // QsMenuEntry.display() renders a platform menu, which Quickshell refuses
  // without QApplication mode, so app menus render INSIDE this card: picking
  // one swaps the tile grid for menu rows, submenus drill down in place, and
  // Back returns to the grid. One window, one focus grab — right-click can
  // never race a second popup again.

  property var activeTrayItem: null
  property bool trayMenuMode: false
  onTrayMenuModeChanged: {
    root.selectedIndex = -1
    root.hoveredTileLabel = ""
  }
  property var submenuStack: []
  readonly property int submenuDepth: submenuStack.length
  readonly property string currentTitle: submenuDepth > 0 ? submenuStack[submenuDepth - 1].title : ""
  readonly property var currentChildren: submenuDepth > 0
    ? submenuStack[submenuDepth - 1].opener.children
    : trayMenuOpener.children
  readonly property bool trayMenuHasChecks: {
    var ch = root.currentChildren
    var vals = ch && ch.values ? ch.values : ch
    if (!vals || !vals.length) return false
    for (var i = 0; i < vals.length; i++) {
      if (vals[i] && !vals[i].isSeparator && vals[i].buttonType !== QsMenuButtonType.None) return true
    }
    return false
  }
  readonly property bool trayMenuHasIcons: {
    var ch = root.currentChildren
    var vals = ch && ch.values ? ch.values : ch
    if (!vals || !vals.length) return false
    for (var i = 0; i < vals.length; i++) {
      if (vals[i] && !vals[i].isSeparator && String(vals[i].icon || "") !== "") return true
    }
    return false
  }

  readonly property string activeTrayName: activeTrayItem ? root.trayItemName(activeTrayItem) : ""

  property bool menuLevelSettling: false

  Component {
    id: submenuOpenerComponent
    QsMenuOpener {}
  }

  Timer {
    id: menuLevelSettleTimer
    interval: 250
    onTriggered: root.menuLevelSettling = false
  }

  function settleMenuLevel() {
    root.selectedIndex = -1
    menuLevelSettling = true
    menuLevelSettleTimer.restart()
  }

  function resetTrayMenu() {
    menuLevelSettling = false
    menuLevelSettleTimer.stop()
    bodyFlick.contentY = 0
    var openers = submenuStack
    submenuStack = []
    for (var i = openers.length - 1; i >= 0; i--) openers[i].opener.destroy()
  }

  function enterSubmenu(entry, title) {
    var opener = submenuOpenerComponent.createObject(root, { menu: entry })
    if (!opener) return
    var stack = root.submenuStack.slice()
    stack.push({ opener: opener, title: title })
    root.submenuStack = stack
    root.settleMenuLevel()
  }

  function leaveSubmenu() {
    if (root.submenuStack.length === 0) return
    var stack = root.submenuStack.slice()
    var top = stack.pop()
    root.submenuStack = stack
    top.opener.destroy()
    root.settleMenuLevel()
  }

  // Leave the menu view and show the icon grid again.
  function closeTrayMenu() {
    root.resetTrayMenu()
    root.trayMenuMode = false
  }

  function iconIsSymbolic(icon) {
    var name = String(icon || "").split("?")[0]
    return name.slice(-9) === "-symbolic"
  }

  function openTrayMenu(item, anchorItem, mouse) {
    if (!item) return
    if (!item.menu) {
      // Rare apps expose no D-Bus menu object: fall through to the platform
      // popup, which needs the click coordinates from the tile.
      if (anchorItem && mouse) {
        try {
          var point = anchorItem.QsWindow.contentItem.mapFromItem(anchorItem, mouse.x, mouse.y)
          item.display(anchorItem.QsWindow.window, point.x, point.y)
        } catch (e) {
        }
      }
      return
    }
    root.resetTrayMenu()
    root.activeTrayItem = item
    root.trayMenuMode = true
  }

  QsMenuOpener {
    id: trayMenuOpener
    menu: root.activeTrayItem ? root.activeTrayItem.menu : null
  }

  // A single menu entry row: separators, checkmarks, icons, labels, and
  // submenu glyphs all render here instead of in a platform popup.
  component TrayMenuRow: Item {
    id: menuRow
    required property var modelData
    required property int index
    width: menuCol.width
    implicitHeight: modelData.isSeparator ? Style.space(9) : Style.space(26)
    opacity: modelData.enabled ? 1.0 : 0.45

    readonly property string rowText: String(modelData.text || "")
    readonly property bool atRoot: root.submenuDepth === 0
    readonly property string rootAppTitle: root.activeTrayItem ? String(root.activeTrayItem.title || root.activeTrayItem.id || "") : ""
    readonly property bool rootTitleEntry: atRoot && index === 0 && modelData.hasChildren && rowText.toLowerCase() === rootAppTitle.toLowerCase()
    readonly property bool leadingSeparator: atRoot && modelData.isSeparator && index <= 1
    readonly property bool hiddenRow: rootTitleEntry || leadingSeparator

    visible: !hiddenRow
    height: hiddenRow ? 0 : implicitHeight

    Rectangle {
      visible: menuRow.modelData.isSeparator
      anchors.left: parent.left
      anchors.leftMargin: Style.space(8)
      anchors.right: parent.right
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      height: 1
      color: Commons.Color.popups.border
      opacity: 0.40
    }

    Rectangle {
      visible: !menuRow.modelData.isSeparator
      anchors.fill: parent
      radius: Math.max(3, Style.cornerRadius)
      color: (menuRowMouse.containsMouse || (root.trayMenuMode && root.selectedIndex === menuRow.index)) && menuRow.modelData.enabled ? Style.hoverFillFor(root.foreground, root.foreground) : "transparent"
      Behavior on color { ColorAnimation { duration: Style.duration(80) } }
    }

    Text {
      visible: !menuRow.modelData.isSeparator && root.trayMenuHasChecks && menuRow.modelData.buttonType !== QsMenuButtonType.None
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.leftMargin: Style.space(4)
      width: Style.space(18)
      horizontalAlignment: Text.AlignHCenter
      text: menuRow.modelData.checkState === Qt.Checked ? "\uf00c" : ""
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }

    Image {
      id: menuEntryIcon
      visible: !menuRow.modelData.isSeparator && String(menuRow.modelData.icon || "") !== ""
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.leftMargin: root.trayMenuHasChecks ? Style.space(24) : Style.space(6)
      width: Style.space(14)
      height: Style.space(14)
      fillMode: Image.PreserveAspectFit
      sourceSize.width: width * Screen.devicePixelRatio
      sourceSize.height: height * Screen.devicePixelRatio
      source: root.safeIconSource(menuRow.modelData.icon)
    }

    Text {
      visible: !menuRow.modelData.isSeparator
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.leftMargin: (root.trayMenuHasChecks ? Style.space(24) : Style.space(6)) + (root.trayMenuHasIcons ? Style.space(20) : 0)
      anchors.right: submenuGlyph.visible ? submenuGlyph.left : parent.right
      anchors.rightMargin: Style.space(6)
      textFormat: Text.PlainText
      text: menuRow.rowText
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
    }

    Text {
      id: submenuGlyph
      visible: !menuRow.modelData.isSeparator && menuRow.modelData.hasChildren
      anchors.verticalCenter: parent.verticalCenter
      anchors.right: parent.right
      anchors.rightMargin: Style.space(10)
      text: "\u203a"
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }

    MouseArea {
      id: menuRowMouse
      anchors.fill: parent
      hoverEnabled: true
      enabled: !menuRow.modelData.isSeparator && menuRow.modelData.enabled
      cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
      onEntered: root.selectedIndex = -1
      onClicked: {
        if (root.menuLevelSettling) return
        if (menuRow.modelData.hasChildren) {
          bodyFlick.contentY = 0
          root.enterSubmenu(menuRow.modelData, menuRow.rowText)
        } else {
          menuRow.modelData.triggered()
          root.close()
        }
      }
    }
  }

  // --- config sync -------------------------------------------------------------
  //
  // A plugin listed in the drawer must not render on the bar, but stays
  // enabled (moved into plugins[]) so its service keeps running and the
  // drawer can mount it. Showing it does the reverse.

  function layoutHasId(id) {
    var shell = root.hostBar && root.hostBar.shell
    var config = shell ? shell.shellConfig : null
    return DenModel.layoutHas(config, id)
  }

  function pluginsHasId(id) {
    var shell = root.hostBar && root.hostBar.shell
    var config = shell ? shell.shellConfig : null
    return DenModel.pluginsHas(config, id)
  }

  function persistWidgets(list) {
    var id = root.moduleName
    root.mutateConfig(function(c) {
      if (!c || !c.bar || !c.bar.layout) return
      var sections = DenModel.sections()
      for (var s = 0; s < sections.length; s++) {
        var arr = DenModel.sectionEntries(c, sections[s])
        for (var k = 0; k < arr.length; k++) {
          if (arr[k] && DenModel.entryId(arr[k]) === id) {
            arr[k].widgets = list.slice()
            return
          }
        }
      }
    })
  }

  function mutateConfig(mutator) {
    var shell = root.hostBar && root.hostBar.shell
    if (!shell || typeof shell.mutateShellConfig !== "function") return
    shell.mutateShellConfig(mutator)
  }

  // Tuck a bar widget into the drawer. The layout -> plugins[] move and the
  // widgets-array write share ONE mutateShellConfig so the whole change lands
  // in a single atomic write; two back-to-back mutations race and the second
  // (the widgets list) can be dropped by the reload on the first.
  function tuckKey(key, list) {
    var shell = root.hostBar && root.hostBar.shell
    if (!shell || !shell.shellConfig) return
    if (!root.layoutHasId(key)) return
    // Carry the layout entry's inline settings into the plugins[] entry so
    // tucking a configured widget away never silently drops its settings.
    // Den-specific keys (widgets/icons) are not settings and stay behind.
    var carried = {}
    var src = DenModel.findLayoutEntry(shell.shellConfig, key)
    if (src && typeof src === "object") {
      for (var sk in src) {
        if (sk !== "id" && sk !== "widgets" && sk !== "icons") carried[sk] = src[sk]
      }
    }
    var sections = DenModel.sections()
    var denId = root.moduleName
    root.mutateConfig(function(c) {
      if (!c) return
      if (c.bar && c.bar.layout) {
        for (var s = 0; s < sections.length; s++) {
          var a = c.bar.layout[sections[s]]
          if (!Array.isArray(a)) continue
          var kept = []
          for (var j = 0; j < a.length; j++) {
            if (!(a[j] && DenModel.entryId(a[j]) === key)) kept.push(a[j])
          }
          c.bar.layout[sections[s]] = kept
        }
      }
      if (!Array.isArray(c.plugins)) c.plugins = []
      var exists = false
      for (var k = 0; k < c.plugins.length; k++) {
        var e = c.plugins[k]
        if (e && DenModel.entryId(e) === key) {
          exists = true
          for (var ck in carried) if (!(ck in e)) e[ck] = carried[ck]
          break
        }
      }
      if (!exists) { carried.id = key; c.plugins.push(carried) }
      var denEntry = DenModel.findLayoutEntry(c, denId)
      if (denEntry) denEntry.widgets = list.slice()
    })
  }

  // Return a plugin to the layout. With an anchor slot (from a drag-out
  // release over the bar) it inserts exactly before/after it; without one it
  // lands at the right-section end, just before omarchy.power. Same single
  // atomic write as tuckKey, so the widget and the widgets list move together.
  function ejectToLayout(key, region, anchorName, after, list) {
    var shell = root.hostBar && root.hostBar.shell
    if (!shell || !shell.shellConfig) return
    var inLayout = root.layoutHasId(key)
    var inPlugins = root.pluginsHasId(key)
    if (inLayout && !inPlugins) return
    // Carry the plugins[] entry's inline settings back onto the layout entry —
    // the reverse of the tuck-away merge, so ejecting a widget never drops
    // its configured settings. Den's own list keys stay behind.
    var carried = {}
    var src = DenModel.entrySettings(shell.shellConfig, key)
    if (src) {
      for (var sk in src) {
        if (sk !== "widgets" && sk !== "icons") carried[sk] = src[sk]
      }
    }
    var targetRegion = String(region || "")
    if (targetRegion !== "left" && targetRegion !== "center" && targetRegion !== "right")
      targetRegion = "right"
    var anchor = String(anchorName || "")
    var denId = root.moduleName
    root.mutateConfig(function(c) {
      if (!c) return
      if (Array.isArray(c.plugins)) {
        var kept = []
        for (var j = 0; j < c.plugins.length; j++) {
          if (!(c.plugins[j] && DenModel.entryId(c.plugins[j]) === key)) kept.push(c.plugins[j])
        }
        c.plugins = kept
      }
      if (!inLayout && c.bar && c.bar.layout) {
        var arr = c.bar.layout[targetRegion]
        if (!Array.isArray(arr)) { arr = []; c.bar.layout[targetRegion] = arr }
        var insertAt = -1
        if (anchor) {
          for (var k = 0; k < arr.length; k++) {
            if (DenModel.entryId(arr[k]) === anchor) {
              insertAt = after === true ? k + 1 : k
              break
            }
          }
        }
        if (insertAt === -1) {
          insertAt = arr.length
          for (var m = 0; m < arr.length; m++) {
            if (arr[m] && DenModel.entryId(arr[m]) === "omarchy.power") { insertAt = m; break }
          }
        }
        insertAt = Math.max(0, Math.min(insertAt, arr.length))
        var entry = { id: key }
        for (var ck in carried) entry[ck] = carried[ck]
        arr.splice(insertAt, 0, entry)
      } else if (inLayout && Object.keys(carried).length > 0) {
        // Already on the bar but settings lived in plugins[]: merge them into
        // the existing layout entry so nothing is lost.
        var srcEntry = DenModel.findLayoutEntry(c, key)
        if (srcEntry && typeof srcEntry === "object") {
          for (var mk in carried) if (!(mk in srcEntry)) srcEntry[mk] = carried[mk]
        }
      }
      var denEntry = DenModel.findLayoutEntry(c, denId)
      if (denEntry) denEntry.widgets = list.slice()
    })
  }

  function setDrawer(id, hide) {
    var key = String(id || "")
    if (!key || key === root.moduleName) return
    var list = root.configuredIds.slice()
    var idx = list.indexOf(key)
    if (hide && idx === -1) list.push(key)
    else if (!hide && idx !== -1) list.splice(idx, 1)
    if (hide) root.tuckKey(key, list)
    else root.ejectToLayout(key, "", "", false, list)
  }

  // Reconcile on load: every configured id stays enabled via plugins[] so the
  // drawer can mount it. Never moves a widget off the bar by itself.
  function syncHiddenFromLayout() {
    var configured = root.configuredIds
    var missing = []
    for (var i = 0; i < configured.length; i++) {
      var key = String(configured[i] || "")
      if (key && !root.layoutHasId(key) && !root.pluginsHasId(key)) missing.push(key)
    }
    if (!missing.length) return
    var shell = root.hostBar && root.hostBar.shell
    if (!shell || !shell.shellConfig) return
    root.mutateConfig(function(c) {
      if (!c) return
      if (!Array.isArray(c.plugins)) c.plugins = []
      for (var i = 0; i < missing.length; i++) {
        var key = missing[i]
        var exists = false
        for (var k = 0; k < c.plugins.length; k++) {
          if (c.plugins[k] && DenModel.entryId(c.plugins[k]) === key) { exists = true; break }
        }
        if (!exists) c.plugins.push({ id: key })
      }
    })
  }

  readonly property var reconcileRegistry: root.hostBar ? root.hostBar.shell.pluginRegistry : null

  onHostBarChanged: reconcileTimer.restart()

  Connections {
    target: root.reconcileRegistry
    function onPluginsChanged() { reconcileTimer.restart() }
  }

  Timer {
    id: reconcileTimer
    interval: 150
    onTriggered: root.syncHiddenFromLayout()
  }

  Component.onCompleted: {
    root.syncHiddenSlots()
    root.syncHiddenFromLayout()
    reconcileTrayTimer.restart()
  }
}
