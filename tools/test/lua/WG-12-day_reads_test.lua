-- WG-12-day_reads_test.lua - issue 12 option B and issue 13 option E.
--
-- The day reads: getForecastDayRain, getForecastDayTemperature, getForecastDayHumidity.
-- They read the whole forecast day d, where getForecastRain / getForecastTemperature /
-- getForecastHumidity read one moment of it. The reads go through the module's real entry
-- (WeatherGuard.new() and its public methods) over a mock world that follows the engine's
-- forecast item shape (startDay, startDayTime, duration, season, objectIndex) and the
-- engine's getDailyForecast sentinels (WeatherForecast.lua, +/- math.huge).
--
-- A read goes through `read`, so on a source without the new methods a row FAILS (nil)
-- instead of stopping the file with a Lua error.
--!load: src/Logger.lua, src/WeatherGuard.lua, src/weather/DroughtScanner.lua

local HOUR   = 60 * 60 * 1000
local DAY_MS = 24 * HOUR
local TODAY  = 100

-- The engine's own constant, WeatherForecast.CURVE_TOP_TIME.
WeatherForecast = { CURVE_TOP_TIME = 0.64788735773 }
local TOP_MIN = 0.64788735773 * 1440   -- minutes into the day of the day's warmest hour

local function read(wg, name, ...)
  local f = wg[name]
  if type(f) ~= "function" then return nil end
  return f(wg, ...)
end

-- Independent reference: the month-and-hour model (WG-A1) written out again in the test,
-- so a change of the model in the source shows here instead of moving both sides together.
-- Rows are HUMIDITY_DRY of period 4 and period 8, at hours 0, 3, ..., 21.
local ROW4 = { 69, 73, 74, 57, 46, 44, 53, 63 }
local ROW8 = { 72, 75, 78, 64, 48, 45, 53, 62 }
local function refHumidity(row, minutes)
  local hour = 0.64788735773 * 24          -- the engine's warmest time of day
  local i = math.floor(hour / 3) + 1
  local dry = row[i] + (row[i + 1] - row[i]) * (hour - (i - 1) * 3) / 3
  return math.min(0.98, dry / 100 + 0.20 * math.exp(-minutes / 660))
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
    currentPeriod = 4, currentVisualPeriod = 4,
  }
  env.getPeriodFromDay = function(_self, day)
    if o.periodOf then return o.periodOf(day - today) end
    return 4
  end
  g_currentMission = { environment = env, missionInfo = { savegameDirectory = "/save" },
                       getIsServer = function() return true end }
  local wg = WeatherGuard.new()
  if o.mode then wg.weatherMode = o.mode end
  return wg, env, weather, items
end

local function near(name, got, want, tol) T.near(name, got, want, tol or 1e-9) end

-- ══════════════════════════════════════════════════════════
-- A. getForecastDayRain: the whole day, where the one-moment getter is blind
-- ══════════════════════════════════════════════════════════
-- Midnight read (the day change, when Soil's material wetness settles): a 06:00-09:00
-- shower on day 0. getForecastRain(0) samples 00:00 and sees a dry slot.
do
  local wg = newWorld({ nowHour = 0, specs = {
    { 0, 0, 6, 0.0 }, { 0, 6, 3, 0.5 }, { 0, 9, 15, 0.0 }, { 1, 0, 24, 0.0 },
  } })
  near("A1 the one-moment getter sees nothing at 00:00 (it is unchanged)", wg:getForecastRain(0), 0.0)
  local r = read(wg, "getForecastDayRain", 0)
  T.ok("A2 day 0 returns a table", type(r) == "table")
  near("A3 the day's rain scale is the shower's", r and r.rainScale, 0.5)
  near("A4 the shower lasts 3 hours", r and r.rainHours, 3)
  near("A5 the whole day is covered", r and r.coveredHours, 24)
  local r1 = read(wg, "getForecastDayRain", 1)
  near("A6 a dry day: rain scale 0", r1 and r1.rainScale, 0)
  near("A7 a dry day: 0 rain hours", r1 and r1.rainHours, 0)
  near("A8 a dry day: 24 hours covered", r1 and r1.coveredHours, 24)
end

-- Largest scale, several items, the threshold.
do
  local wg = newWorld({ nowHour = 0, specs = {
    { 0, 0, 4, 0.3 }, { 0, 4, 2, 0.7 }, { 0, 6, 6, 0.1 }, { 0, 12, 4, 0.05 }, { 0, 16, 8, 0.0 },
  } })
  local r = read(wg, "getForecastDayRain", 0)
  near("A9 the largest scale of the day wins", r and r.rainScale, 0.7)
  near("A10 rain hours count items above 0.1 only: 4 + 2, not the 0.1 and 0.05 items", r and r.rainHours, 6)
  local wg2 = newWorld({ nowHour = 0, specs = { { 0, 0, 12, 0.05 }, { 0, 12, 12, 0.1 } } })
  local r2 = read(wg2, "getForecastDayRain", 0)
  near("A11 a scale of 0.1 is the largest scale of the day", r2 and r2.rainScale, 0.1)
  near("A12 a scale of exactly 0.1 is not rain (above, as in getEffectiveRain)", r2 and r2.rainHours, 0)
end

-- Items that cross midnight split their hours between the two days.
do
  local wg = newWorld({ nowHour = 0, specs = {
    { 0, 0, 20, 0.0 }, { 0, 20, 10, 0.6 }, { 1, 6, 18, 0.0 }, { 2, 0, 24, 0.0 },
  } })
  local d0 = read(wg, "getForecastDayRain", 0)
  local d1 = read(wg, "getForecastDayRain", 1)
  near("A13 day 0 holds 4 hours of the item that starts at 20:00", d0 and d0.rainHours, 4)
  near("A14 day 1 holds the other 6 hours", d1 and d1.rainHours, 6)
  near("A15 day 1 sees the scale of the item that began the day before", d1 and d1.rainScale, 0.6)
  near("A16 day 1 is covered whole", d1 and d1.coveredHours, 24)
end

-- Coverage: today after the day change, and the last forecast day.
do
  local wg = newWorld({ nowHour = 12, specs = {
    { 0, 10, 8, 0.4 }, { 0, 18, 6, 0.0 }, { 1, 0, 24, 0.0 }, { 2, 0, 18, 0.0 },
  } })
  local r0 = read(wg, "getForecastDayRain", 0)
  near("A17 today at noon: the ended items are gone, 14 hours covered", r0 and r0.coveredHours, 14)
  near("A18 today at noon: the rain of the covered hours counts", r0 and r0.rainHours, 8)
  local r2 = read(wg, "getForecastDayRain", 2)
  near("A19 the last forecast day is partly covered: 18 hours", r2 and r2.coveredHours, 18)
  T.isNil("A20 the day after the last item is nil (the honest edge)", read(wg, "getForecastDayRain", 3))
  local far = read(wg, "getForecastDayRain", 400)
  T.isNil("A21 far past the horizon is nil " .. tostring(far and far.coveredHours), far)
end

-- Inputs and unreadable states.
do
  local wg = newWorld({ nowHour = 0, specs = { { 0, 0, 24, 0.5 }, { 1, 0, 24, 0.0 } } })
  T.isNil("A22 a negative daysAhead is nil", read(wg, "getForecastDayRain", -1))
  T.isNil("A23 NaN is nil", read(wg, "getForecastDayRain", 0 / 0))
  local r = read(wg, "getForecastDayRain", 1.9)
  near("A24 a fraction floors to a whole day (1.9 reads day 1)", r and r.rainScale, 0)
  local r0 = read(wg, "getForecastDayRain", nil)
  near("A25 a missing argument reads day 0, as in the other getters", r0 and r0.rainScale, 0.5)
  local rs = read(wg, "getForecastDayRain", "1")
  near("A26 a numeric string reads that day", rs and rs.rainScale, 0)
end
do
  local wg = newWorld({ nowHour = 0, dropItems = true })
  T.isNil("A27 no forecastItems array: nil", read(wg, "getForecastDayRain", 0))
  wg = newWorld({ nowHour = 0, specs = { { 0, 0, 24, 0.5 } }, dropVariation = true })
  T.isNil("A28 an overlapping item with unreadable rain: nil, never a fake 0", read(wg, "getForecastDayRain", 0))
  g_currentMission = nil
  T.isNil("A29 no mission: nil", read(WeatherGuard.new(), "getForecastDayRain", 0))
end

-- A long save: no absolute millisecond scalar is built.
do
  local wg = newWorld({ today = 40000, nowHour = 0, specs = {
    { 0, 0, 20, 0.0 }, { 0, 20, 10, 0.6 }, { 1, 6, 18, 0.0 },
  } })
  local r = read(wg, "getForecastDayRain", 1)
  near("A30 day 40000: the item that crosses midnight still gives 6 hours", r and r.rainHours, 6)
end

-- ══════════════════════════════════════════════════════════
-- B. No climate fill on the day reads; the fill stays on getEffectiveRain (issue 13, E)
-- ══════════════════════════════════════════════════════════
do
  local filled, dayRainSeen, effFilledMode1 = 0, 0, 0
  for k = 0, 59 do
    local specs = { { 0, 0, 24, 0.0 }, { 1, 0, 24, 0.0 } }
    local wg = newWorld({ today = 5000 + k * 7, nowHour = 0, specs = specs, dpm = 1, mode = 3 })
    local eff = wg:getEffectiveRain(0)
    if eff.rainWasFilled then filled = filled + 1 end
    local r = read(wg, "getForecastDayRain", 0)
    if r == nil or r.rainScale ~= 0 or r.rainHours ~= 0 then dayRainSeen = dayRainSeen + 1 end
    local wg1 = newWorld({ today = 5000 + k * 7, nowHour = 0, specs = specs, dpm = 1, mode = 1 })
    if wg1:getEffectiveRain(0).rainWasFilled then effFilledMode1 = effFilledMode1 + 1 end
  end
  T.ok("B1 getEffectiveRain still fills a sunny day at 1 day per month, Normal (kept for per-season readers): "
       .. filled .. " of 60", filled > 0)
  T.eq("B2 getForecastDayRain on the same 60 sunny days never reads rain", dayRainSeen, 0)
  T.eq("B3 mode 1: no fill from getEffectiveRain either", effFilledMode1, 0)
end

-- ══════════════════════════════════════════════════════════
-- C. getForecastDayTemperature
-- ══════════════════════════════════════════════════════════
do
  local wg = newWorld({ nowHour = 12, specs = { { 0, 0, 24 }, { 1, 0, 24 }, { 2, 0, 24 } },
                        daily = { [0] = { 25, 14 }, [1] = { 18.5, 7 }, [2] = { -3, -11 } } })
  local t0 = read(wg, "getForecastDayTemperature", 0)
  near("C1 day 0 high", t0 and t0.high, 25)
  near("C2 day 0 low", t0 and t0.low, 14)
  local t1 = read(wg, "getForecastDayTemperature", 1)
  near("C3 day 1 high", t1 and t1.high, 18.5)
  near("C4 day 1 low", t1 and t1.low, 7)
  local t2 = read(wg, "getForecastDayTemperature", 2)
  near("C5 a freezing day keeps its negative values: high", t2 and t2.high, -3)
  near("C6 a freezing day keeps its negative values: low", t2 and t2.low, -11)
  near("C7 the one-moment getter is unchanged (nil: the mock has no hourly forecast)",
       wg:getForecastTemperature(1) == nil and 0 or 1, 0)
  T.isNil("C8 past the horizon is nil", read(wg, "getForecastDayTemperature", 3))
  T.isNil("C9 negative is nil", read(wg, "getForecastDayTemperature", -1))
  T.isNil("C10 NaN is nil", read(wg, "getForecastDayTemperature", 0 / 0))
  local f = read(wg, "getForecastDayTemperature", 1.9)
  near("C11 a fraction floors", f and f.high, 18.5)
end
do
  -- Half covered: the engine reports math.huge for the point it does not cover.
  local wg = newWorld({ nowHour = 12, specs = { { 0, 0, 24 } } })
  wg:_weather().forecast.getDailyForecast = function()
    return { highTemperature = 21, lowTemperature = math.huge }
  end
  local t = read(wg, "getForecastDayTemperature", 0)
  T.ok("C12 high covered, low not: a table", type(t) == "table")
  near("C13 the high is read", t and t.high, 21)
  T.isNil("C14 the uncovered low is nil, never math.huge", t and t.low)
  wg:_weather().forecast.getDailyForecast = function()
    return { highTemperature = -math.huge, lowTemperature = math.huge }
  end
  T.isNil("C15 both uncovered: nil", read(wg, "getForecastDayTemperature", 0))
  wg:_weather().forecast.getDailyForecast = function() error("engine fault") end
  T.isNil("C16 a failing engine call: nil", read(wg, "getForecastDayTemperature", 0))
  wg:_weather().forecast.getDailyForecast = function() return { highTemperature = 0 / 0, lowTemperature = "x" } end
  T.isNil("C17 NaN and non-numbers: nil", read(wg, "getForecastDayTemperature", 0))
  wg:_weather().forecast = nil
  T.isNil("C18 no forecast object: nil", read(wg, "getForecastDayTemperature", 0))
end

-- ══════════════════════════════════════════════════════════
-- D. getForecastDayHumidity: the day's own rain clock and season
-- ══════════════════════════════════════════════════════════
-- Now 12:00 day 0, 30 minutes since rain. Day 1 has rain 05:00-08:00. Highs 22, lows 10.
local SPECS_D = {
  { 0, 0, 24, 0.0, 1 },
  { 1, 0, 5, 0.0, 1 }, { 1, 5, 3, 0.5, 1 }, { 1, 8, 16, 0.0, 1 },
  { 2, 0, 24, 0.0, 1 }, { 3, 0, 24, 0.0, 3 },
}
do
  local wg = newWorld({ nowHour = 12, sinceRain = 30, specs = SPECS_D,
                        periodOf = function(d) return d >= 3 and 8 or 4 end })
  -- Day 0: the warmest hour is 212.958 minutes away, all dry: clock = 30 + 212.958.
  local want0 = refHumidity(ROW4, 30 + (TOP_MIN - 720))
  near("D1 day 0: the clock runs on from now to the warmest hour", read(wg, "getForecastDayHumidity", 0), want0, 1e-9)
  -- Day 1: rain ended 08:00 on day 1, the warmest hour is 15:33: clock = 15:33 - 8:00.
  local want1 = refHumidity(ROW4, TOP_MIN - 480)
  near("D2 day 1: the clock counts from the rain item that ends 08:00", read(wg, "getForecastDayHumidity", 1), want1, 1e-9)
  -- Day 2: no rain since day 1 08:00.
  local want2 = refHumidity(ROW4, 1440 + TOP_MIN - 480)
  near("D3 day 2: the clock runs through the dry hours after the rain", read(wg, "getForecastDayHumidity", 2), want2, 1e-9)
  -- The one-moment getter keeps the clock of now (30 min) for every day.
  local old2 = wg:getForecastHumidity(2)
  -- The one-moment getter: driest dry hour of the day (15:00 in period 4, 44 percent) and today's clock.
  T.near("D4 the old getter is unchanged: today's rain clock for day 2", old2, 0.44 + 0.20 * math.exp(-30 / 660), 1e-9)
  T.ok("D5 the day read is drier than the old read for day 2", (read(wg, "getForecastDayHumidity", 2) or 2) < old2)
  -- Day 3 is in another month (period 8, a different table row).
  local want3 = refHumidity(ROW8, 2880 + TOP_MIN - 480)
  near("D6 day 3 takes its own month row", read(wg, "getForecastDayHumidity", 3), want3, 1e-9)
  T.ok("D7 and that is not the row of period 4",
       math.abs((read(wg, "getForecastDayHumidity", 3) or 0) - refHumidity(ROW4, 2880 + TOP_MIN - 480)) > 1e-4)
end
do
  -- Rain at the warmest hour: saturated.
  local wg = newWorld({ nowHour = 12, sinceRain = 500, specs = {
    { 0, 0, 24, 0.0 }, { 1, 0, 14, 0.0 }, { 1, 14, 4, 0.6 }, { 1, 18, 6, 0.0 } } })
  near("D8 rain at 15:33 of the day: HUMIDITY_WET", read(wg, "getForecastDayHumidity", 1), 0.90)
  -- Rain that falls after the warmest hour does not reset that day's clock.
  local wg2 = newWorld({ nowHour = 12, sinceRain = 500, specs = {
    { 0, 0, 24, 0.0 }, { 1, 0, 18, 0.0 }, { 1, 18, 6, 0.6 } } })
  near("D9 rain after the warmest hour is not in the clock",
       read(wg2, "getForecastDayHumidity", 1), refHumidity(ROW4, 500 + (1440 + TOP_MIN - 720)), 1e-9)
  -- Today after the warmest hour: the moment read is now.
  local wg3 = newWorld({ nowHour = 18, sinceRain = 90, specs = { { 0, 12, 12, 0.0 } } })
  near("D10 today after the warmest hour reads now", read(wg3, "getForecastDayHumidity", 0), refHumidity(ROW4, 90), 1e-9)
  -- Raining now, dry ahead: the clock is 0 now.
  local wg4 = newWorld({ nowHour = 6, sinceRain = 0, specs = { { 0, 0, 8, 0.6 }, { 0, 8, 16, 0.0 } } })
  near("D11 rain that ends 08:00: the clock counts from its end",
       read(wg4, "getForecastDayHumidity", 0), refHumidity(ROW4, TOP_MIN - 480), 1e-9)
end
do
  local wg = newWorld({ nowHour = 12, sinceRain = 30, specs = SPECS_D, dropRainClock = true })
  T.isNil("D12 unreadable rain clock: nil", read(wg, "getForecastDayHumidity", 1))
  wg = newWorld({ nowHour = 12, sinceRain = 30, specs = SPECS_D })
  T.isNil("D13 past the horizon: nil", read(wg, "getForecastDayHumidity", 4))
  T.isNil("D14 negative: nil", read(wg, "getForecastDayHumidity", -1))
  wg = newWorld({ nowHour = 12, sinceRain = 30, specs = SPECS_D, sentinel = true })
  near("D15 the model reads no temperature: sentinel temperatures change nothing",
       read(wg, "getForecastDayHumidity", 1), refHumidity(ROW4, TOP_MIN - 480), 1e-9)
  wg = newWorld({ nowHour = 12, sinceRain = 30, specs = SPECS_D, daily = { [1] = "sentinel" } })
  near("D16 and one uncovered temperature day changes nothing",
       read(wg, "getForecastDayHumidity", 1), refHumidity(ROW4, TOP_MIN - 480), 1e-9)
  wg = newWorld({ nowHour = 12, sinceRain = 30, specs = SPECS_D, periodOf = function() return 13 end })
  T.isNil("D17 a month with no table row: nil", read(wg, "getForecastDayHumidity", 1))
  wg = newWorld({ nowHour = 12, sinceRain = 30, specs = { { 0, 0, 24, 0.0 }, { 1, 0, 12, 0.0 } }, daily = { [1] = { 22, 10 } } })
  T.isNil("D18 the forecast does not reach the warmest hour of that day: nil", read(wg, "getForecastDayHumidity", 1))
  wg = newWorld({ nowHour = 12, sinceRain = 30, specs = SPECS_D, dropVariation = true })
  T.isNil("D19 unreadable item rain: nil", read(wg, "getForecastDayHumidity", 1))
  wg = newWorld({ nowHour = 12, sinceRain = -5, specs = SPECS_D })
  T.isNil("D20 a negative rain clock: nil", read(wg, "getForecastDayHumidity", 1))
  wg = newWorld({ nowHour = 12, sinceRain = 1e9, specs = SPECS_D })
  local h = read(wg, "getForecastDayHumidity", 0)
  T.ok("D21 a very long dry spell stays inside 0..1", type(h) == "number" and h >= 0 and h <= 1)
end

-- ══════════════════════════════════════════════════════════
-- E. The fence, the surface, the console line
-- ══════════════════════════════════════════════════════════
do
  local function snapshot(t, depth, seen)
    depth = depth or 0; seen = seen or {}
    if type(t) ~= "table" then return tostring(t) end
    if seen[t] or depth > 6 then return "<cycle>" end
    seen[t] = true
    local keys = {}
    for k in pairs(t) do table.insert(keys, k) end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    for _, k in ipairs(keys) do table.insert(parts, tostring(k) .. "=" .. snapshot(t[k], depth + 1, seen)) end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  local wg, env = newWorld({ nowHour = 12, sinceRain = 30, specs = SPECS_D })
  local before = snapshot(env)
  for d = 0, 6 do
    read(wg, "getForecastDayRain", d); read(wg, "getForecastDayTemperature", d); read(wg, "getForecastDayHumidity", d)
  end
  T.eq("E1 fence: the day reads write nothing into the engine state", snapshot(env), before)
  for _, name in ipairs({ "getForecastDayRain", "getForecastDayTemperature", "getForecastDayHumidity" }) do
    T.eq("E2 surface: " .. name .. " is published", type(wg[name]), "function")
  end
  local status = wg:consoleCommandStatus()
  T.ok("E3 wgStatus prints the day reads", string.find(status, "forecast day:", 1, true) ~= nil)
  T.ok("E4 wgStatus shows a day-0 rain scale", string.find(status, "d+0=[rain=0.0", 1, true) ~= nil
       or string.find(status, "d+0=[rain=0 ", 1, true) ~= nil)
end

-- Without WeatherForecast visible, the fallback constant gives the same moment.
do
  local saved = WeatherForecast
  WeatherForecast = nil
  local wg = newWorld({ nowHour = 12, sinceRain = 30, specs = SPECS_D })
  near("E5 no WeatherForecast global: the engine's constant is the fallback",
       read(wg, "getForecastDayHumidity", 1), refHumidity(ROW4, TOP_MIN - 480), 1e-9)
  WeatherForecast = saved
end
