import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "FieldEditor.js" as FieldEditor
import "PromptText.js" as PromptText

// Every request has the polkit agent's anatomy: a title pill saying what is
// asked for (translated) over the key, account or host it's about (in
// OpenSSH's words, dimmer); a one-row card, which is a field, a lone glyph
// in a square or Deny/Allow; and a Cancel pill under it once the pointer
// moves. PromptText.js reads the prompt into the pill's lines.
Item {
  id: root

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  signal finished(string result, string password, bool save)

  // "passphrase" (type and press Enter), "text" (the same, visibly, for
  // OpenSSH's yes/no questions and Git's username prompt), "confirm" (Allow/Deny, for ssh-add -c) or
  // "notify" (a message OpenSSH dismisses by killing us).
  property string mode: "passphrase"
  property string prompt: ""
  // The option to save the passphrase in the keyring, shown when the binary
  // can do it. Off for every prompt: saving is asked for.
  property bool offerSave: false
  property bool saveChecked: false
  property bool shown: false
  property bool closing: false
  property bool errorFlash: false
  property int shakeOffset: 0
  // The Cancel pill under the card, shown once the pointer moves.
  property bool cancelRevealed: false
  // The PIN is in and the key waits for its touch, which OpenSSH asks
  // nothing for (ssh-agent's "Enter PIN and confirm user presence"): the
  // card shows polkit's security key square until the touch is over.
  property bool awaitingTouch: false

  property string fontFamily: Style.font.menuFamily
  property color accent: Commons.Color.polkit.accent
  property color background: Commons.Color.polkit.background
  property color foreground: Commons.Color.polkit.text
  property color textError: Commons.Color.polkit.textError
  property var borderSpec: Border.surfaceSpec("polkit", errorFlash ? "border-error" : "border", errorFlash ? Commons.Color.polkit.borderError : Commons.Color.polkit.border, Math.max(1, Style.space(2)), "border-alpha")
  property color scrim: Commons.Color.polkit.scrim
  readonly property int contentMargin: Style.spacing.panelPadding
  readonly property int fieldHeight: Math.max(Style.space(42), Style.spacing.controlHeight)

  // { kind, headingKey, heading, details, retry, fingerprint }
  readonly property var info: PromptText.classify(mode, prompt)
  readonly property bool typed: mode === "passphrase" || mode === "text"
  // A lone glyph in a square: a security key's touch, or a notification the
  // shell's notifications couldn't show.
  readonly property bool glyphCard: info.kind === "touch" || info.kind === "notify" || awaitingTouch
  readonly property bool choiceCard: mode === "confirm"
  readonly property string heading: awaitingTouch ? strings.t("askpass.useSecurityKey", "Use security key")
    : info.headingKey !== ""
    ? strings.t(info.headingKey, info.heading)
    : (info.heading !== "" ? info.heading : "OpenSSH")
  readonly property var details: info.details
  // Deny already cancels a confirmation. A notification has nothing else to
  // answer with, so its pill (Dismiss) is always there.
  readonly property bool offersCancelPill: !choiceCard
  readonly property bool cancelPillShown: offersCancelPill && (cancelRevealed || info.kind === "notify")
  // Nothing is left to cancel once the PIN is sent: the pill only dismisses.
  readonly property bool dismissOnly: info.kind === "notify" || awaitingTouch

  // One row, and the option to save a passphrase under the field when
  // it's offered: the only thing a card ever adds to polkit's.
  readonly property int saveGap: Style.space(10)
  readonly property int rowsHeight: fieldHeight + (offerSave ? saveGap + saveRow.height : 0)
  readonly property int cardHeight: panel.height > 0 ? Math.min(rowsHeight + contentMargin * 2, panel.height - Style.gapsOut * 2) : rowsHeight + contentMargin * 2
  readonly property int maxCardWidth: Math.max(Style.space(260), panel.width - Style.gapsOut * 2)
  // A field or a choice is polkit's width, widened (up to 420) when a
  // translation's placeholder or buttons need it; a glyph, a square.
  readonly property int fieldWidth: Math.min(Style.space(420), Style.space(48) + Math.ceil(placeholderMetrics.advanceWidth) + card.contentLeftInset + card.contentRightInset)
  readonly property int choiceWidth: Style.space(40) + Math.ceil(choiceButtons.implicitWidth) + card.contentLeftInset + card.contentRightInset
  readonly property int cardWidth: glyphCard ? cardHeight
    : Math.min(Math.max(Style.space(312), choiceCard ? choiceWidth : fieldWidth), maxCardWidth)

  TextMetrics {
    id: placeholderMetrics
    font.family: root.fontFamily
    font.pixelSize: Style.font.iconLarge
    text: passwordField.placeholder
  }

  PointerMoveGate {
    id: pointerGate
    threshold: 8
  }

  function open(req) {
    stopAwaitingTouch()
    closeTimer.stop()
    closing = false
    mode = String(req.mode || "passphrase")
    prompt = String(req.prompt || "")
    offerSave = mode === "passphrase" && req.save === true
    clearInputs()
    hideCancel()
    errorTimer.stop()
    errorFlash = false
    shown = true
    // OpenSSH asks again after a wrong answer: say so, as polkit does.
    if (info.retry) Qt.callLater(triggerFailureFeedback)
    Qt.callLater(refocus)
  }

  function close() {
    stopAwaitingTouch()
    clearInputs()
    if (!shown) return
    closing = true
    shown = false
    closeTimer.restart()
  }

  function clearInputs() {
    passwordField.input.text = ""
    saveChecked = false
  }

  function hideCancel() {
    cancelRevealed = false
    pointerGate.reset()
  }

  // Tab and Shift+Tab, between the field and the save option.
  function moveFocus() {
    if (saveRow.visible && passwordField.input.activeFocus) saveRow.forceActiveFocus()
    else passwordField.input.forceActiveFocus()
  }

  function respond(result) {
    if (!shown) return
    // Escape, Enter, a click or the pill only take the touch square away.
    if (awaitingTouch) {
      close()
      return
    }
    // Only an answered prompt hands the typed text over; a cancel or a
    // confirmation never touches it.
    var password = result === "ok" && typed ? passwordField.input.text : ""
    var save = result === "ok" && offerSave && saveChecked
    if (result === "ok" && info.touchAfter) {
      clearInputs()
      startAwaitingTouch()
    } else close()
    finished(result, password, save)
  }

  // OpenSSH runs ssh-sk-helper to talk to the key, the touch included: the
  // square stays while one runs, and goes when it's over, or if none came up
  // within a few seconds. Never for longer than a key waits for its touch.
  function startAwaitingTouch() {
    awaitingTouch = true
    hideCancel()
    touchWatch.seen = false
    touchWatch.since = Date.now()
    touchPoll.start()
    touchLimit.restart()
    keyCatcher.forceActiveFocus()
  }

  function stopAwaitingTouch() {
    awaitingTouch = false
    touchPoll.stop()
    touchLimit.stop()
  }

  function refocus() {
    if (!shown) return
    if (awaitingTouch) keyCatcher.forceActiveFocus()
    else if (typed) {
      if (!saveRow.activeFocus) passwordField.input.forceActiveFocus()
    } else if (choiceCard) {
      if (!allowButton.activeFocus) denyButton.forceActiveFocus()
    } else keyCatcher.forceActiveFocus()
  }

  function triggerFailureFeedback() {
    if (!shown) return
    errorFlash = true
    errorTimer.restart()
    shakeAnimation.restart()
    Qt.callLater(refocus)
  }

  Timer {
    id: touchPoll
    interval: 300
    repeat: true
    onTriggered: if (!touchWatch.running) touchWatch.running = true
  }

  Timer {
    id: touchLimit
    interval: 30000
    repeat: false
    onTriggered: if (root.awaitingTouch) root.close()
  }

  Process {
    id: touchWatch
    property bool seen: false
    property double since: 0
    command: ["pgrep", "-x", "ssh-sk-helper"]
    onExited: function(exitCode) {
      if (!root.awaitingTouch) return
      if (exitCode === 0) seen = true
      else if (seen || Date.now() - since > 3000) root.close()
    }
  }

  Timer {
    id: closeTimer
    interval: 300
    repeat: false
    onTriggered: root.closing = false
  }

  Timer {
    id: errorTimer
    interval: 1200
    repeat: false
    onTriggered: root.errorFlash = false
  }

  SequentialAnimation {
    id: shakeAnimation
    NumberAnimation { target: root; property: "shakeOffset"; to: -8; duration: Style.duration(35); easing.type: Easing.OutQuad }
    NumberAnimation { target: root; property: "shakeOffset"; to: 8; duration: Style.duration(50); easing.type: Easing.InOutQuad }
    NumberAnimation { target: root; property: "shakeOffset"; to: 0; duration: Style.duration(55); easing.type: Easing.OutQuad }
  }

  // The card's leading icon, as polkit's padlock.
  component CardIcon: Text {
    width: Style.space(26)
    height: root.fieldHeight
    color: root.errorFlash ? root.textError : root.accent
    font.family: root.fontFamily
    font.pixelSize: Style.font.iconLarge
    horizontalAlignment: Text.AlignHCenter
    verticalAlignment: Text.AlignVCenter
  }

  component PasswordField: Item {
    id: field
    property alias input: textInput
    property string placeholder: ""
    // false shows what's typed, for answers that aren't secrets.
    property bool secret: true
    signal accepted()

    height: root.fieldHeight

    TextInput {
      id: textInput
      anchors.fill: parent
      verticalAlignment: TextInput.AlignVCenter
      activeFocusOnPress: true
      clip: true
      selectionColor: Util.alpha(root.accent, 0.45)
      selectedTextColor: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.iconLarge
      echoMode: field.secret ? TextInput.Password : TextInput.Normal
      passwordCharacter: "•"
      inputMethodHints: (field.secret ? Qt.ImhSensitiveData : 0) | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
      color: root.errorFlash ? root.textError : root.foreground
      cursorVisible: activeFocus
      enabled: root.shown
      // Read-only so Qt never reads the clipboard for this field, not
      // even on its own when another client offers text; FieldEditor.js
      // does the typing (and says why).
      readOnly: true
      property int deadKey: 0
      onActiveFocusChanged: deadKey = 0
      onTextChanged: if (text.length === 0) deadKey = 0
      onAccepted: field.accepted()
      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
          root.respond("cancel")
          event.accepted = true
          return
        }
        if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
          root.moveFocus()
          event.accepted = true
          return
        }
        // Paste and cut do nothing in a read-only field; consumed here
        // as well so no paste route is ever left to Qt.
        if (event.matches(StandardKey.Paste) || event.matches(StandardKey.Cut)) {
          event.accepted = true
          return
        }
        var r = FieldEditor.key({
          text: text, cursor: cursorPosition,
          selectionStart: selectionStart, selectionEnd: selectionEnd,
          dead: deadKey, secret: field.secret
        }, event, Qt.locale().name)
        deadKey = r.dead
        if (r.handled) {
          if (r.text !== text) {
            text = r.text
            root.hideCancel()
          }
          cursorPosition = r.cursor
          event.accepted = true
        }
      }
    }

    Text {
      textFormat: Text.PlainText
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      text: root.errorFlash ? I18n.t("polkit.wrong") : field.placeholder
      color: root.errorFlash ? root.textError : root.foreground
      opacity: root.errorFlash ? 1 : 0.36
      font.family: root.fontFamily
      font.pixelSize: Style.font.iconLarge
      elide: Text.ElideRight
      visible: textInput.text.length === 0
    }

    Rectangle {
      width: Math.max(1, Style.space(2))
      height: Style.space(24)
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      color: root.foreground
      visible: textInput.activeFocus && textInput.text.length === 0 && !root.errorFlash
    }

    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.IBeamCursor
      onClicked: textInput.forceActiveFocus()
    }
  }

  PanelWindow {
    id: panel
    // Right-to-left languages read this window mirrored.
    Binding { target: panel.contentItem; property: "LayoutMirroring.enabled"; value: Commons.I18n.rightToLeft }
    Binding { target: panel.contentItem; property: "LayoutMirroring.childrenInherit"; value: true }

    visible: root.shown || root.closing
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "omarchy-polkit"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: root.shown ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore

    HoverHandler {
      onPointChanged: {
        if (hovered && root.shown && !root.cancelRevealed && pointerGate.moved(panel.contentItem, point.position)) {
          root.cancelRevealed = true
        }
      }
    }

    Rectangle {
      anchors.fill: parent
      color: root.scrim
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
            root.respond("cancel")
            event.accepted = true
          } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            // Only the text field submits on Enter; a confirmation takes
            // an explicit Allow.
            if (root.typed) root.respond("ok")
            event.accepted = true
          }
        }
      }

      // A security key's touch (polkit's own icon for it) or a
      // notification: the glyph alone, centered.
      OpticalGlyph {
        anchors.centerIn: parent
        width: Math.round(root.fieldHeight * 0.7)
        height: width
        visible: root.glyphCard
        text: root.info.kind === "notify" && !root.awaitingTouch ? "\uf05a" : "\ueb11"
        fontFamily: root.fontFamily
        fontSize: Math.round(root.fieldHeight * 0.7)
        color: root.accent
      }

      Item {
        id: content
        visible: !root.glyphCard
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset

        // Escape from a focused button (the key catcher only sees keys
        // while it has focus itself).
        Keys.onEscapePressed: function(event) {
          root.respond("cancel")
          event.accepted = true
        }

        // The field: a padlock (a fingerprint for host keys, a person for a
        // username) and what's typed, with the option to save under it when it's offered.
        Column {
          visible: root.typed
          anchors.fill: parent
          spacing: root.saveGap

          Row {
            width: parent.width
            height: root.fieldHeight
            spacing: Style.space(14)

            CardIcon {
              text: root.info.kind === "question" ? "\udb80\ude37"
                : root.info.kind === "username" ? "\uf007"
                : "\uf023"
            }

            PasswordField {
              id: passwordField
              width: parent.width - Style.space(40)
              secret: root.mode !== "text"
              // OpenSSH only takes the English words, so they're shown as its
              // own question writes them, never translated.
              placeholder: root.info.kind === "question"
                ? (root.info.fingerprint ? "yes/no/[fingerprint]" : "yes/no")
                : root.info.kind === "username" ? strings.t("askpass.username", "Username")
                : root.info.kind === "passphrase" ? strings.t("askpass.enterPassphrase", "Enter passphrase")
                : root.info.kind === "pin" ? strings.t("askpass.enterPin", "Enter PIN")
                : root.info.kind === "password" ? I18n.t("polkit.enterPassword", "Enter password")
                : strings.t("askpass.enterResponse", "Enter response")
              onAccepted: root.respond("ok")
            }
          }

          Item {
            id: saveRow
            visible: root.offerSave
            width: parent.width
            height: Math.max(saveSwitch.implicitHeight, saveText.implicitHeight)

            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Escape) root.respond("cancel")
              else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.respond("ok")
              else if (event.key === Qt.Key_Space) root.saveChecked = !root.saveChecked
              else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) root.moveFocus()
              else return
              event.accepted = true
            }

            Text {
              id: saveText
              anchors.left: parent.left
              anchors.right: saveSwitch.left
              anchors.rightMargin: Style.spacing.controlGap
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: strings.t("askpass.save", "Save in keyring")
              wrapMode: Text.Wrap
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            // The row owns the click and the keys; the ring shows its focus.
            ToggleSwitch {
              id: saveSwitch
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              interactive: false
              cursorRing: true
              hasCursor: saveRow.activeFocus
              checked: root.saveChecked
              foreground: root.foreground
              accent: root.accent
            }

            // Leaves the focus where it is, so typing can go on.
            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: root.saveChecked = !root.saveChecked
            }
          }
        }

        // A confirmation: the key, then Deny and Allow. Deny takes the
        // focus, and Enter never allows on its own.
        Item {
          visible: root.choiceCard
          anchors.fill: parent

          CardIcon {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: "\udb80\udf06"
          }

          Row {
            id: choiceButtons
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.spacing.controlGap

            Button {
              id: denyButton
              text: strings.t("askpass.deny", "Deny")
              bordered: true
              focusable: true
              onClicked: root.respond("cancel")
            }
            Button {
              id: allowButton
              text: strings.t("askpass.allow", "Allow")
              bordered: true
              focusable: true
              selected: true
              onClicked: root.respond("ok")
            }
          }
        }
      }
    }

    // What is asked for, and under it, dimmer, what it's about.
    Rectangle {
      id: titlePill
      readonly property bool hasDetails: root.details.length > 0
      width: Math.min(Math.ceil(titleMeasure.implicitWidth) + Style.space(24), Math.max(0, panel.width - Style.gapsOut * 2))
      height: Math.max(Style.space(28), titleLines.implicitHeight + Style.space(hasDetails ? 16 : 10))
      anchors.horizontalCenter: card.horizontalCenter
      anchors.bottom: card.top
      anchors.bottomMargin: Style.space(10)
      radius: Style.cornerRadius
      color: root.background
      clip: true

      // The lines at their natural width, which the pill's follows.
      Column {
        id: titleMeasure
        visible: false
        Text { textFormat: Text.PlainText; text: headingText.text; font: headingText.font }
        Repeater {
          model: root.details
          Text { required property string modelData; textFormat: Text.PlainText; text: modelData; font.family: root.fontFamily; font.pixelSize: Style.font.bodySmall }
        }
      }

      Column {
        id: titleLines
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.leftMargin: Style.space(12)
        anchors.rightMargin: Style.space(12)
        spacing: Style.space(3)

        Text {
          id: headingText
          textFormat: Text.PlainText
          width: parent.width
          maximumLineCount: 1
          text: root.heading
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: titlePill.hasDetails ? Style.font.body : Style.font.bodySmall
          horizontalAlignment: Text.AlignHCenter
          elide: titlePill.hasDetails ? Text.ElideRight : Text.ElideMiddle
        }

        Repeater {
          model: root.details
          Text {
            required property string modelData
            textFormat: Text.PlainText
            width: titleLines.width
            maximumLineCount: 1
            text: modelData
            color: root.foreground
            opacity: 0.6
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideMiddle
          }
        }
      }
    }

    Rectangle {
      id: cancelPill
      property real reveal: root.cancelPillShown ? 1 : 0
      Behavior on reveal {
        id: cancelShowing
        enabled: root.shown
        NumberAnimation {
          duration: Style.duration(cancelShowing.targetValue > 0 ? 180 : 120)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }
      visible: reveal > 0
      opacity: reveal
      width: Math.ceil(cancelText.implicitWidth) + Style.space(24)
      height: Math.max(Style.space(28), Math.ceil(cancelText.implicitHeight) + Style.space(10))
      anchors.horizontalCenter: card.horizontalCenter
      anchors.top: card.bottom
      anchors.topMargin: Style.space(10)
      radius: Style.cornerRadius
      color: cancelMouse.containsMouse ? Qt.tint(root.background, Style.hoverFillFor(root.foreground, root.accent)) : root.background
      transform: Translate { y: -Style.space(4) * (1 - cancelPill.reveal) }

      Behavior on color { ColorAnimation { duration: Style.duration(120); easing.type: Easing.InOutQuad } }

      Text {
        id: cancelText
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: root.dismissOnly ? strings.t("askpass.dismiss", "Dismiss") : I18n.t("common.cancel", "Cancel")
        color: root.foreground
        opacity: cancelMouse.containsMouse ? 1.0 : 0.72
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.InOutQuad } }
      }

      MouseArea {
        id: cancelMouse
        anchors.fill: parent
        enabled: root.cancelPillShown
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.respond("cancel")
      }
    }
  }
}
