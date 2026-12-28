import QtQuick
import Quickshell.Io
import Quickshell.Networking
import qs.Commons as Commons
import "Model.js" as Model

// Serialized Wi-Fi connect/disconnect/forget runner. Tracks in-flight action
// state, pipes passphrases over stdin, coordinates NetworkManager failure
// signals with CLI exit codes, and bounds hung attempts with a SIGTERM timeout.
QtObject {
  id: runner

  required property string kind
  required property bool canShareWifi
  required property bool canRunSpeedTest
  required property var wifiDevice
  required property var connectedWifiNetwork
  required property var wifiNetworkObjects
  required property string passwordSsid
  required property var connectionFailReasons

  signal refreshRequested()
  signal passwordPromptRequested(string ssid)
  signal passwordPromptCleared()

  // Per-row in-flight state. `actionSsid` flips on for the row whose action
  // is currently running so it can render "Connecting…" / "Disconnecting…" /
  // "Forgetting…". Rows gate comparisons on the matching `*Kind`/`*Reason`
  // being non-empty so a hidden-SSID row (ssid == "") doesn't collide with
  // the "" defaults.
  property string actionSsid: ""
  property string actionKind: ""  // "connect" | "disconnect" | "forget"
  property string failureSsid: ""
  property string failureReason: ""
  property string failureKind: ""  // the actionKind that failed

  // True while any wifi action is mid-flight. Rows disable themselves on this
  // so clicks on other rows don't silently no-op against runNetworkAction's
  // serialized guard.
  readonly property bool busy: actionKind !== ""

  // Connecting to one network while another is up drops the first before the
  // second comes in, and in between the panel would fall back to its
  // disconnected layout: stats, band row and header gone, then back. Through
  // the switch the hero names where it is going and the sections hold their
  // place, reading "--" until the new link reports. A failed connect ends
  // the action, so the panel still settles on the truth.
  property bool switchingNetwork: false
  // The hero buttons that were showing when the switch began keep their
  // place, disabled, so the name beside them doesn't reflow twice.
  property bool switchHeldQr: false
  property bool switchHeldSpeed: false
  onActionKindChanged: if (actionKind !== "connect") switchingNetwork = false

  function requiresCredentials(security) {
    return Model.requiresCredentials(security, WifiSecurityType.Open, WifiSecurityType.Owe)
  }

  function networkFailureReason(reason, needsCredentials) {
    return Model.networkFailureReason(reason, needsCredentials, connectionFailReasons, Commons.I18n.t)
  }

  function shouldRepromptPassphrase(reason, needsCredentials) {
    return Model.shouldRepromptPassphrase(reason, needsCredentials, connectionFailReasons)
  }

  function networkForSsid(ssid) {
    var networks = wifiNetworkObjects || []
    for (var i = 0; i < networks.length; i++) {
      if (networks[i] && networks[i].name === ssid) return networks[i]
    }
    return null
  }

  function runNetworkAction(action, network, callback) {
    if (actionKind !== "" || wifiAction.running || !network) return
    var ssid = network.name || ""
    actionSsid = ssid
    switchingNetwork = action === "connect" && kind !== "disconnected"
    switchHeldQr = switchingNetwork && canShareWifi
    switchHeldSpeed = switchingNetwork && canRunSpeedTest
    actionKind = action
    failureSsid = ""
    failureReason = ""
    // Already in the asked-for state: no-op without spawning the CLI.
    checkActionCompletion(network)
    if (actionKind === "") return
    callback(network)
    // Safety net: if neither NM nor the CLI settles the action, clear the busy
    // state so the row doesn't get stuck on "Connecting…" / "Disconnecting…" forever.
    actionTimeout.restart()
  }

  function clearNetworkAction() {
    actionTimeout.stop()
    actionCancelFallback.stop()
    wifiActionFailDelay.stop()
    wifiAction.timedOut = false
    if (actionKind === "connect" && passwordSsid === actionSsid) passwordPromptCleared()
    failureSsid = ""
    failureReason = ""
    actionSsid = ""
    actionKind = ""
    refreshRequested()
  }

  function failNetworkAction(network, reason) {
    if (!network || actionKind === "" || actionSsid !== (network.name || "")) return
    actionTimeout.stop()
    actionCancelFallback.stop()
    wifiActionFailDelay.stop()
    wifiAction.timedOut = false
    failureSsid = actionSsid
    failureKind = actionKind
    failureReason = networkFailureReason(reason, requiresCredentials(network.security))
    actionSsid = ""
    actionKind = ""
    refreshRequested()
  }

  function checkActionCompletion(network) {
    if (!network) return
    var settled = network.connected && !network.stateChanging
    // A prompt only opens for a network that is not connected, so once it is
    // there is nothing left to ask, whether or not its error is still showing.
    if (settled && passwordSsid !== "" && passwordSsid === (network.name || "")) passwordPromptCleared()
    // NetworkManager can connect a network on its own after a panel connect to
    // it failed; only a failed connect, since a timed-out disconnect stays connected.
    if (settled && failureKind === "connect" && failureReason !== "" && failureSsid === (network.name || "")) {
      failureSsid = ""
      failureReason = ""
    }
    if (actionKind === "" || actionSsid !== (network.name || "")) return
    if (actionKind === "connect" && network.connected) clearNetworkAction()
    else if (actionKind === "disconnect" && !network.connected && !network.stateChanging) clearNetworkAction()
    else if (actionKind === "forget" && !network.known && !network.stateChanging) clearNetworkAction()
  }

  function runWifiCli(ssid, command, secret) {
    wifiAction.targetSsid = ssid
    wifiAction.sendSecret = secret !== undefined
    wifiAction.secret = secret !== undefined ? secret : ""
    wifiAction.timedOut = false
    wifiAction.command = command
    wifiAction.running = true
  }

  function wifiConnectCommand(ssid, extraArgs) {
    var cmd = ["omarchy-network-wifi", "connect"]
    if (extraArgs) {
      for (var i = 0; i < extraArgs.length; i++) cmd.push(extraArgs[i])
    }
    if (wifiDevice && wifiDevice.name) {
      cmd.push("--interface")
      cmd.push(wifiDevice.name)
    }
    cmd.push("--")
    cmd.push(ssid)
    return cmd
  }

  function connectDirectly(ssid) {
    runNetworkAction("connect", networkForSsid(ssid), function(network) {
      runWifiCli(network.name || ssid, wifiConnectCommand(network.name || ssid))
    })
  }

  function connectWithPassphrase(ssid, passphrase) {
    runNetworkAction("connect", networkForSsid(ssid), function(network) {
      runWifiCli(network.name || ssid, wifiConnectCommand(network.name || ssid, ["--password-stdin"]), passphrase)
    })
  }

  function connectEnterprise(ssid, identity, passphrase) {
    runNetworkAction("connect", networkForSsid(ssid), function(network) {
      runWifiCli(
        network.name || ssid,
        wifiConnectCommand(network.name || ssid, ["--identity", identity, "--password-stdin"]),
        passphrase
      )
    })
  }

  function disconnect(network) {
    runNetworkAction("disconnect", network || connectedWifiNetwork, function(net) {
      var cmd = wifiDevice && wifiDevice.name
        ? ["omarchy-network-wifi", "disconnect", "--", wifiDevice.name]
        : ["omarchy-network-wifi", "disconnect"]
      runWifiCli(net.name || "", cmd)
    })
  }

  // Disconnect from a row's SSID. Rows are primitive snapshots that can outlive
  // their WifiNetwork, and disconnect()'s null fallback targets whatever is
  // connected now, so a stale row must do nothing rather than hit an unrelated
  // network. Callers that mean "drop the current connection" call disconnect().
  function disconnectRow(ssid) {
    var network = networkForSsid(ssid)
    if (network) disconnect(network)
  }

  function forget(net) {
    runNetworkAction("forget", net ? networkForSsid(net.ssid) : null, function(network) {
      runWifiCli(network.name || "", ["omarchy-network-wifi", "forget", "--ssid", "--", network.name])
    })
  }

  function finishActionTimeout() {
    if (!actionKind) return
    var reason
    if (actionKind === "connect") reason = Commons.I18n.t("network.timedOutConnecting")
    else if (actionKind === "disconnect") reason = Commons.I18n.t("network.timedOutDisconnecting")
    else reason = Commons.I18n.t("network.timedOutForgetting")
    failureSsid = actionSsid
    failureKind = actionKind
    failureReason = reason
    actionSsid = ""
    actionKind = ""
    refreshRequested()
  }

  // Runs Wi-Fi connect/disconnect/forget actions through `omarchy-network-wifi`.
  // Passphrases travel over stdin, never argv.
  property Process wifiAction: Process {
    id: wifiAction
    property string targetSsid: ""
    property string secret: ""
    property bool sendSecret: false
    property bool timedOut: false
    stdinEnabled: true
    stderr: StdioCollector { id: wifiActionStderr; waitForEnd: true }
    onStarted: {
      if (sendSecret) write(secret + "\n")
      secret = ""
      sendSecret = false
    }
    onExited: function(exitCode) {
      var ssid = targetSsid
      var wasTimedOut = timedOut
      var errText = String(wifiActionStderr.text || "").trim()
      targetSsid = ""
      secret = ""
      sendSecret = false
      timedOut = false
      if (wasTimedOut) {
        actionCancelFallback.stop()
        runner.finishActionTimeout()
        return
      }
      if (exitCode !== 0 && runner.actionKind !== "" && runner.actionSsid === ssid) {
        // Give NetworkManager's own connectionFailed signal a short head start
        // so specific reasons (Wrong password, reprompt) win over a generic fallback.
        wifiActionFailDelay.failedSsid = ssid
        wifiActionFailDelay.failedReason = errText.indexOf("Secrets were required") >= 0
          ? runner.connectionFailReasons.NoSecrets
          : -1
        wifiActionFailDelay.restart()
      }
    }
  }

  property Timer wifiActionFailDelay: Timer {
    id: wifiActionFailDelay
    property string failedSsid: ""
    property int failedReason: -1
    interval: 750
    repeat: false
    onTriggered: {
      if (runner.actionKind === "" || runner.actionSsid !== failedSsid) return
      var net = runner.networkForSsid(failedSsid)
      var reason = failedReason
      if (net) {
        var ours = runner.actionKind === "connect"
        runner.failNetworkAction(net, reason)
        if (ours && runner.shouldRepromptPassphrase(reason, runner.requiresCredentials(net.security)))
          runner.passwordPromptRequested(failedSsid)
      } else {
        actionTimeout.stop()
        runner.failureSsid = failedSsid
        runner.failureKind = runner.actionKind
        runner.failureReason = runner.networkFailureReason(reason, false)
        runner.actionSsid = ""
        runner.actionKind = ""
        runner.refreshRequested()
      }
    }
  }

  property Timer actionTimeout: Timer {
    id: actionTimeout
    // Must outlast both NetworkManager's 25s supplicant timeout and
    // omarchy-network-wifi's 28s nmcli wait + cleanup so the CLI settles and
    // rolls back on its own; if this fires while wifiAction is still running,
    // signal SIGTERM and wait for cleanup to exit before releasing the action.
    interval: 35000
    repeat: false
    onTriggered: {
      if (!runner.actionKind) return
      wifiActionFailDelay.stop()
      if (wifiAction.running) {
        wifiAction.timedOut = true
        wifiAction.signal(15)
        actionCancelFallback.restart()
        return
      }
      runner.finishActionTimeout()
    }
  }

  property Timer actionCancelFallback: Timer {
    id: actionCancelFallback
    interval: 8000
    repeat: false
    onTriggered: {
      wifiAction.timedOut = false
      wifiAction.running = false
      runner.finishActionTimeout()
    }
  }
}
