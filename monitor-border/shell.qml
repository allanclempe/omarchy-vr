import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

ShellRoot {
  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: win
      required property var modelData
      screen: modelData

      readonly property var hyprMon: Hyprland.monitorFor(screen)
      readonly property bool active: !!hyprMon
        && hyprMon.name.startsWith("VR-")
        && !!Hyprland.focusedMonitor
        && hyprMon.name === Hyprland.focusedMonitor.name

      anchors { top: true; bottom: true; left: true; right: true }
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
      WlrLayershell.namespace: "omarchy-vr-monitor-border"
      color: "transparent"
      mask: Region {}

      Rectangle {
        anchors.fill: parent
        color: "transparent"
        border.width: 5
        border.color: "#33ccff"
        opacity: win.active ? 0.92 : 0.0
        visible: opacity > 0

        Behavior on opacity {
          NumberAnimation { duration: 120 }
        }
      }
    }
  }
}
