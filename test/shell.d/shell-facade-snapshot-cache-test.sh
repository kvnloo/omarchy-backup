#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

run_node_test <<'JS'
const fs = require('fs')
const cache = require(path.join(root, 'shell/services/PluginSnapshotCache.js'))

const barConfig = {
  position: 'top',
  background: 'glassy',
  layout: {
    left: [{ id: 'omarchy.menu' }, { id: 'omarchy.workspaces' }],
    centerBegin: [],
    center: [{ id: 'omarchy.clock', format: 'dddd HH:mm' }],
    centerEnd: [],
    right: [{ id: 'omarchy.audio' }, { id: 'omarchy.network' }, { id: 'omarchy.battery' }]
  }
}

const idleConfig = { screensaver: 150, lock: 300 }

const manifests = Array.from({ length: 12 }, (_, i) => ({
  id: `acme.plugin${i}`,
  name: `Plugin ${i}`,
  version: '1.0.0',
  kinds: i === 0 ? ['bar'] : ['service', 'bar-widget'],
  __sourceDir: `/plugins/acme.plugin${i}`,
  __isFirstParty: false,
  __hostCapabilities: ['authentication'],
  omarchy: i === 1 ? { clonedFrom: 'omarchy.idle' } : {}
}))

const widgets = {}
for (let i = 0; i < 24; i++) {
  widgets[`omarchy.widget${i}`] = {
    component: { marker: `comp-${i}` },
    metadata: {
      displayName: `Widget ${i}`,
      category: 'System',
      allowMultiple: false,
      defaults: { refresh: i, nested: { enabled: true } },
      schema: [{ key: 'refresh', type: 'int' }]
    }
  }
}

// 1. Mutation isolation and host trust stripping
cache.reset()
const bc1 = cache.publicBarConfig(1, barConfig)
const bc2 = cache.publicBarConfig(1, barConfig)
assert(bc1 !== bc2 && bc1 !== barConfig, 'publicBarConfig returns distinct detached copies')
bc1.layout.left.push({ id: 'mutated.widget' })
bc1.position = 'bottom'
assert(barConfig.layout.left.length === 2, 'mutating barConfig copy does not mutate host barConfig')
const bc3 = cache.publicBarConfig(1, barConfig)
assert(bc3.layout.left.length === 2 && bc3.position === 'top', 'mutating barConfig copy does not corrupt cache')

const ic1 = cache.publicIdleConfig(1, idleConfig)
ic1.lock = 99999
const ic2 = cache.publicIdleConfig(1, idleConfig)
assert(idleConfig.lock === 300 && ic2.lock === 300, 'mutating idleConfig copy does not corrupt host or cache')

const m1 = cache.publicManifest(1, manifests[0])
assert(m1.__sourceDir === '/plugins/acme.plugin0', 'publicManifest preserves __sourceDir')
assert(!('__isFirstParty' in m1) && !('__hostCapabilities' in m1), 'publicManifest strips host trust markers')
m1.__sourceDir = '/tampered'
const m2 = cache.publicManifest(1, manifests[0])
assert(m2.__sourceDir === '/plugins/acme.plugin0' && manifests[0].__sourceDir === '/plugins/acme.plugin0',
  'mutating manifest copy does not corrupt host or cache')

const firstParty = { id: 'omarchy.bar', __isFirstParty: true, __hostCapabilities: ['authentication'] }
assert(cache.publicManifest(1, firstParty) === firstParty, 'first-party manifest is returned directly')

const ws1 = cache.barWidgetSnapshot(1, widgets)
assert(ws1['omarchy.widget0'].component === widgets['omarchy.widget0'].component, 'widget component reference is preserved')
ws1['omarchy.widget0'].metadata.displayName = 'TAMPERED'
ws1['omarchy.widget0'].metadata.defaults.nested.enabled = false
delete ws1['omarchy.widget1']
const ws2 = cache.barWidgetSnapshot(1, widgets)
assert(ws2['omarchy.widget0'].metadata.displayName === 'Widget 0', 'mutating widget snapshot metadata does not corrupt cache')
assert(ws2['omarchy.widget0'].metadata.defaults.nested.enabled === true, 'mutating nested widget metadata does not corrupt cache')
assert(ws2['omarchy.widget1'] && ws2['omarchy.widget1'].metadata.displayName === 'Widget 1', 'deleting snapshot key does not corrupt cache')

// 2. Revision invalidation reflects updated objects immediately
const barConfigV2 = { ...barConfig, position: 'bottom' }
const bcV2 = cache.publicBarConfig(2, barConfigV2)
assert(bcV2.position === 'bottom', 'bumping revision invalidates cached barConfig')

const widgetsV2 = {
  ...widgets,
  'omarchy.widget0': {
    component: widgets['omarchy.widget0'].component,
    metadata: { ...widgets['omarchy.widget0'].metadata, displayName: 'Widget 0 Updated' }
  }
}
const wsV2 = cache.barWidgetSnapshot(2, widgetsV2)
assert(wsV2['omarchy.widget0'].metadata.displayName === 'Widget 0 Updated', 'bumping revision invalidates cached widget snapshot')

// 3. JSON.stringify call-count budget across a burst of syncs
cache.reset()
let stringifyCalls = 0
const origStringify = JSON.stringify
JSON.stringify = function(...args) {
  stringifyCalls++
  return origStringify.apply(this, args)
}
try {
  // 10 repeated sync passes over 12 plugins, 8 bar entries, 3 full-bar widget registry facades, 24 widgets
  for (let pass = 0; pass < 10; pass++) {
    for (let i = 0; i < 12; i++) {
      cache.publicManifest(1, manifests[i])
      cache.publicBarConfig(1, barConfig)
    }
    for (let e = 0; e < 8; e++) {
      cache.publicBarConfig(1, barConfig)
    }
    cache.publicIdleConfig(1, idleConfig)
    for (let k = 0; k < 3; k++) {
      cache.barWidgetSnapshot(1, widgets)
    }
  }
} finally {
  JSON.stringify = origStringify
}
// Expected: 12 manifests + 1 barConfig + 1 idleConfig + 1 widget metadata map = 15 calls total
// (vs 12*10 + 20*10 + 1*10 + 3*24*10 = 1050 uncached calls)
assert(stringifyCalls === 15, `expected exactly 15 JSON.stringify calls for one revision burst, got ${stringifyCalls}`)

// 4. Real shell/shell.qml host functions:
//    (a) moveBarWidget / onShellConfigChanged updates replacement bar & hosted entry facades
//        even when QML's shell.barConfig binding still holds the previous object
//    (b) barWidgetRegistry.changed coalesces into one deferred syncPluginApis() that
//        refreshes existing widget registry facades to the final revision & snapshot
const vm = require('vm')
const shellSource = fs.readFileSync(path.join(root, 'shell/shell.qml'), 'utf8')
const extractFn = name => {
  const match = shellSource.match(new RegExp(`  function ${name}\\([\\s\\S]*?\\n  \\}`))
  assert(match, `shell/shell.qml defines ${name}()`)
  return match[0]
}
const widgetConnMatch = shellSource.match(
  /Connections\s*\{\s*target:\s*shell\.barWidgetRegistry\s*function onChanged\(\)\s*\{([\s\S]*?)\}\s*\}/
)
assert(widgetConnMatch, 'shell/shell.qml connects shell.barWidgetRegistry onChanged')

cache.reset()
const initialBar = {
  position: 'top',
  layout: {
    left: [{ id: 'omarchy.audio' }],
    centerBegin: [],
    center: [],
    centerEnd: [],
    right: []
  }
}
const movedBar = {
  position: 'top',
  layout: {
    left: [],
    centerBegin: [],
    center: [],
    centerEnd: [],
    right: [{ id: 'omarchy.audio' }]
  }
}

const callLaterQueue = []
let syncInvocations = 0
const replacementBarApi = { barConfig: null, idleConfig: null }
const hostedEntryApi = { pluginId: 'omarchy.audio', barConfig: null }
const widgetFacadeApi = { widgets: {}, revision: 0 }

const shellCtx = {
  PluginSnapshotCache: cache,
  Util: { isPlainObject: v => !!v && typeof v === 'object' && !Array.isArray(v) },
  Qt: { callLater: fn => callLaterQueue.push(fn) },
  builtinShellConfig: { bar: { layout: { left: [], centerBegin: [], center: [], centerEnd: [], right: [] } } },
  shellConfig: { version: 1, bar: initialBar, idle: { lock: 300 } },
  barConfig: initialBar,
  _shellConfigRevision: 1,
  _pluginApiSyncQueued: false,
  _pluginApiSyncState: {},
  _pluginRegistryApis: {},
  _pluginBarWidgetRegistryApis: { 'acme.bar': widgetFacadeApi },
  _pluginShellApis: { 'acme.bar': replacementBarApi },
  _pluginShellApiDescriptors: { 'acme.bar': { pluginId: 'acme.bar' } },
  _pluginBarEntryShellApis: { 'acme.bar::omarchy.audio': hostedEntryApi },
  pluginRegistry: {
    installedPlugins: { 'acme.bar': { id: 'acme.bar', kinds: ['bar'] } },
    isEnabled: () => true
  },
  barWidgetRegistry: {
    revision: 0,
    widgets: {}
  },
  prunePluginApis: () => {}
}
shellCtx.shell = shellCtx

for (const fnName of [
  'effectiveBarConfig',
  'publicBarConfig',
  'barConfigFor',
  'publicBarWidgetSnapshot',
  'publicIdleConfigFor',
  '_publicIdleConfigJsonFor',
  'schedulePluginApiSync',
  'syncPluginApis'
]) {
  vm.runInNewContext(extractFn(fnName), shellCtx)
}
const realSyncPluginApis = shellCtx.syncPluginApis
shellCtx.syncPluginApis = function() {
  syncInvocations++
  return realSyncPluginApis.apply(this, arguments)
}
vm.runInNewContext(`function _onBarWidgetRegistryChanged() { ${widgetConnMatch[1]} }`, shellCtx)

// Initial sync populates facades with initialBar (audio in left)
shellCtx.syncPluginApis()
assert(replacementBarApi.barConfig.layout.left.length === 1 && replacementBarApi.barConfig.layout.right.length === 0,
  'initial sync gives replacement bar initial layout')
assert(hostedEntryApi.barConfig.layout.left.length === 1 && hostedEntryApi.barConfig.layout.right.length === 0,
  'initial sync gives hosted entry initial layout')

// Simulate moveBarWidget -> onShellConfigChanged BEFORE shell.barConfig binding refreshes:
// shellConfig is updated to movedBar, while shell.barConfig intentionally still points to initialBar.
shellCtx.shellConfig = { version: 1, bar: movedBar, idle: { lock: 300 } }
shellCtx._shellConfigRevision++
shellCtx.syncPluginApis()
assert(replacementBarApi.barConfig.layout.left.length === 0
  && replacementBarApi.barConfig.layout.right.length === 1
  && replacementBarApi.barConfig.layout.right[0].id === 'omarchy.audio',
  'replacement bar facade receives moved widget layout even before shell.barConfig binding refreshes')
assert(hostedEntryApi.barConfig.layout.left.length === 0
  && hostedEntryApi.barConfig.layout.right.length === 1
  && hostedEntryApi.barConfig.layout.right[0].id === 'omarchy.audio',
  'hosted entry facade receives moved widget layout even before shell.barConfig binding refreshes')
assert(shellCtx.barConfigFor({ id: 'acme.bar', __isFirstParty: false }).layout.right.length === 1,
  'barConfigFor(thirdParty) reads effectiveBarConfig()')
assert(shellCtx.barConfigFor({ id: 'omarchy.bar', __isFirstParty: true }).layout.right.length === 1,
  'barConfigFor(firstParty) reads effectiveBarConfig()')

// Simulate burst of barWidgetRegistry.changed signals in a single tick
syncInvocations = 0
callLaterQueue.length = 0
shellCtx.barWidgetRegistry.widgets = { 'omarchy.w1': { component: { id: 1 }, metadata: { displayName: 'W1' } } }
shellCtx.barWidgetRegistry.revision = 1
shellCtx._onBarWidgetRegistryChanged()
shellCtx.barWidgetRegistry.widgets = {
  'omarchy.w1': { component: { id: 1 }, metadata: { displayName: 'W1' } },
  'omarchy.w2': { component: { id: 2 }, metadata: { displayName: 'W2' } }
}
shellCtx.barWidgetRegistry.revision = 2
shellCtx._onBarWidgetRegistryChanged()
shellCtx.barWidgetRegistry.widgets = { 'omarchy.w2': { component: { id: 2 }, metadata: { displayName: 'W2' } } }
shellCtx.barWidgetRegistry.revision = 3
shellCtx._onBarWidgetRegistryChanged()

assert(syncInvocations === 0, 'barWidgetRegistry.changed does not run syncPluginApis synchronously')
assert(callLaterQueue.length === 1, `barWidgetRegistry.changed coalesces 3 changes into 1 queued sync, got ${callLaterQueue.length}`)
assert(widgetFacadeApi.revision === 0, 'widget facade is not refreshed until coalesced sync runs')

// Flush the queued Qt.callLater callback
while (callLaterQueue.length > 0) callLaterQueue.shift()()
assert(syncInvocations === 1, `coalesced sync runs syncPluginApis exactly once, got ${syncInvocations}`)
assert(widgetFacadeApi.revision === 3, `widget facade reaches final revision 3, got ${widgetFacadeApi.revision}`)
assert(!widgetFacadeApi.widgets['omarchy.w1'] && widgetFacadeApi.widgets['omarchy.w2']
  && widgetFacadeApi.widgets['omarchy.w2'].metadata.displayName === 'W2',
  'widget facade sees final registry snapshot after coalesced sync')
JS

pass "PluginSnapshotCache and shell.qml facade sync/coalescing pass"

require_quickshell "shell facade snapshot cache runtime test"

run_qml_fixture shell-facade-snapshot-cache "shell facade snapshot cache and sync coalescing runtime behavior" services Commons
