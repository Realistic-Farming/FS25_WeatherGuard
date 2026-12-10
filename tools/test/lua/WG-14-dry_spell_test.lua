-- WG-14-dry_spell_test.lua - issue 14, option 3.
--
-- The drought outlook (getDroughtOutlook, isDrySpell) counts the dry run that is going on:
-- the dry time so far (the engine's rain clock, Weather:getTimeSinceLastRain, game minutes)
-- plus the dry time ahead (the real forecast, up to its first rain item). A dry spell is half
-- a month of game time: 15 days at a 30-day month, 12 game hours at a 1-day month
-- (Environment.daysPerPeriod). Rows go through the module's real entry (WeatherGuard.new()
-- and getDroughtOutlook / isDrySpell) over a mock world that follows the engine's forecast
-- item shape. A read goes through `read`, so an absent method FAILS a row instead of
-- stopping the file with a Lua error.
--!load: src/Logger.lua, src/WeatherGuard.lua, src/weather/DroughtScanner.lua

local function read(wg, name, ...)
  local f = wg[name]
  if type(f) ~= "function" then return nil end
  return f(wg, ...)
end

local HOUR   = 60 * 60 * 1000
local DAY_MS = 24 * HOUR
local TODAY  = 100


local function read(wg, name, ...)
  local f = wg[name]
  if type(f) ~= "function" then return nil end
  return f(wg, ...)
end

-- item spec: { day offset, start hour, duration hours, rain scale, season }
local function mkItems(specs, today)
  local items = {}
  for i, sp in ipairs(specs) do
    items[i] = { startDay = (today or TODAY) + sp[1], startDayTime = sp[2] * HOUR,
                 duration = sp[3] * HOUR, rain = sp[4], season = sp[5] or 1, objectIndex = i }
  end
  return items
end

---@param o table  specs, nowHour, today, sinceRain, daily (table by day: {high, low}),
---                dropItems, dropRainClock, dropVariation, dropForecast, dpm, mode
local function newWorld(o)
  local today = o.today or TODAY
  local items = o.specs and mkItems(o.specs, today) or {}
  local weather = {}
  if not o.dropItems then weather.forecastItems = items end
  if not o.dropVariation then
    weather.getForecastInstanceVariation = function(_self, item)
      return { rain = { rainfallScale = item.rain } }
    end
  end
  if not o.dropRainClock then
    weather.getTimeSinceLastRain = function() return o.sinceRain or 0 end
  end
  if not o.dropForecast then
    weather.forecast = {
      getDailyForecast = function(_self, n)
        local dd = o.daily and o.daily[n]
        if o.sentinel or dd == "sentinel" then
          return { day = today + n, highTemperature = -math.huge, lowTemperature = math.huge }
        end
        dd = dd or { 22, 10 }
        return { day = today + n, highTemperature = dd[1], lowTemperature = dd[2] }
      end,
    }
  end
  weather.temperatureUpdater = { getTemperatureAtTime = function() return 15 end }
  weather.getCurrentMinMaxTemperatures = function() return 10, 22 end
  weather.getRainFallScale = function() return 0 end
  weather.getIsRaining = function() return false end

  local env = {
    weather = weather, currentMonotonicDay = today, dayTime = (o.nowHour or 0) * HOUR,
    currentSeason = o.season or 1, daysPerPeriod = o.dpm or 1,
  }
  g_currentMission = { environment = env, missionInfo = { savegameDirectory = "/save" },
                       getIsServer = function() return true end }
  local wg = WeatherGuard.new()
  if o.mode then wg.weatherMode = o.mode end
  return wg, env, weather, items
end


local DAY_MIN = 1440
local function near(name, got, want, tol) T.near(name, got, want, tol or 1e-9) end
local function minus(a, b) if a == nil then return nil end return a - b end
local function outlook(o) local wg = newWorld(o); return read(wg, "getDroughtOutlook"), wg end

-- Forecast of `days` dry days from midnight, then a rain item of 6 hours (or none).
local function dryThenRain(days, rainAfter)
  local specs = { { 0, 0, 24 * days, 0.0 } }
  if rainAfter then specs[#specs + 1] = { days, 0, 6, 0.5 } end
  return specs
end

-- ══════════════════════════════════════════════════════════
-- A. 30-day month: the threshold is 15 days, back and ahead together
-- ══════════════════════════════════════════════════════════
do
  -- 6 days since rain (8640 min) + 9 dry forecast days = 15 days: at the threshold.
  local o, wg = outlook({ dpm = 30, nowHour = 0, sinceRain = 6 * DAY_MIN, specs = dryThenRain(9, false) })
  T.ok("A1 the outlook is a table", type(o) == "table")
  near("A2 the dry run is 15 days (6 back + 9 ahead)", o and o.dryDays, 15)
  near("A3 6 days back", o and o.daysBack, 6)
  near("A4 9 days ahead", o and o.daysAhead, 9)
  near("A5 the threshold is 15 days", o and o.thresholdDays, 15)
  T.eq("A6 a dry spell at the threshold", o and o.isDrySpell, true)
  near("A7 severity 0 at the threshold", o and o.severity, 0)
  T.eq("A8 isDrySpell agrees", read(wg, "isDrySpell"), true)
  near("A9 dryHours", o and o.dryHours, 15 * 24)
  T.eq("A10 source is forecast", o and o.source, "forecast")

  local o2, wg2 = outlook({ dpm = 30, nowHour = 0, sinceRain = 6 * DAY_MIN - 1, specs = dryThenRain(9, false) })
  T.eq("A11 one minute short is not a dry spell", o2 and o2.isDrySpell, false)
  T.eq("A12 isDrySpell agrees", read(wg2, "isDrySpell"), false)

  -- The forecast alone (nothing back) does not make a spell at 30 days a month.
  local o3 = outlook({ dpm = 30, nowHour = 0, sinceRain = 0, specs = dryThenRain(9, false) })
  T.eq("A13 9 dry forecast days alone are not half a month", o3 and o3.isDrySpell, false)
  -- The clock alone does, with an empty forecast array.
  local o4 = outlook({ dpm = 30, nowHour = 0, sinceRain = 20 * DAY_MIN, specs = {} })
  T.eq("A14 20 days since rain, no forecast: a dry spell", o4 and o4.isDrySpell, true)
  near("A15 nothing ahead", o4 and o4.daysAhead, 0)
  near("A16 severity (20-15)/15", o4 and o4.severity, 5 / 15)
  local o5 = outlook({ dpm = 30, nowHour = 0, sinceRain = 45 * DAY_MIN, specs = {} })
  near("A17 severity clamps at 1", o5 and o5.severity, 1)
end

-- ══════════════════════════════════════════════════════════
-- B. The threshold scales with the month length
-- ══════════════════════════════════════════════════════════
do
  -- 1 day a month: half a month is 12 game hours.
  local o = outlook({ dpm = 1, nowHour = 0, sinceRain = 5 * 60, specs = { { 0, 0, 7, 0.0 }, { 0, 7, 3, 0.5 }, { 0, 10, 14, 0.0 } } })
  near("B1 5 h back + 7 h ahead = 12 h", o and o.dryHours, 12)
  near("B2 the threshold is half a day", o and o.thresholdDays, 0.5)
  T.eq("B3 12 hours is a dry spell at 1 day a month", o and o.isDrySpell, true)
  local o2 = outlook({ dpm = 1, nowHour = 0, sinceRain = 5 * 60, specs = { { 0, 0, 6.9, 0.0 }, { 0, 6.9, 3, 0.5 }, { 0, 9.9, 14.1, 0.0 } } })
  T.eq("B4 11.9 hours is not", o2 and o2.isDrySpell, false)
  local o3 = outlook({ dpm = 2, nowHour = 0, sinceRain = 23 * 60, specs = { { 0, 0, 0.5, 0.0 }, { 0, 0.5, 2, 0.5 } } })
  T.eq("B5 2 days a month: 23.5 h is short of 24 h", o3 and o3.isDrySpell, false)
  local o4 = outlook({ dpm = 2, nowHour = 0, sinceRain = 23 * 60, specs = { { 0, 0, 1, 0.0 }, { 0, 1, 2, 0.5 } } })
  T.eq("B6 2 days a month: 24 h is a dry spell", o4 and o4.isDrySpell, true)
  near("B7 2 days a month: threshold 1 day", o4 and o4.thresholdDays, 1)
  local o5 = outlook({ dpm = 12, nowHour = 0, sinceRain = 6 * DAY_MIN, specs = {} })
  T.eq("B8 12 days a month: 6 days is a dry spell", o5 and o5.isDrySpell, true)
  local o6 = outlook({ dpm = 12, nowHour = 0, sinceRain = 6 * DAY_MIN - 1, specs = {} })
  T.eq("B9 12 days a month: one minute less is not", o6 and o6.isDrySpell, false)
  local o8 = outlook({ dpm = 12, nowHour = 0, sinceRain = 9 * DAY_MIN, specs = {} })
  near("B11 severity scales with the threshold: (9-6)/6 at 12 days a month", o8 and o8.severity, 0.5)
  local o9 = outlook({ dpm = 1, nowHour = 0, sinceRain = 9 * 60, specs = { { 0, 0, 6, 0.0 } } })
  near("B12 1 day a month: 15 h run, (15-12)/12", o9 and o9.severity, 0.25)
  -- A fraction of days (a mod can set it) scales the same way.
  local o7 = outlook({ dpm = 0.5, nowHour = 0, sinceRain = 6 * 60, specs = {} })
  T.eq("B10 a half-day month: 6 h is a dry spell", o7 and o7.isDrySpell, true)
end

-- ══════════════════════════════════════════════════════════
-- C. What ends the run
-- ══════════════════════════════════════════════════════════
do
  -- Rain on day 3 at 06:00: 3.25 days ahead; 2 days back.
  local o = outlook({ dpm = 30, nowHour = 0, sinceRain = 2 * DAY_MIN, specs = {
    { 0, 0, 24 * 3 + 6, 0.0 }, { 3, 6, 4, 0.6 }, { 3, 10, 14, 0.0 }, { 4, 0, 24, 0.0 } } })
  near("C1 ahead stops at the first rain item (3.25 days)", o and o.daysAhead, 3.25)
  near("C2 the run is back + ahead", o and o.dryDays, 5.25)
  T.eq("C3 not a dry spell at 30 days a month", o and o.isDrySpell, false)
  -- Raining now: nothing ahead, and the engine clock is 0.
  local o2 = outlook({ dpm = 1, nowHour = 3, sinceRain = 0, specs = { { 0, 0, 6, 0.4 }, { 0, 6, 18, 0.0 } } })
  near("C4 raining now: 0 days ahead", o2 and o2.daysAhead, 0)
  near("C5 raining now: dry run 0", o2 and o2.dryDays, 0)
  T.eq("C6 raining now: no dry spell", o2 and o2.isDrySpell, false)
  -- Raining now with a stale clock: the run is 0.
  local o2b = outlook({ dpm = 1, nowHour = 3, sinceRain = 20 * 60, specs = { { 0, 0, 6, 0.4 }, { 0, 6, 18, 0.0 } } })
  T.eq("C6b raining now, stale clock of 20 h: no dry spell", o2b and o2b.isDrySpell, false)
  near("C6c dry run 0", o2b and o2b.dryDays, 0)
  -- The 0.1 line: above is rain, at 0.1 is dry.
  local o3 = outlook({ dpm = 30, nowHour = 0, sinceRain = 0, specs = { { 0, 0, 24, 0.1 }, { 1, 0, 24, 0.11 } } })
  near("C7 a scale of 0.1 is dry, 0.11 is rain: one day ahead", o3 and o3.daysAhead, 1)
  -- Today at 14:00: the current item started at 06:00, the rain starts at 20:00.
  local o4 = outlook({ dpm = 30, nowHour = 14, sinceRain = 100, specs = { { 0, 6, 14, 0.0 }, { 0, 20, 4, 0.5 } } })
  near("C8 mid-day: 6 hours ahead (14:00 to 20:00)", minus(o4 and o4.dryHours, 100 / 60), 6)
  -- An item that is over already does not count (the engine drops it; a stale one must not end the run).
  local o5 = outlook({ dpm = 30, nowHour = 14, sinceRain = 0, specs = { { 0, 2, 3, 0.9 }, { 0, 5, 19, 0.0 } } })
  near("C9 a rain item in the past does not end the run: 10 h ahead", o5 and o5.dryHours, 10)
  -- Climate fill is not used: a short month in Wet mode with an all-dry forecast stays all dry.
  local o6 = outlook({ dpm = 1, mode = 4, nowHour = 0, sinceRain = 0, specs = { { 0, 0, 24 * 9, 0.0 } } })
  near("C10 no climate fill: 9 dry days ahead in Wet mode", o6 and o6.daysAhead, 9)
  T.eq("C11 source stays forecast", o6 and o6.source, "forecast")
end

-- ══════════════════════════════════════════════════════════
-- D. Absent and unreadable: honest, never a made-up dry run
-- ══════════════════════════════════════════════════════════
do
  -- Clock unreadable: only the forecast counts, and the back part is nil, not 0.
  local o = outlook({ dpm = 1, nowHour = 0, dropRainClock = true, specs = { { 0, 0, 24, 0.0 } } })
  T.ok("D1 the outlook is still a table", type(o) == "table")
  T.eq("D2 daysBack is nil when the clock is unreadable", o and o.daysBack, nil)
  near("D3 the forecast part still counts", o and o.daysAhead, 1)
  T.eq("D4 a day of dry forecast is a spell at 1 day a month", o and o.isDrySpell, true)
  -- Forecast items unreadable: the engine clock still counts, the ahead part is nil.
  local o2 = outlook({ dpm = 1, nowHour = 0, sinceRain = 15 * 60, dropItems = true })
  T.eq("D5 no forecast items: the clock alone (15 h) is a dry spell at 1 day a month", o2 and o2.isDrySpell, true)
  T.eq("D6 daysAhead is nil", o2 and o2.daysAhead, nil)
  -- An item with an unreadable rain scale: same.
  local o3 = outlook({ dpm = 1, nowHour = 0, sinceRain = 5 * 60, dropVariation = true, specs = { { 0, 0, 24, 0.0 } } })
  T.eq("D7 unreadable rain scale: 5 h of clock alone is not a spell, and not a made-up dry day", o3 and o3.isDrySpell, false)
  -- Neither readable: neutral.
  local o3b = outlook({ dpm = 1, nowHour = 0, dropRainClock = true, dropItems = true })
  T.eq("D7b nothing readable: neutral", o3b and o3b.isDrySpell, false)
  near("D7c neutral dryHours 0", o3b and o3b.dryHours, 0)
  -- No month length.
  local wg, env = newWorld({ nowHour = 0, sinceRain = 99999, specs = { { 0, 0, 24, 0.0 } } })
  env.daysPerPeriod = nil
  T.eq("D8 no month length: no dry spell", read(wg, "getDroughtOutlook").isDrySpell, false)
  env.daysPerPeriod = 0
  T.eq("D9 a month length of 0: no dry spell, no divide by zero", read(wg, "getDroughtOutlook").isDrySpell, false)
  env.daysPerPeriod = 0 / 0
  T.eq("D10 NaN month length: no dry spell", read(wg, "getDroughtOutlook").isDrySpell, false)
  -- A negative or NaN clock is not read as dry minutes.
  local o4 = outlook({ dpm = 30, nowHour = 0, sinceRain = -5, specs = {} })
  T.eq("D11 a negative clock reads as unreadable", o4 and o4.daysBack, nil)
  local o5 = outlook({ dpm = 30, nowHour = 0, sinceRain = 0 / 0, specs = {} })
  T.eq("D12 a NaN clock reads as unreadable", o5 and o5.daysBack, nil)
  -- A new game: the engine starts the clock at 9999999 ms (about 167 minutes).
  local o6 = outlook({ dpm = 1, nowHour = 6, sinceRain = 9999999 / 60000, specs = { { 0, 0, 24, 0.0 } } })
  near("D13 a new game's start value counts as 2.78 hours back", minus(o6 and o6.dryHours, 18), 9999999 / 3600000)
end

-- ══════════════════════════════════════════════════════════
-- E. The engine's drought flag still lifts a dry outlook that has no spell yet
-- ══════════════════════════════════════════════════════════
do
  local specs = { { 0, 0, 48, 0.0 } }
  local wg, env, weather, items = newWorld({ dpm = 30, nowHour = 0, sinceRain = 2 * DAY_MIN, specs = specs })
  items[1].isDraught = true
  local o = read(wg, "getDroughtOutlook")
  T.eq("E1 below the threshold", o.isDrySpell, false)
  near("E2 an engine drought flag sets severity 0.1", o.severity, 0.1)
  local wg2, _, _, items2 = newWorld({ dpm = 30, nowHour = 0, sinceRain = 20 * DAY_MIN, specs = specs })
  items2[1].isDraught = true
  near("E3 flag and a spell: (22-15)/15 * 1.2 (20 back + 2 ahead)", read(wg2, "getDroughtOutlook").severity, (7 / 15) * 1.2)
end
