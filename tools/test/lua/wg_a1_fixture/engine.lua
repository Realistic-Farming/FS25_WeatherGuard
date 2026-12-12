-- Engine stubs for WG-A1: what main.lua needs to hook, and a weather object that behaves as the
-- base game's does (Weather.lua: getIsRaining/getIsSnowing at 0.05, getForecastInstanceVariation,
-- weatherObjects[season][i] with variations; Environment.lua: period, visual period, getPeriodFromDay).
source = function() end
Mission00 = { load = function() end, loadMission00Finished = function() end }
FSBaseMission = { update = function() end, delete = function() end }
FSCareerMissionInfo = { saveToXMLFile = function() end }
Utils = {
  appendedFunction  = function(a, b) return function(...) a(...); return b(...) end end,
  prependedFunction = function(a, b) return function(...) b(...); return a(...) end end,
}
addConsoleCommand = function() end
WeatherGuardModDirectory = ""
WG_ENGINE = {}
local DAY_MS = 86400000

-- table spec: { [season] = { { type, weight, { {w, minH, maxH, minT, maxT, rain, snow, hail} } } } }
function WG_ENGINE.objects(spec, disastersOff)
  local out = {}
  for season, objs in pairs(spec) do
    out[season] = {}
    for i, o in ipairs(objs) do
      local variations = {}
      for j, v in ipairs(o[3]) do
        variations[j] = { weight = v[1], minHours = v[2], maxHours = v[3], minTemperature = v[4], maxTemperature = v[5],
          rain = { rainfallScale = v[6], snowfallScale = v[7], hailfallScale = v[8] } }
      end
      local disaster = o[1] == "HAIL" or o[1] == "TWISTER"
      out[season][i] = { weight = o[2], variations = variations,
        getIsAvailable = function() return not (disaster and disastersOff) end }
    end
  end
  return out
end

-- o: table (spec), disastersOff, period, visualPeriod, locked, dpp, day (monotonic), currentDay,
--    window {min,max}, T, clock (minutes), rain, snow, hail, items
function WG_ENGINE.world(o)
  o = o or {}
  local weather = {
    weatherObjects = o.objects or WG_ENGINE.objects(o.table or WG_A1_BASE, o.disastersOff),
    live = { window = o.window or { 19, 29 }, T = o.T or 28.95, clock = o.clock or 1e9,
             rain = o.rain or 0, snow = o.snow or 0, hail = o.hail or 0 },
    forecastItems = o.items,
  }
  weather.getCurrentMinMaxTemperatures = function(self) return self.live.window[1], self.live.window[2] end
  weather.getTimeSinceLastRain = function(self) return self.live.clock end
  weather.temperatureUpdater = { getTemperatureAtTime = function() return weather.live.T end }
  weather.getRainFallScale = function(self) return self.live.rain end
  weather.getSnowFallScale = function(self) return self.live.snow end
  weather.getHailFallScale = function(self) return self.live.hail end
  weather.getIsRaining = function(self) return self.live.rain > 0.05 end
  weather.getIsSnowing = function(self) return self.live.snow > 0.05 end
  weather.getIsHailing = function(self) return self.live.hail > 0.05 end
  weather.getForecastInstanceVariation = function(self, it)
    return self.weatherObjects[it.season][it.objectIndex].variations[it.variationIndex]
  end
  local period = o.period or 5
  local dpp = o.dpp or 1
  local env = {
    weather = weather, daysPerPeriod = dpp, currentPeriod = period,
    currentDay = o.currentDay or ((period - 1) * dpp + 1),
    currentVisualPeriod = o.visualPeriod or period, visualPeriodLocked = o.locked or false,
    currentSeason = math.floor((period - 1) / 3) + 1,
    currentMonotonicDay = o.day or 100, dayTime = 15 * 3600000, currentHour = 15,
  }
  env.getPeriodFromDay = function(self, day)
    local seasonalDay = self.currentDay + (day - self.currentMonotonicDay)
    return math.ceil(((seasonalDay - 1) % (self.daysPerPeriod * 12) + 1) / self.daysPerPeriod)
  end
  g_currentMission = { environment = env, missionInfo = {}, getIsServer = function() return true end }
  return env, weather
end

-- The mod's own hooks, in the engine's order. Returns what a consumer holds.
function WG_ENGINE.load()
  Mission00.load(g_currentMission)
  Mission00.loadMission00Finished(g_currentMission)
  return g_currentMission.weatherGuard
end
function WG_ENGINE.frame() FSBaseMission.update(g_currentMission, 16) end

-- Seasonal Crop Stress's read (WeatherIntegration:getHumidity).
function WG_ENGINE.read(wg)
  local ok, sky = pcall(function() return wg:getCurrentSky() end)
  if not ok then error(sky) end
  return sky.humidity, sky.humidityDefaulted, sky
end
