import QtQuick

// Shared state between the notes window (Notes.qml) and the bar icon
// (BarWidget.qml). Each is its own QML instance; the shell hands both this one
// object, so the icon can show what the window knows.
QtObject {
  property bool open: false      // the notes window is showing
  property bool problem: false   // a save failed, or a note changed elsewhere is waiting for a choice
  property bool showIcon: true   // Preferences › Show icon in the bar
}
