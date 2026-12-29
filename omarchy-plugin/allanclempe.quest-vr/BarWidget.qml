import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "allanclempe.quest-vr"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  property bool popupOpen: false
  property string vrState: "disconnected"
  property bool vrEnabled: false
  property string vrPairedName: ""
  property int vrFps: 0
  property real vrLatencyMs: 0
  property bool vrBusy: false
  property bool pendingRefresh: false

  readonly property string ctlPath: {
    var home = Quickshell.env("HOME")
    return home && home !== "" ? home + "/.local/bin/omarchy-vr-ctl" : "omarchy-vr-ctl"
  }

  function close() {
    popupOpen = false
  }

  function openTui() {
    if (root.bar && root.bar.sessionLocked) return
    root.popupOpen = false
    root.bar.run("omarchy-launch-tui omarchy-vr-tui")
  }

  // Neutralize markup-shaped characters and bound length before passing
  // external strings to tooltip or plain-text UI sinks.
  function sanitizeText(raw) {
    if (raw === null || raw === undefined) return ""
    return String(raw)
      .replace(/[\u0000-\u001f\u007f<>]/g, "")
      .trim()
      .slice(0, 40)
  }

  function applyStatusJson(raw) {
    if (!raw || raw.length > 8192) return
    try {
      var data = JSON.parse(raw)
      var st = String(data.state || "disconnected")
      if (st === "wearing" || st === "connected" || st === "ready" || st === "disconnected" || st === "unpaired") {
        root.vrState = st
      } else {
        root.vrState = "disconnected"
      }
      root.vrEnabled = data.enabled === true
      root.vrPairedName = sanitizeText(data.paired_name || "")
      root.vrFps = Math.max(0, Math.min(240, Number(data.fps) || 0))
      root.vrLatencyMs = Math.max(0, Math.min(999, Number(data.latency_ms) || 0))
    } catch (e) {
      // Keep last known good state on malformed output.
    }
  }

  function refreshStatus() {
    if (statusProc.running) {
      root.pendingRefresh = true
    } else {
      root.pendingRefresh = false
      statusProc.running = true
    }
  }

  function runAction(action) {
    if (root.bar && root.bar.sessionLocked) return
    if (actionProc.running) return
    root.vrBusy = true
    actionProc.command = [root.ctlPath, action]
    actionProc.running = true
  }

  readonly property string stateLabel: {
    if (root.vrState === "wearing") return strings.t("state.wearing")
    if (root.vrState === "connected") return strings.t("state.connected")
    if (root.vrState === "ready") return strings.t("state.ready")
    if (root.vrState === "unpaired") return strings.t("state.unpaired")
    return strings.t("state.disconnected")
  }

  readonly property string tooltipLabel: {
    var name = root.vrPairedName !== "" ? root.vrPairedName : "Quest 3"
    if (root.vrState === "wearing") return strings.t("tooltip.wearing").arg(name)
    if (root.vrState === "connected") return strings.t("tooltip.connected").arg(name)
    if (root.vrState === "ready") return strings.t("tooltip.ready").arg(name)
    if (root.vrState === "unpaired") return strings.t("tooltip.unpaired")
    return strings.t("tooltip.disconnected")
  }

  Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Process {
    id: statusProc
    running: false
    command: [root.ctlPath, "status", "--json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyStatusJson(text)
    }
    onRunningChanged: {
      if (!running && root.pendingRefresh) {
        root.pendingRefresh = false
        statusProc.running = true
      }
    }
  }

  Process {
    id: actionProc
    running: false
    onRunningChanged: {
      if (!running && root.vrBusy) {
        root.vrBusy = false
        root.refreshStatus()
        if (typeof root.broadcast === "function") {
          root.broadcast("refreshStatus")
        }
      }
    }
  }

  Timer {
    id: pollTimer
    interval: root.popupOpen ? 2000 : (root.vrEnabled ? 4000 : 8000)
    running: true
    repeat: true
    onTriggered: root.refreshStatus()
  }

  Component.onCompleted: root.refreshStatus()

  component PlainText: Text {
    textFormat: Text.PlainText
    font.family: Style.font.family
    color: Commons.Color.popups.text
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰢔"
    active: root.vrState === "wearing"
    dimmed: root.vrState === "disconnected"
    tooltipText: root.tooltipLabel

    onPressed: function(mouseButton) {
      if (root.bar && root.bar.sessionLocked) return
      if (mouseButton === Qt.RightButton) {
        if (root.vrState === "unpaired") {
          root.openTui()
        } else {
          root.runAction("toggle")
        }
      } else {
        root.popupOpen = !root.popupOpen
        if (root.popupOpen) root.refreshStatus()
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(300))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    ColumnLayout {
      id: column
      width: parent.width
      spacing: Style.space(8)

      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(8)

        PlainText {
          text: "󰢔  " + strings.t("title")
          font.pixelSize: Style.font.subtitle
          font.bold: true
          Layout.fillWidth: true
        }

        Rectangle {
          radius: Style.cornerRadius
          color: root.vrState === "wearing"
            ? Commons.Color.accent
            : ((root.vrState === "connected" || root.vrState === "ready")
              ? Qt.alpha(Commons.Color.accent, 0.22)
              : Qt.alpha(Commons.Color.popups.text, 0.12))
          implicitWidth: badgeText.implicitWidth + Style.space(12)
          implicitHeight: badgeText.implicitHeight + Style.space(6)

          PlainText {
            id: badgeText
            anchors.centerIn: parent
            text: root.stateLabel
            font.pixelSize: Style.font.bodySmall
            font.bold: root.vrState === "wearing"
            color: root.vrState === "wearing" ? Commons.Color.background : Commons.Color.popups.text
          }
        }
      }

      PlainText {
        Layout.fillWidth: true
        text: root.vrPairedName !== ""
          ? strings.t("headset.paired").arg(root.vrPairedName)
          : strings.t("headset.none")
        font.pixelSize: Style.font.body
        opacity: 0.85
        elide: Text.ElideRight
      }

      PlainText {
        Layout.fillWidth: true
        text: strings.t("layout.summary")
        font.pixelSize: Style.font.bodySmall
        opacity: 0.72
      }

      PlainText {
        Layout.fillWidth: true
        visible: root.vrState === "wearing"
        text: strings.t("metrics.live")
          .arg(Commons.I18n.formatNumber(root.vrFps))
          .arg(Commons.I18n.formatNumber(root.vrLatencyMs, 1))
        font.pixelSize: Style.font.bodySmall
        color: Commons.Color.accent
      }

      RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: Style.space(4)
        spacing: Style.space(8)

        Button {
          Layout.fillWidth: true
          bordered: true
          enabled: !root.vrBusy
          active: root.vrEnabled
          text: root.vrBusy
            ? strings.t("action.working")
            : (root.vrState === "unpaired"
              ? strings.t("action.pair")
              : (root.vrEnabled ? strings.t("action.disconnect") : strings.t("action.connect")))
          onClicked: {
            if (root.vrState === "unpaired") {
              root.openTui()
            } else {
              root.runAction(root.vrEnabled ? "disconnect" : "connect")
            }
          }
        }

        Button {
          bordered: true
          text: strings.t("action.tui")
          onClicked: root.openTui()
        }
      }
    }
  }
}
