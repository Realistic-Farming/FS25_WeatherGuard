-- =========================================================
-- FS25_WeatherGuard - core class (the shared sky)
-- =========================================================
-- Author: TisonK
-- =========================================================
-- The 6th core service. Six mods in the suite each read the sky privately and
-- disagree with each other; WeatherGuard hands them ONE weather truth to read.
--
-- THE ONE LAW (the fence, mirrored from Time Guard's money fence):
--   WeatherGuard publishes TRUTH, never CONSEQUENCE.
--   It reads and republishes the sky. It NEVER writes a consumer's state and
--   NEVER applies an effect. Every consumer keeps its own leach, premium,
--   price and stress logic. Time Guard never calls addMoney; this class never
--   touches a field, a crop, a price or a wallet.
--
-- Every engine read below is certified against shipping source, not inferred.
-- The base Weather / WeatherForecast / Environment classes are WITHHELD from
-- the SDK dump, the Community LUADOC and FS25-lua-scripting, so the certifying
-- sources are the two mods that read them in shipping code:
--   RW  = Arrow-kb/FS25_RealisticWeather, cloned at ../RealisticWeather-reference.
--         It REIMPLEMENTS and overwrites the withheld classes, so anything it
--         USES but never DEFINES across its 42 source files is base game.
--   WFH = FS25_WeatherForecastHUD, which declares NO dependencies at all and so
--         runs against base-game methods with no RealisticWeather in the picture.
--
-- DELIVERY DISCIPLINE (two Time Guard scars):
--   1. Publish the REAL surface. Nothing is advertised here that is not built
--      and certified.
--   2. NO SILENT DEFAULT on a load-bearing value. An unreadable field returns
--      nil and warns once; it never quietly reads as "dry" or "calm". The one
--      ruled exception is humidity's 0.5 floor, which is flagged in the return
--      as humidityDefaulted.
-- =========================================================

-- DroughtScanner is sourced by main.lua with (WeatherGuardModDirectory or g_currentModDirectory), like every other
-- module in this mod. It used to be pulled in from here with a BARE RELATIVE PATH,
-- `source("src/weather/DroughtScanner.lua")`, which the engine cannot resolve: that is
-- the `Can't load resource` line this mod has been printing on every load. The
-- `source = source or function() end` guard above it was a test accommodation that had
-- leaked into shipping code, and it is what stopped the offline suite noticing.

WeatherGuard = WeatherGuard or {}
local WeatherGuard_mt = Class(WeatherGuard)

local DAY_MS = 24 * 60 * 60 * 1000   -- 86,400,000 ms (RW Weather.lua:122 uses the literal)

WeatherGuard.SAVE_FILE   = "RealisticFarming_WeatherGuard.xml"   -- own-file fallback
WeatherGuard.MODULE_ID   = "FS25_WeatherGuard"                    -- id in StateLedger/NetworkSync/SettingsHub
WeatherGuard.ACTION_MODE = "WeatherGuard_SetMode"                 -- NetworkSync server-authoritative action

-- The weather-mode dial (RULED 2026-07-24). ONE setting, not two: picking a
-- climate means the real sky LEADS and the grounded climate fills only the gaps
-- (short months, past the forecast, no RealisticWeather). There is deliberately
-- NO "grounded only" position, because it would make the visible weather lie.
-- The climate model (a later feature) reads its bias from this same dial.
WeatherGuard.MODE_REAL    = 1   -- real weather only; opt out of the grounded climate
WeatherGuard.MODE_ARID    = 2
WeatherGuard.MODE_NORMAL  = 3   -- default
WeatherGuard.MODE_WET     = 4
WeatherGuard.MODE_MIN     = 1
WeatherGuard.MODE_MAX     = 4
WeatherGuard.MODE_DEFAULT = WeatherGuard.MODE_NORMAL

-- Climate bias tables (WG-2 Grounded Climate)
-- PROB is per-season rain-day fraction [spring, summer, autumn, winter]
-- INTENSITY is the filled-day rain scale (fixed across seasons)
-- ARID = 2, NORMAL = 3, WET = 4 — maps 1:1 to the weather-mode dial
WeatherGuard.CLIMATE = {
    [WeatherGuard.MODE_ARID] = {
        PROB      = { 0.20, 0.10, 0.18, 0.16 },
        INTENSITY = 0.40,
    },
    [WeatherGuard.MODE_NORMAL] = {
        PROB      = { 0.40, 0.20, 0.38, 0.32 },
        INTENSITY = 0.55,
    },
    [WeatherGuard.MODE_WET] = {
        PROB      = { 0.65, 0.35, 0.62, 0.55 },
        INTENSITY = 0.80,
    },
}

-- Season mean temperature (season-only, not bias-varying):
-- spring 12, summer 22, autumn 10, winter 2 (degrees C)
WeatherGuard.SEASON_TEMP = { 12, 22, 10, 2 }

-- Humidity closed form (WG-12). The engine produces no humidity anywhere
-- (certified by absence at two roots), so this mod owns the model.
-- TAU is the drying clock constant in minutes; WET is the saturated value
-- while precipitating; FLOOR is the ruled 0.5 default. BASELINE is the
-- per-season dry-end vapour-pressure fraction [spring, summer, autumn,
-- winter]. These are the SHIP numbers, not placeholders; they later ride the
-- difficulty spine (AWAITING THE SPINE, dial route named in the SDS).
WeatherGuard.HUMIDITY_TAU       = 480
WeatherGuard.HUMIDITY_WET       = 0.98
WeatherGuard.HUMIDITY_FLOOR     = 0.5
WeatherGuard.HUMIDITY_BASELINE  = { 0.70, 0.55, 0.75, 0.80 }

-- esat(T): saturation vapour pressure, the exponential Magnus form that is the
-- closed form's core (SDS v1.3 5b, verbatim).
local function esat(T)
    return 6.1078 * math.exp(17.27 * T / (237.3 + T))
end

-- The closed-form dry/wet blend, shared by the "one moment" forecast humidity and
-- the day read. Only the inputs differ between them (which day's rain clock, which
-- season); the model itself is this one function, so a later humidity model changes
-- it in one place.
--   baseline     season dry-end fraction
--   tMean        the day's mean temperature (the blend's endpoints)
--   tDenominator the temperature the vapour pressure is read against
--   minutes      minutes since rain at that moment
local function blendedHumidity(baseline, tMean, tDenominator, minutes)
    local esatMean = esat(tMean)
    local eWet     = WeatherGuard.HUMIDITY_WET * esatMean
    local eDry     = baseline * esatMean
    local e        = eDry + (eWet - eDry) * math.exp(-minutes / WeatherGuard.HUMIDITY_TAU)
    local humidity = e / esat(tDenominator)
    if humidity < 0 then humidity = 0 end
    if humidity > 1 then humidity = 1 end
    return humidity
end

-- A finite number (not nil, NaN or an infinity sentinel). WeatherForecast:getDailyForecast
-- returns +/- math.huge for a day the forecast does not cover.
local function isFinite(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- The time of day of the day's warmest hour, as a fraction of the day. It is the
-- engine's own WeatherForecast.CURVE_TOP_TIME (the time getDailyForecast reads the
-- day's high at: 0.64788735773, about 15:33). The literal is the fallback if the class
-- is not visible.
local FALLBACK_CURVE_TOP_TIME = 0.64788735773

-- The native forecast horizon, confirmed twice from opposite directions:
--   source      - RW's fill loop is `lastItem.startDay < currentMonotonicDay + 9`
--                 (RealisticWeather Weather.lua:344)
--   measurement - 9.29 to 9.71 days across four savegames carrying 26-36 mods
--                 and NO RealisticWeather (environment.xml <weather><forecast>)
-- RealisticWeather does NOT deepen the horizon; this is what the base game fills.
-- Used only as the fallback when the live array cannot be measured.
WeatherGuard.NATIVE_FORECAST_HORIZON_DAYS = 9

-- The isRaining threshold, matching SoilConstants.RAIN.MIN_RAIN_THRESHOLD (0.1).
WeatherGuard.MIN_RAIN_THRESHOLD = 0.1

function WeatherGuard.new()
    local self = setmetatable({}, WeatherGuard_mt)

    self.weatherMode   = WeatherGuard.MODE_DEFAULT
    self.modeRestored  = false   -- true once a persisted mode has been applied

    -- Core-service state.
    self.bedrockBound  = false
    self.ledgerRestored = false

    return self
end

-- =========================================================
-- Engine handles (every read goes through these; nil-safe)
-- =========================================================

function WeatherGuard:_env()
    return g_currentMission ~= nil and g_currentMission.environment or nil
end

function WeatherGuard:_weather()
    local env = self:_env()
    return env ~= nil and env.weather or nil
end

-- Call obj:method(...) only if it really exists, and never let an engine read
-- throw into a consumer's frame. Returns nil on absence or on error.
local function tryCall(obj, methodName, ...)
    if type(obj) ~= "table" and type(obj) ~= "userdata" then
        return nil
    end
    local fn = obj[methodName]
    if type(fn) ~= "function" then
        return nil
    end
    local ok, a, b = pcall(fn, obj, ...)
    if not ok then
        return nil
    end
    return a, b
end

-- =========================================================
-- Lifecycle
-- =========================================================

function WeatherGuard:onMissionLoaded()
    self:_bindBedrock()

    -- Own-file fallback: only when StateLedger is absent (else it delivers the
    -- mode through the registered deserialize callback).
    if self:_getLedger() == nil then
        self:_loadOwnFile()
    end

    local sky = self:getCurrentSky()
    WGLogger.info("Weather Guard active: mode=%d (%s), forecast horizon=%s day(s), RealisticWeather=%s",
        self.weatherMode, self:getWeatherModeName(),
        tostring(self:getForecastHorizonDays() or "unmeasured"),
        tostring(self:isRealisticWeatherActive()))
    if sky == nil then
        WGLogger.warning("No environment at load; the sky getters stay neutral until one exists")
    end
end

function WeatherGuard:update(dt)
    -- Nothing is polled: every getter reads the engine live at call time. update
    -- only retries a deferred bedrock bind (a core service may finish loading
    -- after us).
    if not self.bedrockBound then
        self:_bindBedrock()
    end
end

function WeatherGuard:onMissionDelete()
    self.bedrockBound   = false
    self.ledgerRestored = false
end

function WeatherGuard:save()
    -- StateLedger, when present, persists the mode through its own save. Only
    -- write the own-file fallback when StateLedger is absent.
    if self:_getLedger() ~= nil then
        return
    end
    if g_currentMission == nil or not g_currentMission:getIsServer() then
        return
    end
    self:_saveOwnFile()
end

-- =========================================================
-- PUBLISHED READ-CONTRACT
-- =========================================================

--- The sky right now.
---@return table|nil { rainScale, isRaining, cloudCoverage, temperature, humidity,
---                    weatherType, weatherTypeId, humidityDefaulted }
--- nil when there is no environment at all. Individual fields are nil when the
--- engine cannot be read for them (never a quiet zero).
function WeatherGuard:getCurrentSky()
    local env     = self:_env()
    local weather = self:_weather()
    if env == nil or weather == nil then
        return nil
    end

    -- rainScale: certified. RW calls weather:getRainFallScale() in six places
    -- and defines it nowhere (Weather.lua:46,92,110,123,165 + AmbientSoundSystem:8).
    -- Already RealisticWeather-shaped when RW is present, because RW reimplements
    -- the class this method lives on.
    local rainScale = tryCall(weather, "getRainFallScale")
    if rainScale == nil then
        WGLogger.warnOnce("rainScale", "getCurrentSky: weather:getRainFallScale() unreadable; rainScale reports nil")
    end

    -- isRaining: certified (RW Weather.lua:52,110). Derived from rainScale only
    -- if the method itself is missing, and only then.
    local isRaining = tryCall(weather, "getIsRaining")
    if isRaining == nil and type(rainScale) == "number" then
        isRaining = rainScale > 0
    end

    local humidity, humidityDefaulted = self:_humidity()

    local weatherType, weatherTypeId = self:_currentWeatherType()

    return {
        rainScale        = rainScale,
        isRaining        = isRaining,
        cloudCoverage    = self:_cloudCoverage(),
        temperature      = self:_currentTemperature(),
        humidity         = humidity,
        humidityDefaulted = humidityDefaulted,
        weatherType      = weatherType,    -- lowercase category name, e.g. "rain"
        weatherTypeId    = weatherTypeId,  -- the raw WeatherType enum value
    }
end

--- Forward rain intensity, sampled at the current time of day: ONE MOMENT of day
--- d (14:00 now reads 14:00 on day d). Rain at another hour of that day is not seen.
--- For the whole day use getForecastDayRain.
---@param daysAhead number  0 = now. Fractional days are floored to whole days.
---@return number|nil  rain intensity, or nil past the filled horizon (the honest edge)
function WeatherGuard:getForecastRain(daysAhead)
    local env     = self:_env()
    local weather = self:_weather()
    if env == nil or weather == nil then
        return nil
    end
    daysAhead = tonumber(daysAhead) or 0
    if daysAhead < 0 then
        return nil
    end

    local day     = (env.currentMonotonicDay or 0) + math.floor(daysAhead)
    local dayTime = env.dayTime or 0

    local item = self:_forecastItemAt(day, dayTime)
    if item == nil then
        return nil   -- past the horizon, or a gap in the fill
    end
    return self:_rainScaleOfItem(item)
end

--- Forward temperature: ONE MOMENT, the hourly forecast daysAhead x 24 hours from now.
--- For the day's high and low use getForecastDayTemperature.
---@param daysAhead number  0 = now.
---@return number|nil  temperature, or nil past the filled horizon
function WeatherGuard:getForecastTemperature(daysAhead)
    local weather = self:_weather()
    if weather == nil then
        return nil
    end
    daysAhead = tonumber(daysAhead) or 0
    if daysAhead < 0 then
        return nil
    end

    local horizon = self:getForecastHorizonDays()
    if horizon ~= nil and daysAhead > horizon then
        return nil
    end

    -- certified: RW reads forecast:getHourlyForecast(hour).temperature
    -- (GameInfoDisplay.lua:163-164, 197-199) and defines no WeatherForecast class.
    -- The argument is an offset in hours FROM NOW: RW derives it from
    -- math.floor(minutesLeft / 60), minutes remaining rather than a clock hour.
    local forecast = weather.forecast
    if forecast == nil or type(forecast.getHourlyForecast) ~= "function" then
        WGLogger.warnOnce("hourlyForecast",
            "getForecastTemperature: weather.forecast:getHourlyForecast is absent; forward temperature reports nil")
        return nil
    end

    local ok, hourly = pcall(forecast.getHourlyForecast, forecast, math.floor(daysAhead * 24))
    if not ok or type(hourly) ~= "table" or type(hourly.temperature) ~= "number" then
        return nil
    end
    return hourly.temperature
end

--- Forward humidity, the day's MINIMUM: the drying window.
--- Evaluates the same closed form as the current read, but with the forecast
--- day's OWN temperatures from WeatherForecast:getDailyForecast (endpoints at
--- that day's (high+low)/2, denominator at that day's highTemperature, where
--- humidity is lowest). Returns a BARE NUMBER or NIL, never a sentinel: nil for
--- daysAhead < 0, nil past the measured horizon, nil on an unreadable read.
--- There is no defaulted companion on this getter; nil IS the absent signal.
--- It uses the rain clock of NOW and the CURRENT season for every day; for the
--- day's own rain clock and season use getForecastDayHumidity.
---@param daysAhead number  0 = today.
---@return number|nil  humidity, or nil past the filled horizon (the honest edge)
function WeatherGuard:getForecastHumidity(daysAhead)
    local env     = self:_env()
    local weather = self:_weather()
    if env == nil or weather == nil then
        return nil
    end
    daysAhead = tonumber(daysAhead) or 0
    if daysAhead < 0 then
        return nil
    end

    local horizon = self:getForecastHorizonDays()
    if horizon ~= nil and daysAhead > horizon then
        return nil
    end

    local forecast = weather.forecast
    if forecast == nil or type(forecast.getDailyForecast) ~= "function" then
        return nil
    end

    local ok, daily = pcall(forecast.getDailyForecast, forecast, daysAhead)
    if not ok or type(daily) ~= "table" then
        return nil
    end

    -- An uncovered day returns -math.huge / math.huge sentinels in a
    -- normal-looking table (certified, WeatherForecast.lua:67-131). Never pass
    -- them through unguarded.
    local high = daily.highTemperature
    local low  = daily.lowTemperature
    if type(high) ~= "number" or type(low) ~= "number" then
        return nil
    end
    if high == math.huge or high == -math.huge or low == math.huge or low == -math.huge then
        return nil
    end

    local baseline = WeatherGuard.HUMIDITY_BASELINE[env.currentSeason]
    if baseline == nil then
        return nil
    end

    -- The blend still rides the engine's rain clock (the same closed form); an
    -- unreadable clock is the honest nil, never a silent dry read.
    local minutesSinceRain = tryCall(weather, "getTimeSinceLastRain")
    if type(minutesSinceRain) ~= "number" then
        return nil
    end

    -- Humidity falls as temperature rises, so the day's minimum (the drying
    -- window) sits at the day's high temperature.
    return blendedHumidity(baseline, (high + low) * 0.5, high, minutesSinceRain)
end

-- =========================================================
-- DAY READS (issue 12, option B): the whole of forecast day d, not one moment of it.
-- =========================================================
-- getForecastRain / getForecastTemperature / getForecastHumidity above read ONE
-- moment (the current time of day on day d, and for humidity today's rain clock and
-- season). A reader that needs the DAY (the day's rain, the day's high and low, the
-- day's drying window) uses the three reads below. "Day d" is the calendar day
-- currentMonotonicDay + d, from 00:00 to 24:00. They read the real forecast only:
-- no climate fill, in any weather mode (see getEffectiveRain for who gets the fill).

-- DAY_MS as a float: days-apart times DAY_MS must not run in 32-bit integer arithmetic
-- (the offline test runner's Lua has 32-bit integers; the engine's has doubles only).
local DAY_MS_F = DAY_MS + 0.0

-- Milliseconds of forecast item `it` that fall inside day `day`, as the span
-- [from, to) in ms from the start of that day, or nil when it does not touch it.
-- Pair arithmetic on small numbers (days apart), never an absolute ms scalar.
local function itemSpanInDay(it, day)
    local s = (it.startDay - day) * DAY_MS_F + it.startDayTime
    local e = s + (type(it.duration) == "number" and it.duration or 0)
    local from = math.max(s, 0)
    local to   = math.min(e, DAY_MS)
    if to <= from then
        return nil
    end
    return from, to
end

--- The rain of the whole forecast day d (the real forecast, no climate fill).
--- One reader for the day: "is there rain on day d, how strong, how long". A short
--- shower and a wet day read differently (rainHours), which is what drying needs.
--- A forecast item counts as rain when its rain scale is above MIN_RAIN_THRESHOLD,
--- the same threshold getEffectiveRain uses. Only rain scale counts (as for
--- getForecastRain): snow and hail items are not rain here.
--- Input: daysAhead, a number of days, 0 = today; a fraction floors to a whole day.
--- Output, a table:
---   rainScale    the LARGEST rain scale of the forecast items that overlap day d
---                (the unit of getForecastRain; 0 when no item overlapping the day rains)
---   rainHours    hours of day d that rain items cover (0 to 24)
---   coveredHours hours of day d the forecast array covers (0 to 24). It is 24 for a
---                whole day. It is less for today, because the engine drops a forecast
---                item once the next one has started: the current item stays in the array
---                from its own start, but the hours before it started are not covered. It
---                is also less for the last forecast day. rainHours counts only covered
---                hours, so a consumer that needs a whole day checks coveredHours == 24,
---                or reads at the day change, when today is whole.
--- Returns nil when daysAhead is negative or NaN (a missing or non-numeric argument
--- reads as 0, as in the other getters), the weather or its
--- forecastItems array is unreadable, no forecast item overlaps day d (past the
--- horizon), or the rain scale of an overlapping item is unreadable. Never a fake 0.
---@param daysAhead number  0 = today.
---@return table|nil { rainScale, rainHours, coveredHours }
function WeatherGuard:getForecastDayRain(daysAhead)
    local env     = self:_env()
    local weather = self:_weather()
    if env == nil or weather == nil then
        return nil
    end
    daysAhead = tonumber(daysAhead) or 0
    if daysAhead ~= daysAhead or daysAhead < 0 then
        return nil
    end
    daysAhead = math.floor(daysAhead)

    local items = weather.forecastItems
    if type(items) ~= "table" then
        return nil
    end

    local day         = (env.currentMonotonicDay or 0) + daysAhead
    local peak        = 0
    local rainMs      = 0
    local coveredMs   = 0
    for _, it in ipairs(items) do
        if type(it) == "table" and type(it.startDay) == "number"
            and type(it.startDayTime) == "number" then
            local from, to = itemSpanInDay(it, day)
            if from ~= nil then
                local rain = self:_rainScaleOfItem(it)
                if rain == nil then
                    return nil
                end
                coveredMs = coveredMs + (to - from)
                if rain > peak then
                    peak = rain
                end
                if rain > WeatherGuard.MIN_RAIN_THRESHOLD then
                    rainMs = rainMs + (to - from)
                end
            end
        end
    end
    if coveredMs <= 0 then
        return nil   -- past the horizon, or a gap in the fill
    end

    return {
        rainScale    = peak,
        rainHours    = rainMs / 3600000,
        coveredHours = coveredMs / 3600000,
    }
end

--- The high and low temperature of forecast day d, from the engine's own
--- WeatherForecast:getDailyForecast (the day's temperature curve at its warmest and
--- coldest time, scaled by the engine's own uncertainty factor 1.025^(d-1)).
--- Input: daysAhead, a number of days, 0 = today; a fraction floors to a whole day.
--- Output, a table, in degrees C: { high, low }. A field is nil when the engine does
--- not cover that point of the day (the sentinel values are never passed on): today
--- after the day's coldest time has passed, the low can be nil while the high is read.
--- Returns nil when daysAhead is negative or NaN (a missing argument reads as 0),
--- daysAhead is past the
--- measured horizon, getDailyForecast is absent or fails, or neither value is covered.
---@param daysAhead number  0 = today.
---@return table|nil { high, low }
function WeatherGuard:getForecastDayTemperature(daysAhead)
    local weather = self:_weather()
    if weather == nil then
        return nil
    end
    daysAhead = tonumber(daysAhead) or 0
    if daysAhead ~= daysAhead or daysAhead < 0 then
        return nil
    end
    daysAhead = math.floor(daysAhead)

    local horizon = self:getForecastHorizonDays()
    if horizon ~= nil and daysAhead > horizon then
        return nil
    end

    local forecast = weather.forecast
    if forecast == nil or type(forecast.getDailyForecast) ~= "function" then
        WGLogger.warnOnce("dailyForecast",
            "getForecastDayTemperature: weather.forecast:getDailyForecast is absent; the day's high and low report nil")
        return nil
    end
    local ok, daily = pcall(forecast.getDailyForecast, forecast, daysAhead)
    if not ok or type(daily) ~= "table" then
        return nil
    end

    local high = isFinite(daily.highTemperature) and daily.highTemperature or nil
    local low  = isFinite(daily.lowTemperature)  and daily.lowTemperature  or nil
    if high == nil and low == nil then
        return nil
    end
    return { high = high, low = low }
end

--- Minutes since rain at the day's warmest hour of forecast day d, worked out from
--- the forecast items that come before it, and the season of the forecast item that
--- covers that hour. Rain items (scale above MIN_RAIN_THRESHOLD) set the clock to
--- zero while they last; dry hours add to it; the engine's own clock now is the start.
--- For today, once the warmest hour has passed, the moment read is now.
---@return number|nil minutes, number|nil season, boolean|nil rainingThen
function WeatherGuard:_rainClockAt(daysAhead)
    local env     = self:_env()
    local weather = self:_weather()
    if env == nil or weather == nil then
        return nil
    end
    local items = weather.forecastItems
    if type(items) ~= "table" then
        return nil
    end
    local clockNow = tryCall(weather, "getTimeSinceLastRain")
    if type(clockNow) ~= "number" or clockNow ~= clockNow or clockNow < 0 then
        return nil
    end

    local topFraction = (type(WeatherForecast) == "table"
        and type(WeatherForecast.CURVE_TOP_TIME) == "number")
        and WeatherForecast.CURVE_TOP_TIME or FALLBACK_CURVE_TOP_TIME
    local nowTime = env.dayTime or 0
    local today   = env.currentMonotonicDay or 0

    -- ms from now to the target moment; today after the warmest hour reads now.
    local target = daysAhead * DAY_MS_F + topFraction * DAY_MS_F - nowTime
    if target < 0 then
        target = 0
    end

    local lastRainEnd = -clockNow * 60000   -- ms from now; <= 0
    local covering    = nil
    for _, it in ipairs(items) do
        if type(it) == "table" and type(it.startDay) == "number"
            and type(it.startDayTime) == "number" then
            local s = (it.startDay - today) * DAY_MS_F + it.startDayTime - nowTime
            local e = s + (type(it.duration) == "number" and it.duration or 0)
            if s > target then
                break   -- ascending: nothing later starts before the target
            end
            if e > 0 then
                local rain = self:_rainScaleOfItem(it)
                if rain == nil then
                    return nil
                end
                if rain > WeatherGuard.MIN_RAIN_THRESHOLD then
                    lastRainEnd = math.max(lastRainEnd, math.min(e, target))
                end
                if target < e then
                    covering = it
                end
            end
        end
    end
    if covering == nil or type(covering.season) ~= "number" then
        return nil   -- the forecast does not reach the warmest hour of that day
    end

    local minutes = (target - lastRainEnd) / 60000
    return minutes, covering.season, minutes <= 0
end

--- Game minutes from now until rain starts in the real forecast (the drought outlook's
--- "dry days ahead"). Walks the forecast items in order: the first item with a rain scale
--- above MIN_RAIN_THRESHOLD ends the dry run, at its start (0 when it is raining now).
--- With no rain in the array the run ends where the forecast ends. Real forecast only, no
--- climate fill; only rain items count (a snow or hail item does not end the run, as for
--- getForecastDayRain).
---@return number|nil minutes, boolean|nil endsInRain  nil when the forecast is unreadable
function WeatherGuard:_dryMinutesAhead()
    local env     = self:_env()
    local weather = self:_weather()
    if env == nil or weather == nil then
        return nil
    end
    local items = weather.forecastItems
    if type(items) ~= "table" then
        return nil
    end
    local nowTime = env.dayTime or 0
    local today   = env.currentMonotonicDay or 0
    local dryEnd  = 0   -- ms from now where the dry run reaches
    for _, it in ipairs(items) do
        if type(it) == "table" and type(it.startDay) == "number"
            and type(it.startDayTime) == "number" then
            local s = (it.startDay - today) * DAY_MS_F + it.startDayTime - nowTime
            local e = s + (type(it.duration) == "number" and it.duration or 0)
            if e > 0 then
                local rain = self:_rainScaleOfItem(it)
                if rain == nil then
                    return nil
                end
                if rain > WeatherGuard.MIN_RAIN_THRESHOLD then
                    return math.max(0, s) / 60000, true
                end
                dryEnd = math.max(dryEnd, e)
            end
        end
    end
    return dryEnd / 60000, false
end

--- The drying-window humidity of forecast day d, with the day's OWN rain clock and
--- season (getForecastHumidity uses the clock of now and the current season for every
--- day). Same model as getForecastHumidity: the closed form, evaluated at the day's
--- high with the endpoints at the day's mean, from getForecastDayTemperature. The rain
--- clock is the minutes since rain at the day's warmest hour (_rainClockAt), counted
--- through the real forecast items, and the season is the one of the forecast item
--- that covers that hour. Only rain items reset the clock going forward; snow and hail
--- items do not (the engine's clock now does reset on them). When rain falls at that hour the air is saturated and the
--- read is HUMIDITY_WET, as the sky read does while it rains.
--- Input: daysAhead, a number of days, 0 = today; a fraction floors to a whole day.
--- Output: a bare number, a fraction 0 to 1, or nil. No defaulted companion: nil IS
--- the absent signal. Today (d = 0) is nil for much of the day: the engine finds the
--- day's low and high only in items still in its array, so once the current item
--- started after 03:33 the low is not covered (the same gap as getForecastHumidity(0)).
--- Nil when daysAhead is negative or NaN (a missing argument reads
--- as 0), past the
--- horizon or the forecast, the day's high or low is not covered, the rain clock or
--- the season cannot be read, or the season has no baseline.
---@param daysAhead number  0 = today.
---@return number|nil humidity
function WeatherGuard:getForecastDayHumidity(daysAhead)
    daysAhead = tonumber(daysAhead) or 0
    if daysAhead ~= daysAhead or daysAhead < 0 then
        return nil
    end
    daysAhead = math.floor(daysAhead)

    local temps = self:getForecastDayTemperature(daysAhead)
    if temps == nil or temps.high == nil or temps.low == nil then
        return nil
    end

    local minutes, season, rainingThen = self:_rainClockAt(daysAhead)
    if minutes == nil then
        return nil
    end
    if rainingThen then
        return WeatherGuard.HUMIDITY_WET
    end

    local baseline = WeatherGuard.HUMIDITY_BASELINE[season]
    if baseline == nil then
        return nil
    end
    return blendedHumidity(baseline, (temps.high + temps.low) * 0.5, temps.high, minutes)
end

--- The active weather-mode dial.
---@return number 1 Real weather only | 2 Arid | 3 Normal | 4 Wet
function WeatherGuard:getWeatherMode()
    return self.weatherMode
end

--- The Time Guard getContext analog.
---@return table { currentSky, mode, modeName, forecastHorizonDays,
---                forecastHorizonMeasured, rwEnriching }
function WeatherGuard:getContext()
    local measured = self:getForecastHorizonDays()
    return {
        currentSky              = self:getCurrentSky(),
        mode                    = self.weatherMode,
        modeName                = self:getWeatherModeName(),
        forecastHorizonDays     = measured or WeatherGuard.NATIVE_FORECAST_HORIZON_DAYS,
        forecastHorizonMeasured = measured ~= nil,
        rwEnriching             = self:isRealisticWeatherActive(),
    }
end

--- Get grounded climate data — the always-on climatic floor.
--- The same season + bias always returns the same struct (pure, state-free lookup;
--- multiplayer-safe and catch-up-safe by construction).
---@param season number 1-4 (spring=1, summer=2, autumn=3, winter=4)
---@return table|nil { rainDayFraction, intensity, meanTemp, biasDefaulted }
--- nil when season is nil or out of range
function WeatherGuard:getClimate(season)
    if type(season) ~= "number" then
        return nil
    end
    local s = math.floor(season)
    if s < 1 or s > 4 then
        return nil
    end

    local mode = self.weatherMode
    local climate = WeatherGuard.CLIMATE[mode]
    if climate == nil then
        -- MODE_REAL (1) or any unknown mode: default to Normal
        climate = WeatherGuard.CLIMATE[WeatherGuard.MODE_NORMAL]
        return {
            rainDayFraction = climate.PROB[s],
            intensity       = climate.INTENSITY,
            meanTemp        = WeatherGuard.SEASON_TEMP[s],
            biasDefaulted   = true,
        }
    end

    return {
        rainDayFraction = climate.PROB[s],
        intensity       = climate.INTENSITY,
        meanTemp        = WeatherGuard.SEASON_TEMP[s],
        biasDefaulted   = mode == WeatherGuard.MODE_NORMAL and not self.modeRestored,
    }
end

--- Drought/dry-stretch outlook.
---@return table { isDrySpell, severity, dryDays, dryHours, daysBack, daysAhead, thresholdDays, source }
function WeatherGuard:getDroughtOutlook()
    if self._droughtScanner == nil then
        -- DroughtScanner.new, NOT DroughtScanner(). The class is a plain table with no
        -- __call metamethod, so calling it raises "attempt to call a table value". This
        -- was never caught because the only test on this method asserted that it
        -- EXISTS and never invoked it, and because the module it needs was failing to
        -- load anyway, so the call site was unreachable in game.
        if DroughtScanner == nil then
            WGLogger.warning("getDroughtOutlook: DroughtScanner module is not loaded; no outlook available")
            return nil
        end
        self._droughtScanner = DroughtScanner.new(self)
    end
    return self._droughtScanner:scan()
end

--- Convenience wrapper.
---@return boolean
function WeatherGuard:isDrySpell()
    local o = self:getDroughtOutlook()
    return o ~= nil and o.isDrySpell == true
end

-- =========================================================
-- Local helpers for getEffectiveRain
-- =========================================================

local function clamp(v, min, max)
    return math.max(min, math.min(max, v))
end

local function seededRoll(day)
    local s = math.sin(day * 12.9898 + 78.233) * 43758.5453
    return s - math.floor(s)
end

-- =========================================================
-- WG-3 both-face resolution (getEffectiveRain)
-- =========================================================

--- Both-face resolution: real forecast leads, climate fills gaps.
--- WHO READS THIS (ruled, issue 13 option E). The fill is for PER-SEASON readers:
--- a reader that totals rain over a season, where short months sample too few days
--- of each season. They keep this getter. PER-DAY readers (hay or material wetness
--- settling each day, a forecast display, anything that asks "did it rain on day d")
--- must NOT use it: the fill adds rain on top of the real rain days, and on day 0 the
--- real part is one moment (getForecastRain(0): now, 00:00 at the day change). They read the real forecast with no fill:
--- getForecastDayRain (the day) or getForecastRain (one moment). The fill never
--- reaches those reads. In mode 1 (Real weather only) this getter has no fill either.
---@param daysAhead number  0 = now. Fractional days floor to whole days.
---@return table { rainScale, isRaining, source, rainWasFilled }
function WeatherGuard:getEffectiveRain(daysAhead)
    daysAhead = math.max(0, math.floor(tonumber(daysAhead) or 0))

    local env = self:_env()
    if env == nil then
        return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false }
    end

    local targetDay = (env.currentMonotonicDay or 0) + daysAhead

    -- Step 2: mode-1 opt-out (checked early)
    if self:getWeatherMode() == WeatherGuard.MODE_REAL then
        local forecastRain = self:getForecastRain(daysAhead)
        if forecastRain ~= nil then
            return { rainScale = forecastRain, isRaining = forecastRain > WeatherGuard.MIN_RAIN_THRESHOLD,
                     source = "real", rainWasFilled = false }
        end
        return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false }
    end

    -- Step 3: real-forecast path
    local forecastRain = self:getForecastRain(daysAhead)

    if forecastRain ~= nil and forecastRain > WeatherGuard.MIN_RAIN_THRESHOLD then
        return { rainScale = forecastRain, isRaining = true, source = "real", rainWasFilled = false }
    end

    -- Past horizon: full climate fill (step 5)
    if forecastRain == nil then
        return self:_effectiveRainPastHorizon(targetDay)
    end

    -- Dry day inside horizon: short-month fill (step 4)
    return self:_effectiveRainShortMonth(targetDay)
end

function WeatherGuard:_effectiveRainPastHorizon(targetDay)
    local env = self:_env()
    if env == nil then return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false } end

    local season = env.currentSeason
    if season == nil then return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false } end

    local climate = self:getClimate(season)
    if climate == nil then return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false } end

    local prob = climate.rainDayFraction
    local roll = seededRoll(targetDay)
    if roll < prob then
        return { rainScale = climate.intensity, isRaining = true, source = "climate", rainWasFilled = true }
    end
    return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false }
end

function WeatherGuard:_effectiveRainShortMonth(targetDay)
    local env = self:_env()
    if env == nil then return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false } end

    local season = env.currentSeason
    if season == nil then return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false } end

    local dpm = env.daysPerPeriod or 1
    local w = clamp((15 - dpm) / 14, 0, 1) ^ 2.5
    if w <= 0 then return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false } end

    local climate = self:getClimate(season)
    if climate == nil then return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false } end

    local prob = climate.rainDayFraction * w
    if prob <= 0 then return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false } end

    local roll = seededRoll(targetDay)
    if roll < prob then
        return { rainScale = climate.intensity, isRaining = true, source = "blend", rainWasFilled = true }
    end
    return { rainScale = 0, isRaining = false, source = "real", rainWasFilled = false }
end

-- =========================================================
-- Supporting reads (public; each certified, each nil-honest)
-- =========================================================

--- How many days ahead the forecast is actually filled right now.
---@return number|nil  measured from the live array; nil when it cannot be measured
function WeatherGuard:getForecastHorizonDays()
    local env     = self:_env()
    local weather = self:_weather()
    if env == nil or weather == nil then
        return nil
    end
    local items = weather.forecastItems
    if type(items) ~= "table" or #items == 0 then
        return nil
    end
    local last = items[#items]
    if type(last) ~= "table" or type(last.startDay) ~= "number" then
        return nil
    end
    local horizon = last.startDay - (env.currentMonotonicDay or 0)
    if horizon < 0 then
        return nil
    end
    return horizon
end

--- Is RealisticWeather running (so the sky is its reimplementation, not stock)?
--- Note it does NOT deepen the forecast horizon; see NATIVE_FORECAST_HORIZON_DAYS.
function WeatherGuard:isRealisticWeatherActive()
    -- g_modIsLoaded is the reliable route. A bare global published by another
    -- mod is not visible from this mod's environment, so a getfenv probe alone
    -- gives false negatives (the known SeasonalCropStress detection bug).
    if type(g_modIsLoaded) == "table" then
        if g_modIsLoaded["FS25_RealisticWeather"] then
            return true
        end
        for name, loaded in pairs(g_modIsLoaded) do
            if loaded and type(name) == "string" and string.find(name, "RealisticWeather", 1, true) ~= nil then
                return true
            end
        end
    end
    -- Last resort for a same-environment load order.
    return getfenv(0)["g_realisticWeather"] ~= nil
end

function WeatherGuard:getWeatherModeName()
    local mode = self.weatherMode
    if mode == WeatherGuard.MODE_REAL   then return "real"   end
    if mode == WeatherGuard.MODE_ARID   then return "arid"   end
    if mode == WeatherGuard.MODE_NORMAL then return "normal" end
    if mode == WeatherGuard.MODE_WET    then return "wet"    end
    return "unknown"
end

-- =========================================================
-- Internal engine reads
-- =========================================================

function WeatherGuard:_cloudCoverage()
    -- Two shipping consumers read it off the ENVIRONMENT
    -- (SeasonalCropStress WeatherIntegration.lua:398-400, FarmTablet
    -- DataProvider.lua:388-389), while RW reads self.cloudUpdater from inside
    -- Weather (Weather.lua:86). Try the environment first, then the weather.
    local env = self:_env()
    local v = tryCall(env ~= nil and env.cloudUpdater or nil, "getCloudCoverage")
    if v ~= nil then
        return v
    end
    local weather = self:_weather()
    v = tryCall(weather ~= nil and weather.cloudUpdater or nil, "getCloudCoverage")
    if v == nil then
        WGLogger.warnOnce("cloudCoverage",
            "getCurrentSky: cloudUpdater:getCloudCoverage() unreadable on environment or weather; cloudCoverage reports nil")
    end
    return v
end

function WeatherGuard:_currentTemperature()
    -- certified: weather.temperatureUpdater:getTemperatureAtTime(environment.dayTime)
    -- (RW Weather.lua:95,193 + FireSystem.lua:242 + GameInfoDisplay.lua:101)
    local env     = self:_env()
    local weather = self:_weather()
    if env == nil or weather == nil then
        return nil
    end
    local v = tryCall(weather.temperatureUpdater, "getTemperatureAtTime", env.dayTime or 0)
    if v == nil then
        WGLogger.warnOnce("temperature",
            "getCurrentSky: weather.temperatureUpdater:getTemperatureAtTime() unreadable; temperature reports nil")
    end
    return v
end

--- The closed-form humidity model (WG-12). Nothing in FS25 produces humidity
--- (certified by absence at two roots), so every probe fell through to the ruled
--- 0.5 default since the mod shipped, and SoilFertilizer's hay-drying ceiling
--- was collapsing a two-dimensional table to one row. This replaces the old
--- multi-source probe (RealisticWeather-first) with a stateless closed form on
--- the engine's own rain clock:
---   esat(T) = 6.1078 * exp(17.27 * T / (237.3 + T))
---   eWet = 0.98 * esat(T_mean),  eDry = baseline(season) * esat(T_mean)
---   e    = eDry + (eWet - eDry) * exp(-t / tau),  t = minutes since last rain
---   humidity = clamp(e / esat(T_current), 0, 1)
--- While precipitating the air is saturated, 0.98 flat. humidityDefaulted goes
--- true exactly when the form cannot evaluate (nil rain clock, nil temperature,
--- unreadable season); it is no longer permanently true.
---@return number humidity, boolean defaulted
function WeatherGuard:_humidity()
    local env     = self:_env()
    local weather = self:_weather()
    if env == nil or weather == nil then
        return WeatherGuard.HUMIDITY_FLOOR, true
    end

    -- The rain gate: while precipitating the air is saturated, 0.98 flat.
    local isRaining = tryCall(weather, "getIsRaining")
    if isRaining == nil then
        local rainScale = tryCall(weather, "getRainFallScale")
        if type(rainScale) == "number" then
            isRaining = rainScale > 0
        end
    end
    if isRaining then
        return WeatherGuard.HUMIDITY_WET, false
    end

    -- Season baseline: spring 0.70, summer 0.55, autumn 0.75, winter 0.80.
    local baseline = WeatherGuard.HUMIDITY_BASELINE[env.currentSeason]
    if baseline == nil then
        WGLogger.warnOnce("humidity",
            "getCurrentSky: unreadable season; reporting the ruled 0.5 floor with humidityDefaulted=true")
        return WeatherGuard.HUMIDITY_FLOOR, true
    end

    -- Day's MEAN temperature: the midpoint of the current-day rolling pair. It
    -- can never answer a forecast day, which is why the forecast getter reads
    -- the forecast object instead.
    local tMin, tMax = tryCall(weather, "getCurrentMinMaxTemperatures")
    if type(tMin) ~= "number" or type(tMax) ~= "number" then
        WGLogger.warnOnce("humidity",
            "getCurrentSky: unreadable day mean temperature; reporting the ruled 0.5 floor with humidityDefaulted=true")
        return WeatherGuard.HUMIDITY_FLOOR, true
    end
    local tMean = (tMin + tMax) * 0.5

    -- The engine's own rain clock, in minutes.
    local minutesSinceRain = tryCall(weather, "getTimeSinceLastRain")
    if type(minutesSinceRain) ~= "number" then
        WGLogger.warnOnce("humidity",
            "getCurrentSky: unreadable rain clock; reporting the ruled 0.5 floor with humidityDefaulted=true")
        return WeatherGuard.HUMIDITY_FLOOR, true
    end

    -- Current temperature for the saturation denominator.
    local tCurrent = self:_currentTemperature()
    if type(tCurrent) ~= "number" then
        WGLogger.warnOnce("humidity",
            "getCurrentSky: unreadable current temperature; reporting the ruled 0.5 floor with humidityDefaulted=true")
        return WeatherGuard.HUMIDITY_FLOOR, true
    end

    local esatMean     = esat(tMean)
    local eWet         = WeatherGuard.HUMIDITY_WET * esatMean
    local eDry         = baseline * esatMean
    local e            = eDry + (eWet - eDry) * math.exp(-minutesSinceRain / WeatherGuard.HUMIDITY_TAU)
    local humidity     = e / esat(tCurrent)
    if humidity < 0 then humidity = 0 end
    if humidity > 1 then humidity = 1 end
    return humidity, false
end

--- Order two calendar points. Deliberately compares (day, time) as a PAIR rather
--- than collapsing to absolute milliseconds: day * 86,400,000 runs into the tens
--- of billions on a long save, and there is no reason to carry a magnitude that
--- large through a comparison that only needs an ordering.
---@return number -1 if A is earlier, 0 if equal, 1 if A is later
local function cmpDayTime(dayA, timeA, dayB, timeB)
    if dayA ~= dayB then
        return dayA < dayB and -1 or 1
    end
    if timeA == timeB then
        return 0
    end
    return timeA < timeB and -1 or 1
end

--- The day/time a forecast instance ends, with the past-midnight rollover
--- normalized the way the engine's own consumers do it (RW GameInfoDisplay.lua
--- :122-125 adds a day and subtracts 86,400,000).
local function itemEnd(item)
    local duration = type(item.duration) == "number" and item.duration or 0
    local raw = item.startDayTime + duration
    return item.startDay + math.floor(raw / DAY_MS), raw % DAY_MS
end

--- The forecast instance covering an absolute (day, dayTime), or nil past the
--- filled horizon. Two routes, because FS25_WeatherForecastHUD's own comment
--- warns forecastItems can be unavailable ON SOME MAPS.
---@return table|nil instance, string|nil route
function WeatherGuard:_forecastItemAt(day, dayTime)
    local weather = self:_weather()
    if weather == nil then
        return nil
    end

    -- Route A: the forecastItems array. Two independent sources agree on its
    -- shape: the live array RW walks (Weather.lua:24-41, fields startDay /
    -- startDayTime / duration / season / objectIndex) and the savegame
    -- environment.xml <weather><forecast> instances, where objectIndex persists
    -- as variationIndex. Items are in ascending start order.
    local items = weather.forecastItems
    if type(items) == "table" then
        for _, it in ipairs(items) do
            if type(it) == "table" and type(it.startDay) == "number"
                and type(it.startDayTime) == "number" then
                if cmpDayTime(it.startDay, it.startDayTime, day, dayTime) > 0 then
                    break   -- ascending: nothing later can cover an earlier target
                end
                local endDay, endTime = itemEnd(it)
                if cmpDayTime(day, dayTime, endDay, endTime) < 0 then
                    return it, "forecastItems"
                end
            end
        end
    end

    -- Route B: forecast:dataForTime(day, time). Base game by the same absence
    -- test: RW calls it (Weather.lua:70, GameInfoDisplay.lua:107,127) and ships
    -- no WeatherForecast class of its own. It returns (_, instance).
    local forecast = weather.forecast
    if forecast ~= nil and type(forecast.dataForTime) == "function" then
        local ok, _, instance = pcall(forecast.dataForTime, forecast, day, dayTime)
        if ok and type(instance) == "table" then
            return instance, "dataForTime"
        end
    end

    return nil
end

--- Rain intensity carried by one forecast instance.
function WeatherGuard:_rainScaleOfItem(item)
    local weather = self:_weather()
    if weather == nil or type(item) ~= "table" then
        return nil
    end

    -- Path 1: the per-instance variation. RW reads variation.rain.snowfallScale
    -- off exactly this call (GameInfoDisplay.lua:147+166); rainfallScale is its
    -- sibling on the same rain table.
    local variation = tryCall(weather, "getForecastInstanceVariation", item)
    if type(variation) == "table" and type(variation.rain) == "table"
        and type(variation.rain.rainfallScale) == "number" then
        return variation.rain.rainfallScale
    end

    -- Path 2: the weather object's own rain updater. RW WRITES
    -- object.rainUpdater.rainfallScale when it forces a drought
    -- (Weather.lua:378), so the field is certain to exist on the object.
    if type(item.season) == "number" and type(item.objectIndex) == "number" then
        local obj = tryCall(weather, "getWeatherObjectByIndex", item.season, item.objectIndex)
        if type(obj) == "table" and type(obj.rainUpdater) == "table"
            and type(obj.rainUpdater.rainfallScale) == "number" then
            return obj.rainUpdater.rainfallScale
        end
    end

    WGLogger.warnOnce("forecastRainShape",
        "getForecastRain: neither variation.rain.rainfallScale nor weatherObject.rainUpdater.rainfallScale is readable; forward rain reports nil")
    return nil
end

--- The current weather CATEGORY, which a rain scalar cannot give you. This is
--- what NPCFavor needs: its weather.currentWeather read is a confirmed no-op
--- (that field appears in zero of the 951 base-game scripts), so its work factor
--- has been weather-blind since it was written.
---@return string|nil lowercase name, number|nil raw WeatherType enum value
function WeatherGuard:_currentWeatherType()
    local env     = self:_env()
    local weather = self:_weather()
    if env == nil or weather == nil then
        return nil, nil
    end
    local day     = env.currentMonotonicDay or 0
    local dayTime = env.dayTime or 0

    local typeId = nil

    -- Primary: resolve the active instance, then its weather object.
    -- weatherObject.weatherType is certified (RW Weather.lua:359,368 +
    -- GameInfoDisplay.lua:146,180).
    local item = self:_forecastItemAt(day, dayTime)
    if item ~= nil and type(item.season) == "number" and type(item.objectIndex) == "number" then
        local obj = tryCall(weather, "getWeatherObjectByIndex", item.season, item.objectIndex)
        if type(obj) == "table" then
            typeId = obj.weatherType
        end
    end

    -- Fallback: getWeatherTypeAtTime, the route FS25_WeatherForecastHUD walks
    -- behind its own presence guard for maps without forecastItems.
    if typeId == nil then
        typeId = tryCall(weather, "getWeatherTypeAtTime", day, dayTime)
    end

    if typeId == nil then
        WGLogger.warnOnce("weatherType",
            "getCurrentSky: could not resolve a weather type from forecastItems, dataForTime or getWeatherTypeAtTime; weatherType reports nil")
        return nil, nil
    end

    -- WeatherType is a global enum of NUMBERS with a name lookup, not a string
    -- field (RW FogSettings.lua:20,47 use getByName / getName; Weather.lua
    -- compares against WeatherType.SNOW / SUN / RAIN).
    local name = nil
    if WeatherType ~= nil and type(WeatherType.getName) == "function" then
        local ok, n = pcall(WeatherType.getName, typeId)
        if ok and type(n) == "string" then
            name = string.lower(n)
        end
    end
    return name, typeId
end

-- =========================================================
-- The weather-mode setting (adminOnly + server-authoritative)
-- =========================================================

--- Apply a mode locally. Internal: everything that can be reached by a player
--- goes through requestWeatherMode so the server stays authoritative.
function WeatherGuard:_applyWeatherMode(mode, source)
    mode = tonumber(mode)
    if mode == nil then
        return false
    end
    mode = math.floor(mode)
    if mode < WeatherGuard.MODE_MIN or mode > WeatherGuard.MODE_MAX then
        WGLogger.warning("Rejected weather mode %s (valid range %d-%d)",
            tostring(mode), WeatherGuard.MODE_MIN, WeatherGuard.MODE_MAX)
        return false
    end
    if self.weatherMode == mode then
        return true
    end
    self.weatherMode = mode
    WGLogger.info("Weather mode -> %d (%s)%s", mode, self:getWeatherModeName(),
        source ~= nil and (" [" .. source .. "]") or "")

    -- Push to clients when NetworkSync is present and we are the server.
    local ns = self:_getNetworkSync()
    if ns ~= nil and g_currentMission ~= nil and g_currentMission:getIsServer() then
        ns:markDirty(WeatherGuard.MODULE_ID)
    end
    return true
end

--- The player-facing entry point. This is a SHARED-WORLD control: one player's
--- choice changes everyone's weather, so it is admin-gated and server-owned. On
--- a client this sends a request; the server decides and broadcasts. A client
--- can never desync its own mode.
function WeatherGuard:requestWeatherMode(mode)
    local ns = self:_getNetworkSync()
    if ns ~= nil then
        -- A POSITIONAL ARRAY: NetworkSync's action event writes args[1..#args]
        -- (RealisticFarmingSyncEvent.lua:209-216), so a keyed table has length zero and
        -- arrives empty; an admin on a dedicated server or a pure client could never
        -- change the mode (PLAYER-REPORTS rows 120 and 199). A host never sees it:
        -- requestAction applies in memory there.
        return ns:requestAction(WeatherGuard.ACTION_MODE, { mode })
    end
    -- No NetworkSync: single player, or a server with no sync layer.
    if g_currentMission == nil or g_currentMission:getIsServer() then
        return self:_applyWeatherMode(mode, "local")
    end
    WGLogger.warning("Cannot change the weather mode from a client without NetworkSync")
    return false
end

-- =========================================================
-- Bedrock binding (delegate-when-present, idempotent)
-- =========================================================

function WeatherGuard:_getLedger()
    return (g_currentMission ~= nil and g_currentMission.stateLedger) or g_stateLedger
end

function WeatherGuard:_getNetworkSync()
    return (g_currentMission ~= nil and g_currentMission.networkSync) or g_networkSync
end

function WeatherGuard:_getSettingsHub()
    return (g_currentMission ~= nil and g_currentMission.settingsHub) or g_settingsHub
end

function WeatherGuard:_bindBedrock()
    if self.bedrockBound then
        return
    end
    local bound = false

    local ledger = self:_getLedger()
    if ledger ~= nil then
        ledger:registerModule(WeatherGuard.MODULE_ID, {
            serialize   = function() return { weatherMode = self.weatherMode } end,
            deserialize = function(data)
                if type(data) == "table" and data.weatherMode ~= nil then
                    self:_applyWeatherMode(data.weatherMode, "stateLedger")
                    self.modeRestored = true
                end
                self.ledgerRestored = true
            end,
        })
        bound = true
    end

    local ns = self:_getNetworkSync()
    if ns ~= nil then
        ns:registerModule(WeatherGuard.MODULE_ID, {
            channel      = "WeatherGuard_Sync",
            onWriteState = function() return { self.weatherMode } end,
            onReadState  = function(arr)
                if type(arr) == "table" and arr[1] ~= nil then
                    self:_applyWeatherMode(arr[1], "networkSync")
                end
            end,
        })
        -- Server-authoritative edit path. adminOnly defaults true in NetworkSync;
        -- named here so the fence is visible at the call site rather than inherited.
        ns:registerAction(WeatherGuard.ACTION_MODE, {
            adminOnly = true,
            onAction  = function(_, args)
                -- The mode is args[1], the sender's positional array (see requestWeatherMode).
                if type(args) == "table" then
                    self:_applyWeatherMode(args[1], "admin request")
                end
            end,
        })
        bound = true
    end

    local hub = self:_getSettingsHub()
    if hub ~= nil then
        hub:registerModule(WeatherGuard.MODULE_ID, {
            selfPersisted = true,   -- WeatherGuard owns the mode; the hub is a mirror
            adminSettings = {
                { id = "weatherMode", type = "int", default = WeatherGuard.MODE_DEFAULT,
                  min = WeatherGuard.MODE_MIN, max = WeatherGuard.MODE_MAX, step = 1,
                  adminOnly = true, label = "World Weather" },
            },
            onChange = function(key, value)
                if key == "weatherMode" then
                    -- The hub only reaches here on the server for an adminOnly
                    -- setting, so applying locally and broadcasting is correct.
                    self:_applyWeatherMode(value, "settingsHub")
                end
            end,
        })
        bound = true
    end

    if bound then
        self.bedrockBound = true
    end
end

-- =========================================================
-- Own-file persistence fallback (only when StateLedger is absent)
-- =========================================================

function WeatherGuard:_saveFilePath()
    if g_currentMission == nil or g_currentMission.missionInfo == nil
        or g_currentMission.missionInfo.savegameDirectory == nil then
        return nil
    end
    return g_currentMission.missionInfo.savegameDirectory .. "/" .. WeatherGuard.SAVE_FILE
end

function WeatherGuard:_saveOwnFile()
    local path = self:_saveFilePath()
    if path == nil then
        return
    end
    local xml = XMLFile.create("wg_SettingsXML", path, "weatherGuard")
    if xml == nil then
        return
    end
    xml:setInt("weatherGuard#weatherMode", self.weatherMode)
    xml:save()
    xml:delete()
end

function WeatherGuard:_loadOwnFile()
    local path = self:_saveFilePath()
    if path == nil then
        return
    end
    local xml = XMLFile.loadIfExists("wg_SettingsXML", path, "weatherGuard")
    if xml == nil then
        return
    end
    local mode = xml:getInt("weatherGuard#weatherMode", nil)
    xml:delete()
    if mode ~= nil then
        self:_applyWeatherMode(mode, "own file")
        self.modeRestored = true
    end
end

-- =========================================================
-- Console command (wgStatus)
-- =========================================================

function WeatherGuard:consoleCommandStatus()
    local role = "unknown"
    if g_currentMission ~= nil then
        role = g_currentMission:getIsServer() and "server" or "client"
    end

    local lines = {}
    table.insert(lines, string.format("Weather Guard: role=%s, mode=%d (%s), bedrock=%s, modeRestored=%s",
        role, self.weatherMode, self:getWeatherModeName(),
        tostring(self.bedrockBound), tostring(self.modeRestored)))

    local ctx = self:getContext()
    table.insert(lines, string.format("  forecast: horizon=%s day(s) (%s), RealisticWeather=%s",
        tostring(ctx.forecastHorizonDays),
        ctx.forecastHorizonMeasured and "measured" or "assumed native",
        tostring(ctx.rwEnriching)))

    local sky = ctx.currentSky
    if sky == nil then
        table.insert(lines, "  sky: no environment")
    else
        table.insert(lines, string.format("  sky: rain=%s raining=%s cloud=%s temp=%s humidity=%s%s type=%s (%s)",
            tostring(sky.rainScale), tostring(sky.isRaining), tostring(sky.cloudCoverage),
            tostring(sky.temperature), tostring(sky.humidity),
            sky.humidityDefaulted and " (defaulted)" or "",
            tostring(sky.weatherType), tostring(sky.weatherTypeId)))
    end

    local rain = {}
    for d = 0, 4 do
        table.insert(rain, string.format("d+%d=%s", d, tostring(self:getForecastRain(d))))
    end
    table.insert(lines, "  forecast rain: " .. table.concat(rain, " "))

    local temp = {}
    for d = 0, 4 do
        table.insert(temp, string.format("d+%d=%s", d, tostring(self:getForecastTemperature(d))))
    end
    table.insert(lines, "  forecast temp: " .. table.concat(temp, " "))

    local dayRead = {}
    for d = 0, 4 do
        local r  = self:getForecastDayRain(d)
        local t  = self:getForecastDayTemperature(d)
        local hm = self:getForecastDayHumidity(d)
        table.insert(dayRead, string.format("d+%d=[rain=%s hours=%s covered=%s high=%s low=%s hum=%s]", d,
            tostring(r and r.rainScale), tostring(r and r.rainHours), tostring(r and r.coveredHours),
            tostring(t and t.high), tostring(t and t.low), tostring(hm)))
    end
    table.insert(lines, "  forecast day: " .. table.concat(dayRead, " "))

    local dro = self:getDroughtOutlook()
    if type(dro) == "table" then
        table.insert(lines, string.format("  dry spell: %s run=%.1fh (back=%s ahead=%s days) threshold=%s days severity=%.2f",
            tostring(dro.isDrySpell), dro.dryHours or 0, tostring(dro.daysBack), tostring(dro.daysAhead),
            tostring(dro.thresholdDays), dro.severity or 0))
    end

    return table.concat(lines, "\n")
end

-- =========================================================
-- Console command (wgSetMode)
-- =========================================================

--- Standalone weather-mode setter for when SettingsHub is absent. The mode dial
--- has no other player-facing surface without the hub, so a headless admin can
--- set it from the server console. Same server-authoritative path the hub's
--- action reaches (requestWeatherMode), never a bypass. Accepts a mode name
--- (real/arid/normal/wet) or its index; anything else prints usage and changes
--- nothing.
function WeatherGuard:consoleCommandSetMode(arg)
    if g_currentMission == nil then
        return "Weather Guard: mission not ready - cannot set the weather mode"
    end

    local mode = nil
    if arg ~= nil then
        local trimmed = tostring(arg):lower():match("^%s*(.-)%s*$")
        if trimmed == "real" then
            mode = WeatherGuard.MODE_REAL
        elseif trimmed == "arid" then
            mode = WeatherGuard.MODE_ARID
        elseif trimmed == "normal" then
            mode = WeatherGuard.MODE_NORMAL
        elseif trimmed == "wet" then
            mode = WeatherGuard.MODE_WET
        elseif trimmed:match("^%d+$") then
            mode = tonumber(trimmed)
        end
    end

    if mode == nil or mode < WeatherGuard.MODE_MIN or mode > WeatherGuard.MODE_MAX then
        return "Usage: wgSetMode <real|arid|normal|wet> or <1-4>. Weather mode unchanged."
    end

    local ok = self:requestWeatherMode(mode)
    if ok then
        -- On a pure client the request was sent, not applied: the dial here still reads
        -- the old mode until the server's state arrives, and NetworkSync's admin gate
        -- decides on the server, so say exactly that.
        if g_currentMission ~= nil and not g_currentMission:getIsServer() then
            return string.format("Weather mode %d requested; the server applies it if you are an admin, and every client follows", mode)
        end
        return string.format("Weather mode -> %d (%s)", self.weatherMode, self:getWeatherModeName())
    end
    return "Weather Guard: could not set the weather mode (server authority refused or unavailable)"
end
