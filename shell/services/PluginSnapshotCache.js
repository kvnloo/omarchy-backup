// Intentionally not `.pragma library`: QML JavaScript imports get a private
// module instance per importing component so each shell host owns its own
// revision-keyed snapshot cache.

var barConfigCache = { revision: -1, source: null, json: "" }
var idleConfigCache = { revision: -1, source: null, json: "" }
var barWidgetCache = { revision: -1, source: null, entries: [], metadataJson: "{}" }
var manifestCache = { revision: -1, byId: Object.create(null) }

function barConfigJson(revision, barConfig) {
  var source = barConfig || ({})
  if (barConfigCache.revision !== revision || barConfigCache.source !== source || barConfigCache.json === "") {
    barConfigCache.revision = revision
    barConfigCache.source = source
    barConfigCache.json = JSON.stringify(source)
  }
  return barConfigCache.json
}

function publicBarConfig(revision, barConfig) {
  return JSON.parse(barConfigJson(revision, barConfig))
}

function idleConfigJson(revision, idleConfig) {
  var source = idleConfig || ({})
  if (idleConfigCache.revision !== revision || idleConfigCache.source !== source || idleConfigCache.json === "") {
    idleConfigCache.revision = revision
    idleConfigCache.source = source
    idleConfigCache.json = JSON.stringify(source)
  }
  return idleConfigCache.json
}

function publicIdleConfig(revision, idleConfig) {
  return JSON.parse(idleConfigJson(revision, idleConfig))
}

function publicManifestJson(revision, manifest) {
  if (!manifest) return ""
  if (manifestCache.revision !== revision) {
    manifestCache.revision = revision
    manifestCache.byId = Object.create(null)
  }
  var key = String(manifest.id || "")
  var cached = key ? manifestCache.byId[key] : null
  if (cached && cached.source === manifest) return cached.json
  var shallow = ({})
  for (var field in manifest) {
    if (!Object.prototype.hasOwnProperty.call(manifest, field)) continue
    if (field === "__isFirstParty" || field === "__hostCapabilities") continue
    shallow[field] = manifest[field]
  }
  var json = JSON.stringify(shallow)
  if (key) manifestCache.byId[key] = { source: manifest, json: json }
  return json
}

function publicManifest(revision, manifest) {
  if (!manifest) return null
  if (manifest.__isFirstParty) return manifest
  var json = publicManifestJson(revision, manifest)
  return json ? JSON.parse(json) : null
}

function barWidgetSnapshot(revision, widgets) {
  var source = widgets || ({})
  if (barWidgetCache.revision !== revision || barWidgetCache.source !== source) {
    var entries = []
    var metadataMap = ({})
    for (var id in source) {
      var entry = source[id]
      if (!entry) continue
      entries.push({ id: id, component: entry.component })
      metadataMap[id] = entry.metadata || ({})
    }
    barWidgetCache.revision = revision
    barWidgetCache.source = source
    barWidgetCache.entries = entries
    barWidgetCache.metadataJson = entries.length > 0 ? JSON.stringify(metadataMap) : "{}"
  }
  var cachedEntries = barWidgetCache.entries
  if (cachedEntries.length === 0) return ({})
  var metadata = JSON.parse(barWidgetCache.metadataJson)
  var snapshot = ({})
  for (var i = 0; i < cachedEntries.length; i++) {
    var item = cachedEntries[i]
    snapshot[item.id] = {
      component: item.component,
      metadata: metadata[item.id]
    }
  }
  return snapshot
}

function reset() {
  barConfigCache = { revision: -1, source: null, json: "" }
  idleConfigCache = { revision: -1, source: null, json: "" }
  barWidgetCache = { revision: -1, source: null, entries: [], metadataJson: "{}" }
  manifestCache = { revision: -1, byId: Object.create(null) }
}

if (typeof module !== "undefined") {
  module.exports = {
    barConfigJson: barConfigJson,
    publicBarConfig: publicBarConfig,
    idleConfigJson: idleConfigJson,
    publicIdleConfig: publicIdleConfig,
    publicManifestJson: publicManifestJson,
    publicManifest: publicManifest,
    barWidgetSnapshot: barWidgetSnapshot,
    reset: reset
  }
}
