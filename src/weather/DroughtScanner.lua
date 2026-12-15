-- =========================================================
-- FS25_WeatherGuard - DroughtScanner (WG-4)
-- =========================================================
-- Counts the dry run that is going on: the dry time so far (the engine's rain
-- clock) plus the dry time ahead (the real forecast). A dry spell is half a month
-- of game time without rain: 15 days at a 30-day month (Met Eireann), 12 game
-- hours at a 1-day month. The threshold scales with Environment.daysPerPeriod.
-- Issue 14, decided by the maintainers on 2026-12-10.
-- =========================================================

DroughtScanner = DroughtScanner or {}
local DroughtScanner_mt = Class(DroughtScanner)

local function clamp(v, min, max)
    return math.max(min, math.min(max, v))
end

function DroughtScanner.new(wg)
    local self = setmetatable({}, DroughtScanner_mt)
    self._wg = wg
    return self
end

local MIN_PER_DAY = 1440

local function neutral()
    return { isDrySpell = false, severity = 0, dryDays = 0, dryHours = 0, source = "forecast" }
end

--- Returns { isDrySpell, severity, dryDays, dryHours, daysBack, daysAhead,
---           thresholdDays, source }.
---   dryDays       the whole dry run in game days (a fraction): daysBack + daysAhead
---   daysBack      game days since rain, from Weather:getTimeSinceLastRain (nil when
---                 the engine clock is unreadable; then only the forecast counts)
---   (The neutral return, when the month length is unknown or neither clock nor forecast is
---   readable, holds only isDrySpell, severity, dryDays, dryHours and source.)
---   daysAhead     game days from now to the first forecast rain (or to the end of the
---                 forecast when it holds no rain)
---   thresholdDays half the month length in days (0.5 at a 1-day month)
---   source        always "forecast" (the climate fill is not used)
function DroughtScanner:scan()
    local wg = self._wg
    if wg == nil then
        return neutral()
    end

    local env = wg:_env()
    if env == nil then
        return neutral()
    end

    -- Month length in days; without it the threshold cannot be scaled.
    local dpm = env.daysPerPeriod
    if type(dpm) ~= "number" or dpm ~= dpm or dpm <= 0 or dpm == math.huge then
        return neutral()
    end
    local thresholdMin = dpm * 0.5 * MIN_PER_DAY

    -- nil when the forecast is unreadable: then only the engine clock counts (daysAhead nil).
    local aheadMin, endsInRain = wg:_dryMinutesAhead()

    local backMin = nil
    local weather = wg:_weather()
    if weather ~= nil and type(weather.getTimeSinceLastRain) == "function" then
        local ok, v = pcall(weather.getTimeSinceLastRain, weather)
        if ok and type(v) == "number" and v == v and v >= 0 and v < math.huge then
            backMin = v
        end
    end

    -- Raining now (the forecast item that covers now rains): the run is 0, whatever a stale clock says.
    if aheadMin == 0 and endsInRain then
        backMin = 0
    end
    if aheadMin == nil and backMin == nil then
        return neutral()
    end

    local dryMin = (aheadMin or 0) + (backMin or 0)

    local isDrySpell = false
    local severity = 0

    if dryMin >= thresholdMin then
        isDrySpell = true
        severity = clamp((dryMin - thresholdMin) / thresholdMin, 0, 1)
    end

    local isDraught = false
    local env2 = wg:_env()
    if env2 ~= nil then
        local day0 = env2.currentMonotonicDay
        if day0 ~= nil then
            local ok0, item0 = pcall(wg._forecastItemAt, wg, day0, 0)
            if ok0 and item0 ~= nil and item0.isDraught then
                isDraught = true
            end
        end
        local day1 = (env2.currentMonotonicDay or 0) + 1
        local ok1, item1 = pcall(wg._forecastItemAt, wg, day1, 0)
        if ok1 and item1 ~= nil and item1.isDraught then
            isDraught = true
        end
    end

    if isDraught and not isDrySpell then
        severity = 0.1
    end

    if isDraught and isDrySpell then
        severity = math.min(1.0, severity * 1.2)
    end

    return {
        isDrySpell = isDrySpell,
        severity = severity,
        dryDays = dryMin / MIN_PER_DAY,
        dryHours = dryMin / 60,
        daysBack = backMin ~= nil and backMin / MIN_PER_DAY or nil,
        daysAhead = aheadMin ~= nil and aheadMin / MIN_PER_DAY or nil,
        thresholdDays = thresholdMin / MIN_PER_DAY,
        source = "forecast",
    }
end
