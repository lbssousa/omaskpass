import QtQuick
import Quickshell
import Quickshell.Io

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
    if (activeConn) {
      reply(conn, { result: "busy" })
      return
    }
    activeConn = conn
    activeMode = req.mode
    dialog.open(req)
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
