import QtQuick
import qs.Ui
import qs.Commons as Commons

// The bar icon. Left click shows or hides the notes, middle click opens the
// notes list, right click starts a new note. It takes the warning colour when
// a save failed or a note changed in another app is waiting for a choice.
BarWidget {
  id: root
  moduleName: "io.github.carlthegreatt.omanotes"
  readonly property string pluginId: "io.github.carlthegreatt.omanotes"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // The plugin's service may load after the bar; look it up until it's there.
  property var service: null
  Timer {
    interval: 1000
    repeat: true
    triggeredOnStart: true
    running: !root.service
    onTriggered: root.service = root.bar && root.bar.shell && typeof root.bar.shell.serviceFor === "function"
      ? root.bar.shell.serviceFor(root.pluginId) : null
  }
  readonly property bool problem: !!root.service && root.service.problem

  // Preferences › Show icon in the bar: hidden, it takes no room in the bar.
  visible: !root.service || root.service.showIcon
  implicitWidth: visible ? button.implicitWidth : 0
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰧮"
    active: root.problem
    tooltipText: root.problem ? strings.t("bar.problem") : strings.t("bar.tooltip")
    onPressed: function(button) {
      if (!root.bar) return
      if (button === Qt.MiddleButton) root.bar.run("omarchy-shell shell summon " + root.pluginId + " '{\"modal\":\"notes\"}'")
      else if (button === Qt.RightButton) root.bar.run("omarchy-shell shell summon " + root.pluginId + " '{\"new\":true}'")
      else root.bar.run("omarchy-shell shell toggle " + root.pluginId + " '{}'")
    }
  }
}
