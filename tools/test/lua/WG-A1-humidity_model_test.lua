-- WG-A1: humidity from a reference climate by month and game hour, raised after rain
-- by the engine's rain clock. Entered as the game enters it (main.lua's mission hooks) and
-- read as Seasonal Crop Stress reads it (g_currentMission.weatherGuard:getCurrentSky()).
--!load: tools/test/lua/wg_a1_fixture/engine.lua, tools/test/lua/wg_a1_fixture/base_table.lua, tools/test/lua/wg_a1_fixture/reference.lua, src/Logger.lua, src/WeatherGuard.lua, src/weather/DroughtScanner.lua, main.lua

local H = 3600000
local HOURS = { 0, 3, 6, 9, 12, 15, 18, 21 }
local LONG = 1e9

-- The model's table, typed here a second time on purpose.
local DRY = {
  { 68, 70, 73, 61, 49, 45, 55, 62 },
  { 62, 66, 69, 55, 42, 39, 48, 57 },
  { 66, 69, 72, 56, 44, 42, 51, 60 },
  { 69, 73, 74, 57, 46, 44, 53, 63 },
  { 72, 78, 79, 60, 47, 45, 53, 65 },
  { 74, 80, 82, 64, 50, 47, 57, 68 },
  { 74, 78, 81, 64, 48, 46, 56, 65 },
  { 72, 75, 78, 64, 48, 45, 53, 62 },
  { 72, 75, 76, 68, 57, 54, 63, 67 },
  { 72, 73, 75, 71, 59, 58, 68, 72 },
  { 68, 69, 71, 67, 58, 57, 67, 69 },
  { 69, 71, 72, 66, 53, 50, 62, 67 },
}
local function lift(t) return 0.20 * math.exp(-t / 660) end

local function world(o)
  o = o or {}
  o.clock = o.clock or LONG
  local env, weather = WG_ENGINE.world(o)
  local function at(hour) env.dayTime, env.currentHour = hour * H, math.floor(hour) end
  at(o.hour or 15)
  return env, weather, at
end
local function read(wg) return (WG_ENGINE.read(wg)) end

-- ── every month at every table hour, through the read ────
do
  local env, weather, at = world({ period = 1 })
  local wg = WG_ENGINE.load()
  for p = 1, 12 do
    env.currentPeriod, env.currentVisualPeriod = p, p
    for i, hour in ipairs(HOURS) do
      at(hour)
      T.near("period " .. p .. " at " .. hour .. " h, long dry", read(wg), DRY[p][i] / 100, 1e-6)
    end
  end
  env.currentPeriod, env.currentVisualPeriod = 2, 2
  at(7.5)
  T.near("April 07:30: half way from 06 to 09", read(wg), (69 + 55) / 2 / 100, 1e-6)
  at(1)
  T.near("April 01:00: a third of the way from 00 to 03", read(wg), (62 + (66 - 62) / 3) / 100, 1e-6)
  at(22.5)
  T.near("April 22:30: half way from 21 back to April's 00:00", read(wg), (57 + 62) / 2 / 100, 1e-6)
  at(23.999)
  T.near("just before midnight: April's 00:00", read(wg), 0.62, 1e-4)
  at(24)
  T.near("a day time of exactly 24 h reads 00:00", read(wg), 0.62, 1e-6)
  at(25)
  T.near("a day time past midnight wraps to 01:00", read(wg), (62 + (66 - 62) / 3) / 100, 1e-6)
  local _, defaulted, sky = WG_ENGINE.read(wg)
  T.eq("a model value is not flagged", defaulted, false)
  T.isNil("no dew point field is published", sky.dewPoint)
end

-- Dry air: in every month the night and dawn hours are the wetter ones and 15:00 the driest.
do
  local env, weather, at = world({ period = 1 })
  local wg = WG_ENGINE.load()
  local ok = true
  for p = 1, 12 do
    env.currentPeriod, env.currentVisualPeriod = p, p
    at(15)
    local afternoon = read(wg)
    for hour = 0, 23 do
      at(hour)
      if read(wg) < afternoon - 1e-9 then ok = false end
    end
    at(4)
    if read(wg) <= afternoon then ok = false end
  end
  T.ok("no hour is drier than 15:00, and 04:00 is wetter", ok)
end

-- ── rain, snow, hail and the time after rain ─────────────
do
  local env, weather, at = world({ period = 5 })
  local wg = WG_ENGINE.load()
  weather.live.rain = 0.1
  T.near("light rain: 0.90", read(wg), 0.90, 1e-9)
  weather.live.rain, weather.live.snow = 0, 1
  local h, defaulted = WG_ENGINE.read(wg)
  T.near("snow hour: 0.90", h, 0.90, 1e-9)
  T.eq("snow hour: not defaulted", defaulted, false)
  weather.live.snow = 0.03
  T.near("a snow scale the engine does not call snowing: the dry value", read(wg), 0.45, 1e-6)
  weather.live.snow, weather.live.hail = 0, 1
  T.near("a hail hour: 0.90", read(wg), 0.90, 1e-9)
  weather.live.hail = 0.03
  T.near("a hail scale the engine does not call hailing: the dry value", read(wg), 0.45, 1e-6)
  weather.live.hail, weather.live.clock = 0, 0
  T.near("the clock at 0 (just after rain or hail): 20 points up", read(wg), 0.65, 1e-6)
  weather.live.clock = 60
  T.near("one hour after rain", read(wg), 0.45 + lift(60), 1e-6)
  weather.live.clock = 600
  T.near("ten hours after rain", read(wg), 0.45 + lift(600), 1e-6)
  at(6)
  weather.live.clock = 0
  T.near("dawn just after rain: the cap 0.98", read(wg), 0.98, 1e-9)
  env.currentPeriod, env.currentVisualPeriod = 6, 6
  T.near("August dawn just after rain: held at 0.98", read(wg), 0.98, 1e-9)
  -- without the engine's two tests, their own threshold on the scales
  weather.getIsRaining, weather.getIsSnowing, weather.getIsHailing = nil, nil, nil
  weather.live.clock, weather.live.snow = LONG, 0.06
  T.near("no getIsSnowing: the scale above 0.05 is wet", read(wg), 0.90, 1e-9)
  weather.live.snow = 0.05
  T.near("no getIsSnowing: 0.05 is not", read(wg), 0.82, 1e-6)
  weather.live.snow, weather.live.rain = 0, 0.06
  T.near("no getIsRaining: the scale above 0.05 is wet", read(wg), 0.90, 1e-9)
  weather.live.rain, weather.live.hail = 0, 0.06
  T.near("no getIsHailing: the scale above 0.05 is wet", read(wg), 0.90, 1e-9)
end

-- ── no temperature, no weather table ─────────────────────
-- Climate Dynamics writes the live window every frame, squeezes the variations' temperatures into it
-- and changes the weights for a moment. None of that may move the value.
do
  local env, weather, at = world({ period = 5 })
  local wg = WG_ENGINE.load()
  local before = read(wg)
  weather.live.window, weather.live.T = { -16, -6 }, -6
  T.near("a written window and temperature: the same", read(wg), before, 1e-12)
  weather.live.window, weather.live.T = { 13, 13 }, 13
  T.near("a window with no range: the same", read(wg), before, 1e-12)
  weather.live.window, weather.live.T = { 0 / 0, 29 }, 0 / 0
  local h, defaulted = WG_ENGINE.read(wg)
  T.near("an unreadable temperature: the same", h, before, 1e-12)
  T.eq("an unreadable temperature does not default it", defaulted, false)
  weather.weatherObjects, weather.getCurrentMinMaxTemperatures, weather.temperatureUpdater = nil, nil, nil
  T.near("no weather table and no temperatures at all: the same", read(wg), before, 1e-12)
  WG_ENGINE.frame()
  T.near("after a frame: the same", read(wg), before, 1e-12)
end

-- ── which month ──────────────────────────────────────────
do
  world({ period = 11, visualPeriod = 5, locked = true })
  local wg = WG_ENGINE.load()
  T.near("locked July visuals in January: July", read(wg), 0.45, 1e-6)
end
do
  local env = world({ period = 2 })
  env.daylight = { latitude = -30 }
  local wg = WG_ENGINE.load()
  T.near("southern map: period 2 (October there) reads row 2", read(wg), 0.39, 1e-6)
end
do
  local env = world({ period = 11 })
  env.currentVisualPeriod = nil
  local wg = WG_ENGINE.load()
  T.near("no visual period: the calendar period", read(wg), 0.57, 1e-6)
end

-- ── before the load ──────────────────────────────────────
do
  world({ period = 5, hour = 6 })
  local wg = WeatherGuard.new()   -- Crop Stress's load hook can run before WeatherGuard's
  local h, defaulted = WG_ENGINE.read(wg)
  T.near("before the load: July 06:00", h, 0.79, 1e-6)
  T.eq("before the load: not defaulted", defaulted, false)
end

-- ── the unreadable inputs keep the ruled floor ───────────
do
  local function floored(label, change)
    local env, weather = world({ period = 5 })
    local wg = WG_ENGINE.load()
    change(env, weather)
    local h, defaulted = WG_ENGINE.read(wg)
    T.near(label .. ": 0.5", h, 0.5, 1e-9)
    T.eq(label .. ": flagged", defaulted, true)
  end
  floored("no period", function(env) env.currentPeriod, env.currentVisualPeriod = nil, nil end)
  floored("a period that is not one", function(env) env.currentVisualPeriod = 13 end)
  floored("no day time", function(env) env.dayTime = nil end)
  floored("NaN day time", function(env) env.dayTime = 0 / 0 end)
  floored("no rain clock", function(_, w) w.getTimeSinceLastRain = nil end)
  floored("NaN rain clock", function(_, w) w.live.clock = 0 / 0 end)
end

-- ── the constants are the reference with the base maps' rain taken out ──
-- The test's own sum over the base table: share of rain, snow and hail hours (w) and the mean
-- after-rain term of the other hours (F), then DRY = (N - w x 90 - (1 - w) x 20 x F) / (1 - w).
local function seasonMix(objects)
  local total, slots = 0, {}
  for _, o in ipairs(objects) do total = total + o[2] end
  for _, o in ipairs(objects) do
    local vw = 0
    for _, v in ipairs(o[3]) do vw = vw + v[1] end
    for _, v in ipairs(o[3]) do
      local wet = v[6] > 0.05 or v[7] > 0.05 or v[8] > 0.05
      slots[#slots + 1] = { p = o[2] / total * v[1] / vw, a = v[2], b = v[3], wet = wet }
    end
  end
  local q, m = 0, 0
  for _, s in ipairs(slots) do
    local n, e = 0, 0
    for d = s.a, s.b do n = n + 1; e = e + math.exp(-d * 60 / 660) end
    if s.wet then q = q + s.p else m = m + s.p * e / n end
  end
  local carried = q / (1 - m)
  local all, wetTime, term = 0, 0, 0
  for _, s in ipairs(slots) do
    local num, den, n = 0, 0, 0
    for d = s.a, s.b do
      for j = 0, d - 1 do num = num + math.exp(-(j + 0.5) * 60 / 660) end
      den = den + d; n = n + 1
    end
    local hours = s.p * den / n
    all = all + hours
    if s.wet then wetTime = wetTime + hours
    else term = term + hours * carried * num / den end
  end
  return wetTime / all, term / (all - wetTime)
end
do
  local worst = 0
  for p = 1, 12 do
    local w, F = seasonMix(WG_A1_BASE[math.floor((p - 1) / 3) + 1])
    for i = 1, 8 do
      local want = (WG_A1_REFERENCE[p][i] - w * 90 - (1 - w) * 20 * F) / (1 - w)
      worst = math.max(worst, math.abs(WeatherGuard.HUMIDITY_DRY[p][i] - want))
    end
  end
  T.ok("every constant is within half a point of the reference less the base rain", worst <= 0.51, worst)
end

-- ── the weather the game draws, with and without Climate Dynamics ──
-- Slots drawn from the base table as the engine draws them; the mod reads each of the seven hours and
-- the month's mean is compared with a measured climate. Climate Dynamics changes two things: the
-- temperatures (which this mod does not read, tested above) and, through multi-day spells, the share of
-- rain, snow and hail in the draw. The spell numbers and the weight rule below are its own
-- (Climate Dynamics, WeatherGuard #11).
do
  local seed = 12345
  local function random() seed = (seed * 16807) % 2147483647; return seed / 2147483647 end
  local function between(a, b) return a + math.floor(random() * (b - a + 1)) end
  local function pick(list, weight)
    local total = 0
    for i, x in ipairs(list) do total = total + weight(x, i) end
    local r = random() * total
    for i, x in ipairs(list) do
      r = r - weight(x, i)
      if r <= 0 then return x end
    end
    return list[#list]
  end
  local TYPES_WET = { RAIN = true, SNOW = true, HAIL = true, TWISTER = true }
  local function tilted(objects, want)
    local wet, total = 0, 0
    for _, o in ipairs(objects) do
      total = total + o[2]
      if TYPES_WET[o[1]] then wet = wet + o[2] end
    end
    local cur, out = wet / total, {}
    for i, o in ipairs(objects) do
      local scale = TYPES_WET[o[1]] and want / cur or (1 - want) / (1 - cur)
      out[i] = math.max(1, math.floor(o[2] * scale + 0.5))
    end
    return out
  end
  -- spell: wet share, shortest, longest (days); the next spell's weights
  local SPELLS = { engine = { wet = { 0.70, 2, 6 }, dry = { 0.15, 3, 8 }, mixed = { 0.40, 1, 4 } },
                   maritime = { wet = { 0.70, 2, 7 }, dry = { 0.18, 2, 6 }, mixed = { 0.45, 1, 4 } } }
  local NEXT = { wet = { 25, 25, 50 }, dry = { 20, 30, 50 }, mixed = { 30, 40, 30 } }  -- to wet, dry, mixed
  local NAMES = { "wet", "dry", "mixed" }
  -- by season 1..4, then by regime: { weight factor, length factor } for wet, dry, mixed
  local SEASON = { { { 1.2, .8, 1.3 }, { .8, .7, 1 } }, { { .7, 1.4, 1 }, { .6, 1.4, 1 } },
                   { { 1.4, .7, 1 }, { 1.3, .9, 1 } }, { { 1, 1, .8 }, { 1.2, 1.3, .8 } } }
  local REGIME = { { { .7, 1.4, 1 }, { .7, 1.3, 1 } }, { { 1.1, .8, 1 }, { 1.1, .9, 1 } },   -- hot, cool
                   { { 1.5, .6, .9 }, { 1.4, .7, 1 } }, { { .5, 1.5, 1 }, { .6, 1.4, 1 } },  -- wet, dry
                   { { 1, 1, 1.2 }, { 1, 1, 1.2 } } }                                       -- mixed
  -- how often each regime is rolled, by season (the shipped profiles)
  local ROLL = {
    engine     = { { 20, 18, 15, 22, 25 }, { 20, 18, 15, 22, 25 }, { 20, 18, 15, 22, 25 }, { 20, 18, 15, 22, 25 } },
    continental = { { 15, 22, 20, 18, 25 }, { 26, 14, 15, 24, 21 }, { 16, 20, 18, 22, 24 }, { 10, 30, 18, 20, 22 } },
    maritime   = { { 12, 22, 22, 16, 28 }, { 20, 18, 20, 18, 24 }, { 10, 20, 30, 12, 28 }, { 8, 26, 26, 14, 26 } },
  }

  local env, weather, at = world({ period = 1 })
  local wg = WG_ENGINE.load()
  local want = { [3] = 2, [6] = 3, [9] = 4, [12] = 5, [15] = 6, [18] = 7, [21] = 8 }
  local function run(label, reference, spells, roll, days, limit, worstLimit)
    local total, cells, worst, worstAt = 0, 0, 0, ""
    for p = 1, 12 do
      env.currentPeriod, env.currentVisualPeriod = p, p
      local season = math.floor((p - 1) / 3) + 1
      local objects = WG_A1_BASE[season]
      local left, v, clock, spell, spellDays, regime = 0, nil, 3000, "mixed", 2, 5
      local sum, count = {}, {}
      for h = 0, 24 * days - 1 do
        if spells and h % 24 == 0 then
          if h % (24 * 30) == 0 then
            regime = pick({ 1, 2, 3, 4, 5 }, function(_, i) return roll[season][i] end)
          end
          spellDays = spellDays - 1
          if spellDays <= 0 then
            local from = NEXT[spell]
            spell = pick(NAMES, function(_, i) return from[i] * SEASON[season][1][i] * REGIME[regime][1][i] end)
            local at = spell == "wet" and 1 or (spell == "dry" and 2 or 3)
            local lo, hi = spells[spell][2], spells[spell][3]
            for _, factor in ipairs({ SEASON[season][2][at], REGIME[regime][2][at] }) do
              lo = math.max(1, math.floor(lo * factor + 0.5))
              hi = math.max(lo, math.floor(hi * factor + 0.5))
            end
            spellDays = between(lo, hi)
          end
        end
        if left <= 0 then
          local weights = spells and tilted(objects, spells[spell][1]) or nil
          local o = pick(objects, function(x, i) return weights and weights[i] or x[2] end)
          v = pick(o[3], function(x) return x[1] end)
          left = between(v[2], v[3])
        end
        left = left - 1
        local falling = v[6] > 0.05 or v[7] > 0.05 or v[8] > 0.05
        clock = falling and 0 or clock + 60
        local hod = h % 24
        if want[hod] then
          at(hod)
          weather.live.rain, weather.live.snow, weather.live.hail, weather.live.clock = v[6], v[7], v[8], clock
          sum[hod] = (sum[hod] or 0) + read(wg)
          count[hod] = (count[hod] or 0) + 1
        end
      end
      for hod, i in pairs(want) do
        local off = sum[hod] / count[hod] * 100 - reference[p][i]
        total, cells = total + math.abs(off), cells + 1
        if math.abs(off) > worst then worst, worstAt = math.abs(off), "period " .. p .. " at " .. hod .. " h" end
      end
    end
    T.ok(label .. ": mean difference " .. limit .. " points or less", total / cells <= limit, total / cells)
    T.ok(label .. ": no month and hour more than " .. worstLimit .. " points off", worst <= worstLimit, worst .. " " .. worstAt)
  end
  run("base weather", WG_A1_REFERENCE, nil, nil, 1200, 1, 3)
  run("Climate Dynamics, engine preset", WG_A1_REFERENCE, SPELLS.engine, ROLL.engine, 600, 5, 9)
  run("Climate Dynamics, continental, against Minneapolis", WG_A1_MINNEAPOLIS, SPELLS.engine, ROLL.continental, 600, 5, 13)
  run("Climate Dynamics, maritime, against Poznan", WG_A1_POZNAN, SPELLS.maritime, ROLL.maritime, 600, 5, 14)
end

-- ── the forecast: the day's own slots and period ─────────
do
  local function item(day, start, hours, objectIndex)
    return { startDay = day, startDayTime = start * H, duration = hours * H, season = 2,
             objectIndex = objectIndex, variationIndex = 1 }
  end
  local t = {}
  for s = 1, 4 do
    t[s] = { { "SUN", 19, { { 1, 4, 8, 19, 29, 0, 0, 0 } } }, { "RAIN", 1, { { 1, 4, 8, 10, 15, 1, 0, 0 } } },
             { "SNOW", 1, { { 1, 4, 8, -5, 0, 0, 1, 0 } } }, { "HAIL", 1, { { 1, 1, 3, 9, 15, 0, 0, 1 } } } }
  end
  -- One day (101) filled with the given slots; the day is period 5 at one day per month.
  local function day1(slots, o)
    local items = {}
    for _, s in ipairs(slots) do items[#items + 1] = item(101, s[1], s[2], s[3]) end
    o = o or {}
    o.table, o.items, o.period, o.dpp, o.day = t, items, 4, 1, 100
    local env, weather = world(o)
    return WG_ENGINE.load(), env, weather
  end
  T.near("a dry day: July's 15:00", day1({ { 0, 24, 1 } }):getForecastHumidity(1), 0.45, 1e-6)
  T.near("dry only until 09:00, rain after: July 09:00", day1({ { 0, 9, 1 }, { 9, 15, 2 } }):getForecastHumidity(1), 0.60, 1e-6)
  T.near("dry 07:30 to 10:30: its own driest end", day1({ { 0, 7.5, 2 }, { 7.5, 3, 1 }, { 10.5, 13.5, 2 } }):getForecastHumidity(1),
         (60 + (47 - 60) * 0.5) / 100, 1e-6)
  T.near("dry 12:00 to 20:00: the table hour inside", day1({ { 0, 12, 2 }, { 12, 8, 1 }, { 20, 4, 2 } }):getForecastHumidity(1), 0.45, 1e-6)
  T.near("night only, 00 to 03: its drier end, 00:00", day1({ { 0, 3, 1 }, { 3, 21, 2 } }):getForecastHumidity(1), 0.72, 1e-6)
  T.near("evening only, 18 to 24: its driest end, 18:00", day1({ { 0, 18, 2 }, { 18, 6, 1 } }):getForecastHumidity(1), 0.53, 1e-6)
  T.near("two dry slots: the drier", day1({ { 0, 6, 1 }, { 6, 18, 1 } }):getForecastHumidity(1), 0.45, 1e-6)
  T.near("a day of rain only: 0.90", day1({ { 0, 24, 2 } }):getForecastHumidity(1), 0.90, 1e-9)
  T.near("a day of snow only: 0.90", day1({ { 0, 24, 3 } }):getForecastHumidity(1), 0.90, 1e-9)
  T.near("a day of hail only: 0.90", day1({ { 0, 24, 4 } }):getForecastHumidity(1), 0.90, 1e-9)
  do
    -- Dawn just after rain reads above the wet value; the day's rain hours are the lower ones.
    local wg, _, weather = day1({ { 0, 5, 2 }, { 5, 2, 1 }, { 7, 17, 2 } }, { clock = 0 })
    T.near("rain with a short dry dawn: the day's minimum is the rain's 0.90", wg:getForecastHumidity(1), 0.90, 1e-9)
    wg = day1({ { 0, 5, 1 }, { 5, 19, 2 } }, { clock = LONG })
    T.near("a dry night drier than rain stays", wg:getForecastHumidity(1), 0.72, 1e-6)
    wg = day1({ { 0, 5, 1 }, { 5, 2, 1 }, { 7, 17, 1 } }, { clock = 0 })
    T.near("no wet slot: the lift is not bound by the wet value", wg:getForecastHumidity(1), 0.45 + 0.20, 1e-6)
  end
  T.isNil("filled to 07:00 only: no daily minimum", day1({ { 0, 7, 1 } }):getForecastHumidity(1))
  T.ok("filled to 15:00: a value", day1({ { 0, 15, 1 } }):getForecastHumidity(1) ~= nil)

  local wg, env, weather = day1({ { 0, 24, 1 } })
  weather.live.clock = 300
  T.near("the forecast rides today's rain clock", wg:getForecastHumidity(1), 0.45 + lift(300), 1e-6)
  weather.live.clock = LONG
  env.visualPeriodLocked, env.currentVisualPeriod = true, 2
  T.near("locked visuals: the locked month for every day", wg:getForecastHumidity(1), 0.39, 1e-6)
  env.visualPeriodLocked = false
  T.isNil("a day no slot covers: nil", wg:getForecastHumidity(4))
  T.isNil("negative day: nil", wg:getForecastHumidity(-1))
  weather.getTimeSinceLastRain = nil
  T.isNil("no rain clock: nil", wg:getForecastHumidity(1))
end
do
  -- A slot that started yesterday and runs through tomorrow counts for it.
  world({ period = 4, day = 100, table = { { { "SUN", 1, { { 1, 4, 8, 10, 20, 0, 0, 0 } } } } },
    items = { { startDay = 100, startDayTime = 20 * H, duration = 30 * H, season = 1, objectIndex = 1, variationIndex = 1 },
              { startDay = 102, startDayTime = 2 * H, duration = 20 * H, season = 1, objectIndex = 1, variationIndex = 1 } } })
  local wg = WG_ENGINE.load()
  T.near("over midnight: day 1 is covered by yesterday's slot", wg:getForecastHumidity(1), 0.45, 1e-6)
end
do
  -- A fraction of a day is the whole day before it: 1.9 is tomorrow, not the day after.
  local function slot(day, objectIndex)
    return { startDay = day, startDayTime = 0, duration = 24 * H, season = 1, objectIndex = objectIndex, variationIndex = 1 }
  end
  world({ period = 4, dpp = 1, day = 100, items = { slot(101, 1), slot(102, 2) },
    table = { { { "SUN", 1, { { 1, 4, 8, 10, 20, 0, 0, 0 } } }, { "RAIN", 1, { { 1, 4, 8, 10, 20, 1, 0, 0 } } } } } })
  local wg = WG_ENGINE.load()
  T.near("1.9 days ahead is tomorrow", wg:getForecastHumidity(1.9), 0.45, 1e-6)
end
do
  world({})
  local wg = WG_ENGINE.load()
  T.isNil("no forecast items: nil", wg:getForecastHumidity(1))
end

-- wgStatus shows the level in use.
do
  world({ period = 2, hour = 6 })
  local wg = WG_ENGINE.load()
  local text = wg:consoleCommandStatus()
  T.ok("wgStatus prints the dry level, month and hour",
    string.find(text, "humidity dry level=69.0% for period 2 at hour 6.00", 1, true) ~= nil, text)
end
