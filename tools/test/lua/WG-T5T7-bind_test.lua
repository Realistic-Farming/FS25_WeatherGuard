-- WG-T5T7-bind_test.lua - the core-service bind: one flag per service, and the
-- SettingsHub row reads the live mode.
--   WG-T7: a service that binds first (the ledger) must not stop the hub from
--          binding when it appears later.
--   WG-T5: the hub registration carries read(key), so a restored mode shows
--          on the row and not the default.
--!load: src/Logger.lua, src/WeatherGuard.lua, src/weather/DroughtScanner.lua

local function clearWorld()
  g_currentMission = { missionInfo = { savegameDirectory = "/save" },
                       getIsServer = function() return true end }
  g_stateLedger, g_networkSync, g_settingsHub = nil, nil, nil
end

local function fakeLedger(calls)
  return { registerModule = function(_s, id, spec)
    calls.ledger = (calls.ledger or 0) + 1; calls.ledgerSpec = spec end }
end
local function fakeNs(calls)
  return {
    registerModule = function(_s, id, spec) calls.ns = (calls.ns or 0) + 1 end,
    registerAction = function() calls.nsAction = (calls.nsAction or 0) + 1 end,
    markDirty = function() end,
  }
end
local function fakeHub(calls)
  return { registerModule = function(_s, id, spec)
    calls.hub = (calls.hub or 0) + 1; calls.hubSpec = spec end }
end

-- WG-T7: ledger first, hub later.
do
  clearWorld()
  local calls = {}
  g_stateLedger = fakeLedger(calls)
  local wg = WeatherGuard.new()
  wg:onMissionLoaded()
  T.eq("T7: the ledger bound at load", calls.ledger, 1)
  T.eq("T7: no hub yet, so bedrock is not done", wg.bedrockBound, false)
  T.isNil("T7: no hub row yet", calls.hub)

  g_settingsHub = fakeHub(calls)
  wg:update(16)
  T.eq("T7: the hub row registers once the hub exists", calls.hub, 1)
  T.eq("T7: the ledger is not registered a second time", calls.ledger, 1)
  T.eq("T7: still not done: the sync service never appeared", wg.bedrockBound, false)

  g_networkSync = fakeNs(calls)
  wg:update(16)
  T.eq("T7: the sync service binds when it appears", calls.ns, 1)
  T.eq("T7: and its action once", calls.nsAction, 1)
  T.eq("T7: every service bound, bedrock is done", wg.bedrockBound, true)
  wg:update(16)
  T.eq("T7: a bound guard never registers again (hub)", calls.hub, 1)
  T.eq("T7: a bound guard never registers again (ledger)", calls.ledger, 1)
  T.eq("T7: a bound guard never registers again (sync)", calls.ns, 1)
end

-- WG-T7: all three at once, and the reverse order.
do
  clearWorld()
  local calls = {}
  g_stateLedger, g_networkSync, g_settingsHub = fakeLedger(calls), fakeNs(calls), fakeHub(calls)
  local wg = WeatherGuard.new()
  wg:onMissionLoaded()
  T.eq("T7: all present at once binds everything", wg.bedrockBound, true)
  T.eq("T7: one hub registration", calls.hub, 1)

  clearWorld()
  calls = {}
  g_settingsHub = fakeHub(calls)
  wg = WeatherGuard.new()
  wg:onMissionLoaded()
  T.eq("T7: hub first, ledger later: hub bound", calls.hub, 1)
  g_stateLedger = fakeLedger(calls)
  wg:update(16)
  T.eq("T7: the ledger binds on the retry", calls.ledger, 1)
  T.eq("T7: hub not registered twice", calls.hub, 1)
end

-- WG-T7: ledger and sync first, hub later (done must wait for the hub).
do
  clearWorld()
  local calls = {}
  g_stateLedger, g_networkSync = fakeLedger(calls), fakeNs(calls)
  local wg = WeatherGuard.new()
  wg:onMissionLoaded()
  wg:update(16)
  wg:update(16)
  T.eq("T7: sync registered once across retries", calls.ns, 1)
  T.eq("T7: sync action registered once across retries", calls.nsAction, 1)
  T.eq("T7: not done without the hub", wg.bedrockBound, false)
  g_settingsHub = fakeHub(calls)
  wg:update(16)
  T.eq("T7: the hub binds late", calls.hub, 1)
  T.eq("T7: and then bedrock is done", wg.bedrockBound, true)
end

-- WG-T7: mission delete lets the next mission bind again.
do
  clearWorld()
  local calls = {}
  g_stateLedger, g_networkSync, g_settingsHub = fakeLedger(calls), fakeNs(calls), fakeHub(calls)
  local wg = WeatherGuard.new()
  wg:onMissionLoaded()
  wg:onMissionDelete()
  T.eq("T7: delete clears the hub flag", wg.settingsHubBound, false)
  wg:onMissionLoaded()
  T.eq("T7: a new mission registers the hub again", calls.hub, 2)
  T.eq("T7: a new mission registers the ledger again", calls.ledger, 2)
  T.eq("T7: a new mission registers the sync again", calls.ns, 2)
end

-- WG-T5: the row reads the live mode.
do
  clearWorld()
  local calls = {}
  g_stateLedger, g_settingsHub = fakeLedger(calls), fakeHub(calls)
  local wg = WeatherGuard.new()
  wg:onMissionLoaded()
  local spec = calls.hubSpec
  T.eq("T5: the hub spec has a read callback", type(spec.read), "function")
  T.eq("T5: before any change it reads the default", spec.read("weatherMode"), WeatherGuard.MODE_DEFAULT)
  calls.ledgerSpec.deserialize({ weatherMode = 4 })
  T.eq("T5: a restored mode 4 shows on the row", spec.read("weatherMode"), 4)
  wg:_applyWeatherMode(2, "test")
  T.eq("T5: a later change shows too", spec.read("weatherMode"), 2)
  T.isNil("T5: an unknown key reads nil", spec.read("other"))
  T.isNil("T5: a nil key reads nil", spec.read(nil))
end
