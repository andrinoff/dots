import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Unlocks 1Password with the password in pass when a locked 1Password window
// gets focus. unlock.sh does the work; this draws the card in the style of
// Omarchy's polkit prompt whenever ~/.local/bin/pinentry-omarchy asks for the
// YubiKey PIN through `ask`.
Item {
  id: root

  readonly property string onePasswordClass: "com.onepassword.OnePassword"
  readonly property string script: decodeURIComponent(String(Qt.resolvedUrl("unlock.sh")).replace(/^file:\/\//, ""))
  readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""

  property string activeAddress: ""
  property string activeClass: ""
  property string activeTitle: ""
  // Set once a locked window has been handled, so cancelling doesn't ask again
  // until 1Password unlocks or another window takes focus.
  property bool handled: false

  property string pinFifo: ""
  property string pinError: ""
  property bool errorFlash: false
  property bool cancelRevealed: false
  property int shakeOffset: 0

  readonly property bool dialogVisible: pinFifo !== ""

  property string fontFamily: Style.font.menuFamily
  property color accent: Commons.Color.polkit.accent
  property color background: Commons.Color.polkit.background
  property color foreground: Commons.Color.polkit.text
  property color textError: Commons.Color.polkit.textError
  property var borderSpec: Border.surfaceSpec("polkit", errorFlash ? "border-error" : "border", errorFlash ? Commons.Color.polkit.borderError : Commons.Color.polkit.border, Math.max(1, Style.space(2)), "border-alpha")
  readonly property int contentMargin: Style.spacing.panelPadding
  readonly property int fieldHeight: Math.max(Style.space(42), Style.spacing.controlHeight)
  readonly property int cardHeight: fieldHeight + contentMargin * 2
  readonly property int cardWidth: Math.min(Style.space(312), Math.max(Style.space(260), panel.width - Style.gapsOut * 2))

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  PointerMoveGate { id: pointerGate; threshold: 8 }

  ShellIpc {
    target: "andrinoff.yubikey-unlock"
    function ask(fifo: string, error: string): string {
      if (root.runtimeDir === "" || !fifo.startsWith(root.runtimeDir + "/")) return "refused"
      if (root.pinFifo !== "") root.answer("0")
      root.pinFifo = fifo
      root.pinError = error
      pinInput.text = ""
      if (error !== "") root.flashError()
      Qt.callLater(root.refocus)
      return "ok"
    }
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      var data = event ? String(event.data || "") : ""
      var comma = data.indexOf(",")
      if (name === "activewindow") {
        root.activeClass = comma < 0 ? data : data.slice(0, comma)
        root.activeTitle = comma < 0 ? "" : data.slice(comma + 1)
      } else if (name === "activewindowv2") {
        root.activeAddress = data === "" ? "" : "0x" + data
      } else if (name === "windowtitlev2" && comma > 0 && "0x" + data.slice(0, comma) === root.activeAddress) {
        root.activeTitle = data.slice(comma + 1)
      } else {
        return
      }
      settle.restart()
    }
  }

  // activewindow and activewindowv2 arrive as a pair; look once both are in.
  Timer {
    id: settle
    interval: 50
    onTriggered: root.evaluate()
  }

  function evaluate() {
    if (unlocker.running) return
    if (activeClass !== onePasswordClass) {
      // An empty class is a layer (this card, a menu) taking focus, not a window.
      if (activeClass !== "") handled = false
      return
    }
    if (!activeTitle.startsWith("Lock Screen")) {
      handled = false
      return
    }
    if (handled || activeAddress === "") return
    handled = true
    cancelRevealed = false
    pointerGate.reset()
    unlocker.command = ["bash", script, activeAddress]
    unlocker.running = true
  }

  function answer(reply) {
    if (pinFifo === "") return
    responder.secret = reply + "\n"
    responder.command = ["sh", "-c", "[ -p \"$1\" ] && cat > \"$1\"", "sh", pinFifo]
    responder.stdinEnabled = true
    responder.running = true
    pinFifo = ""
  }

  function submit() {
    if (!dialogVisible || pinInput.text === "") return
    var pin = pinInput.text
    pinInput.text = ""
    answer("1" + pin)
  }

  function cancel() {
    pinInput.text = ""
    answer("0")
    if (unlocker.running) unlocker.running = false
  }

  function refocus() {
    if (dialogVisible) pinInput.forceActiveFocus()
  }

  function flashError() {
    errorFlash = true
    errorTimer.restart()
    shakeAnimation.restart()
  }

  Timer {
    id: errorTimer
    interval: 1200
    onTriggered: root.errorFlash = false
  }

  SequentialAnimation {
    id: shakeAnimation
    NumberAnimation { target: root; property: "shakeOffset"; to: -8; duration: Style.duration(35); easing.type: Easing.OutQuad }
    NumberAnimation { target: root; property: "shakeOffset"; to: 8; duration: Style.duration(50); easing.type: Easing.InOutQuad }
    NumberAnimation { target: root; property: "shakeOffset"; to: 0; duration: Style.duration(55); easing.type: Easing.OutQuad }
  }

  Process {
    id: unlocker
    onExited: function(exitCode) {
      root.answer("0")
      if (exitCode !== 0) console.warn("yubikey-unlock: unlock.sh exited with " + exitCode)
    }
  }

  // The PIN goes over stdin into the pinentry's FIFO, never argv or a file.
  Process {
    id: responder
    property string secret: ""
    onStarted: {
      write(secret)
      secret = ""
      stdinEnabled = false
    }
  }

  PanelWindow {
    id: panel
    Binding { target: panel.contentItem; property: "LayoutMirroring.enabled"; value: Commons.I18n.rightToLeft }
    Binding { target: panel.contentItem; property: "LayoutMirroring.childrenInherit"; value: true }

    visible: root.dialogVisible
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "omarchy-polkit"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    HoverHandler {
      onPointChanged: {
        if (hovered && !root.cancelRevealed && pointerGate.moved(panel.contentItem, point.position)) root.cancelRevealed = true
      }
    }

    Rectangle {
      anchors.fill: parent
      color: Commons.Color.polkit.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: {
        root.cancelRevealed = true
        root.refocus()
      }
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: root.cardHeight
      radius: Style.cornerRadius
      anchors.centerIn: parent
      anchors.horizontalCenterOffset: root.shakeOffset
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea { anchors.fill: parent; onClicked: root.refocus() }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true
        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          if (event.key === Qt.Key_Escape) {
            root.cancel()
            event.accepted = true
          }
        }
      }

      Row {
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        spacing: Style.space(14)

        Text {
          width: Style.space(26)
          height: root.fieldHeight
          text: "\uf023"
          color: root.errorFlash ? root.textError : root.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.iconLarge
          horizontalAlignment: Text.AlignHCenter
          verticalAlignment: Text.AlignVCenter
        }

        Item {
          width: parent.width - Style.space(40)
          height: root.fieldHeight

          TextInput {
            id: pinInput
            anchors.fill: parent
            verticalAlignment: TextInput.AlignVCenter
            activeFocusOnPress: true
            clip: true
            selectionColor: Util.alpha(root.accent, 0.45)
            selectedTextColor: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.iconLarge
            echoMode: TextInput.Password
            passwordCharacter: "\u2022"
            color: root.errorFlash ? root.textError : root.foreground
            cursorVisible: activeFocus
            enabled: root.dialogVisible
            onAccepted: root.submit()
            onTextEdited: {
              root.cancelRevealed = false
              pointerGate.reset()
            }
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Escape) {
                root.cancel()
                event.accepted = true
              }
            }
            HoverHandler { cursorShape: Qt.IBeamCursor }
          }

          Text {
            textFormat: Text.PlainText
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: strings.t("enterPin")
            color: root.foreground
            opacity: 0.36
            font.family: root.fontFamily
            font.pixelSize: Style.font.iconLarge
            elide: Text.ElideRight
            visible: pinInput.text.length === 0
          }

          Rectangle {
            width: Math.max(1, Style.space(2))
            height: Style.space(24)
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            color: root.foreground
            visible: pinInput.activeFocus && pinInput.text.length === 0
          }
        }
      }
    }

    Rectangle {
      width: {
        var natural = Math.ceil(Math.max(labelMetrics.advanceWidth, errorText.visible ? errorMetrics.advanceWidth : 0)) + Style.space(24)
        return panel.width > 0 ? Math.min(natural, Math.max(0, panel.width - Style.gapsOut * 2)) : natural
      }
      height: Math.max(Style.space(28), labelLines.implicitHeight + Style.space(errorText.visible ? 16 : 10))
      anchors.horizontalCenter: card.horizontalCenter
      anchors.bottom: card.top
      anchors.bottomMargin: Style.space(10)
      radius: Style.cornerRadius
      color: root.background
      clip: true

      TextMetrics { id: labelMetrics; font: labelText.font; text: labelText.text }
      TextMetrics { id: errorMetrics; font: errorText.font; text: errorText.text }

      Column {
        id: labelLines
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.leftMargin: Style.space(12)
        anchors.rightMargin: Style.space(12)
        spacing: Style.space(3)

        Text {
          id: labelText
          textFormat: Text.PlainText
          width: parent.width
          maximumLineCount: 1
          text: strings.t("label")
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: errorText.visible ? Style.font.body : Style.font.bodySmall
          horizontalAlignment: Text.AlignHCenter
          elide: Text.ElideRight
        }

        Text {
          id: errorText
          textFormat: Text.PlainText
          width: parent.width
          maximumLineCount: 1
          visible: root.pinError !== ""
          text: root.pinError
          color: root.textError
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          horizontalAlignment: Text.AlignHCenter
          elide: Text.ElideMiddle
        }
      }
    }

    Rectangle {
      id: cancelPill
      property real shown: root.cancelRevealed ? 1 : 0
      Behavior on shown {
        id: cancelShowing
        enabled: root.dialogVisible
        NumberAnimation {
          duration: Style.duration(cancelShowing.targetValue > 0 ? 180 : 120)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }
      visible: shown > 0
      opacity: shown
      width: Math.ceil(cancelText.implicitWidth) + Style.space(24)
      height: Math.max(Style.space(28), Math.ceil(cancelText.implicitHeight) + Style.space(10))
      anchors.horizontalCenter: card.horizontalCenter
      anchors.top: card.bottom
      anchors.topMargin: Style.space(10)
      radius: Style.cornerRadius
      color: cancelMouse.containsMouse ? Qt.tint(root.background, Style.hoverFillFor(root.foreground, root.accent)) : root.background
      transform: Translate { y: -Style.space(4) * (1 - cancelPill.shown) }

      Text {
        id: cancelText
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: strings.t("cancel")
        color: root.foreground
        opacity: cancelMouse.containsMouse ? 1.0 : 0.72
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }

      MouseArea {
        id: cancelMouse
        anchors.fill: parent
        enabled: root.cancelRevealed
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.cancel()
      }
    }
  }
}
