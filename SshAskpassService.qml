import QtQuick
import Quickshell
import Quickshell.Io
import "PromptText.js" as PromptText

Item {
  id: root

  readonly property int protocolVersion: 3
  readonly property var modes: ["passphrase", "confirm", "notify", "text"]
  // The binary cuts prompts to 2000 bytes, so a longer request isn't from it.
  readonly property int maxRequestBytes: 16384
  readonly property int maxPromptChars: 2000
  property var activeConn: null
  property string activeMode: ""

  function reply(conn, response) {
    conn.write(JSON.stringify(response) + "\n")
    conn.flush()
    conn.connected = false
  }

  function handleRequest(conn, line) {
    if (conn.handled) return
    conn.handled = true

    if (line.length > maxRequestBytes) {
      reply(conn, { result: "error", message: "request too large" })
      return
    }
    var req
    try {
      req = JSON.parse(line)
    } catch (e) {
      reply(conn, { result: "error", message: "invalid JSON" })
      return
    }
    if (!req || req.v !== protocolVersion || modes.indexOf(req.mode) === -1
        || (req.prompt !== undefined && typeof req.prompt !== "string")
        || (req.save !== undefined && typeof req.save !== "boolean")) {
      reply(conn, { result: "error", message: "unsupported request" })
      return
    }
    if (req.prompt && req.prompt.length > maxPromptChars) {
      reply(conn, { result: "error", message: "prompt too long" })
      return
    }
    // A notification other than a key's touch goes to the shell's
    // notifications, which asks nothing: it doesn't take the dialog.
    if (req.mode === "notify" && !PromptText.isTouch(req.mode, req.prompt || "")) {
      notification.createObject(root, { conn: conn, req: req })
      return
    }
    openDialog(conn, req)
  }

  function openDialog(conn, req) {
    if (activeConn) {
      reply(conn, { result: "busy" })
      return
    }
    activeConn = conn
    activeMode = req.mode
    dialog.open(req)
  }

  // The body of a notification is markup: its text is shown as written.
  function escapeMarkup(text) {
    return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
  }

  function finish(result, password, save) {
    var conn = activeConn
    var mode = activeMode
    activeConn = null
    activeMode = ""
    if (!conn) return
    var response = { result: result }
    if (result === "ok" && (mode === "passphrase" || mode === "text")) {
      try {
        response.password = encodeURIComponent(password)
        if (save) response.save = true
      } catch (e) {
        response = { result: "error", message: "Password is not valid Unicode" }
      }
    }
    password = ""
    reply(conn, response)
    response = null
  }

  // One of OpenSSH's notifications, shown as an ordinary notification of
  // the shell. notify-send prints its id and waits for it to close: once
  // dismissed (or expired) the request answers "cancel". When OpenSSH kills
  // the binary first (its connection drops), the notification is withdrawn;
  // the shell keeps a toast already on screen until it expires, as it does
  // for every sender, and drops one it hasn't shown yet. Without notify-send,
  // or if it fails, the request falls back to the dialog.
  Component {
    id: notification

    Item {
      id: n
      property var conn
      property var req
      property string notificationId: ""
      // The connection dropped: the notification goes as soon as its id is known.
      property bool gone: false
      readonly property var info: PromptText.classify("notify", req.prompt || "")

      function closeNotification() {
        if (notificationId === "" || closer.running) return
        closer.command = ["gdbus", "call", "--session", "--dest", "org.freedesktop.Notifications",
          "--object-path", "/org/freedesktop/Notifications",
          "--method", "org.freedesktop.Notifications.CloseNotification", notificationId]
        closer.running = true
      }

      Process {
        id: sender
        running: true
        // Through sh, so a missing notify-send still exits (127) and falls back.
        command: ["sh", "-c", "exec notify-send \"$@\"", "notify-send", "--print-id", "--wait", "--app-name=OpenSSH",
          "--", n.info.heading !== "" ? n.info.heading : "OpenSSH", root.escapeMarkup(n.info.details.join("\n"))]
        stdout: SplitParser {
          onRead: function(line) {
            if (n.notificationId !== "" || !/^\d+$/.test(line.trim())) return
            n.notificationId = line.trim()
            if (n.gone) n.closeNotification()
          }
        }
        onExited: {
          if (!n.gone) {
            if (n.notificationId === "") root.openDialog(n.conn, n.req)
            else {
              n.gone = true
              root.reply(n.conn, { result: "cancel" })
            }
          }
          n.destroy()
        }
      }

      Process { id: closer }

      Connections {
        target: n.conn
        function onConnectionStateChanged() {
          if (n.conn.connected || n.gone) return
          n.gone = true
          n.closeNotification()
        }
      }
    }
  }

  SshAskpassDialog {
    id: dialog
    onFinished: function(result, password, save) { root.finish(result, password, save) }
  }

  SocketServer {
    active: true
    path: Quickshell.env("OMASKPASS_SOCKET") || (Quickshell.env("XDG_RUNTIME_DIR") + "/omaskpass.sock")
    handler: Socket {
      id: conn
      property bool handled: false

      onConnectionStateChanged: {
        if (!connected && root.activeConn === conn) {
          root.activeConn = null
          root.activeMode = ""
          dialog.close()
        }
      }

      parser: SplitParser {
        onRead: function(line) { root.handleRequest(conn, line) }
      }
    }
  }
}
