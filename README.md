# FS25_WeatherGuard

**Realistic Farming - Weather Guard** is the shared weather truth for the Realistic Farming mod ecosystem. It is the 6th core service, alongside StateLedger, NetworkSync, MasterHUD, SettingsHub, and Time Guard.

**Version:** 1.0.0.0

## What it does

Six mods in the suite each read the sky privately and disagree with each other: the crop-stress forecast, the soil rain reads, the drilling advisory, the FarmTablet weather app, the hired-labor rain premium, and the NPC work factor. Weather Guard replaces those private guesses with one reading:

- **The current sky** in one call: rain scale, is-it-raining, cloud cover, temperature, humidity, and the weather *category* (a rain scalar cannot tell you "fog").
- **The forward forecast**, which FS25 really does expose. The base game fills about 9 days ahead and returns an honest `nil` past that edge.
- **One weather-mode dial** the whole suite shares, admin-gated and server-owned.

It centralizes the awkward parts too: the multi-field humidity probe that SeasonalCropStress carries today, the cloud-updater that lives on two different objects depending on who you ask, and the weather-type lookup that NPCFavor has been getting wrong since it was written.

## The one law: TRUTH, never CONSEQUENCE

Weather Guard **publishes the sky and never acts on it**. It never writes a consumer's state and never applies an effect. Every consumer keeps its own leaching, its own rain premium, its own price move, its own crop stress. This is the exact mirror of Time Guard's money fence: Time Guard owns *when*, never *how much*; Weather Guard owns *what the weather is*, never *what it does to you*.

## Handles

```
g_currentMission.weatherGuard   -- cross-mod handle, set in Mission00.load, nil on delete
g_weatherGuard                  -- getfenv(0) same-mod fallback for early-load access
g_WeatherGuard                  -- alias, the spelling the service brief uses
```

Consumers bind through the mission handle, neutral when absent:

```lua
local wg = (g_currentMission ~= nil and g_currentMission.weatherGuard) or g_weatherGuard
if wg ~= nil then
    local sky = wg:getCurrentSky()
    ...
end
```

## Public surface

| Method | Returns |
|--------|---------|
| `wg:getCurrentSky()` | `{ rainScale, isRaining, cloudCoverage, temperature, humidity, humidityDefaulted, weatherType, weatherTypeId }`, or `nil` when there is no environment |
| `wg:getForecastRain(daysAhead)` | forward rain intensity sampled at the current time of day, `nil` past the filled horizon |
| `wg:getForecastTemperature(daysAhead)` | forward temperature, `nil` past the filled horizon |
| `wg:getForecastHumidity(daysAhead)` | the day's MINIMUM humidity (the drying window), a bare number or `nil` past the filled horizon |
| `wg:getForecastDayRain(daysAhead)` | the WHOLE forecast day: `{ rainScale, rainHours, coveredHours }` from the real forecast, no climate fill; `rainScale` is the largest rain scale of the items that overlap the day, `rainHours` the hours that rain items cover, `coveredHours` the hours of the day the forecast covers (24 for a whole day); `nil` past the filled horizon |
| `wg:getForecastDayTemperature(daysAhead)` | the day's `{ high, low }` in degrees C from the engine's `getDailyForecast`; a field is `nil` where the engine does not cover it; `nil` past the filled horizon |
| `wg:getForecastDayHumidity(daysAhead)` | the day's drying-window humidity (0 to 1) with the day's OWN rain clock (counted through the forecast items, taken at the day's warmest hour) and the day's OWN season; a bare number or `nil` |
| `wg:getEffectiveRain(daysAhead)` | `{ rainScale, isRaining, source, rainWasFilled }`: the real forecast with the grounded climate filling gaps. For per-season readers only, see below |
| `wg:getWeatherMode()` | the dial: `1` Real weather only, `2` Arid, `3` Normal (default), `4` Wet |
| `wg:getContext()` | `{ currentSky, mode, modeName, forecastHorizonDays, forecastHorizonMeasured, rwEnriching }` |
| `wg:getForecastHorizonDays()` | how many days are actually filled right now, `nil` when unmeasurable |
| `wg:isRealisticWeatherActive()` | whether RealisticWeather is running |
| `wg:requestWeatherMode(mode)` | ask the server to change the dial (admin-gated) |

### One moment, or the whole day

`getForecastRain`, `getForecastTemperature` and `getForecastHumidity` read ONE MOMENT of forecast day `d`:

- `getForecastRain(d)` and `getForecastTemperature(d)` read the current time of day on day `d`. At 14:00 they read 14:00 on day `d`. Rain at 06:00 or 20:00 of that day is not seen, and the temperature is not the day's high or low.
- `getForecastHumidity(d)` uses day `d`'s high and low, but the rain clock of now and the current season.

A reader that needs the DAY uses the day reads. They are kept next to the old getters; the old getters do not change.

| One moment | The whole day |
|------------|---------------|
| `getForecastRain(d)` | `getForecastDayRain(d)` |
| `getForecastTemperature(d)` | `getForecastDayTemperature(d)` |
| `getForecastHumidity(d)` | `getForecastDayHumidity(d)` |

Day `d` is the calendar day `currentMonotonicDay + d`, from 00:00 to 24:00. The day reads use the real forecast only, in every weather mode. The engine drops a forecast item once the next one has started, so for today the hours before the current item started are not in `getForecastDayRain`: `coveredHours` tells how much of the day was read, and a reader that needs a whole day reads at the day change or checks `coveredHours == 24`. `getForecastDayHumidity` reads the rain clock at the day's warmest hour (the engine's own time for the day's high, about 15:33); for today, after that hour, it reads now. The engine's `getDailyForecast` finds the day's high and low only in the items still in its array, so for today `getForecastDayTemperature` can lack the low (or the high) and `getForecastDayHumidity(0)` is then `nil`; days 1 and later are covered whole. Only rain items reset the rain clock going forward; snow and hail items do not. A forecast item counts as rain when its rain scale is above 0.1, as in `getEffectiveRain`; snow and hail items do not count as rain here.

### Which reader gets the climate fill

The grounded climate fills gaps in `getEffectiveRain` (days the forecast shows as dry in a short month, and days past the forecast). The fill exists because a short month samples few days of each season. The forecast itself keeps the game's own daily rain rate at any month length, so the fill suits one kind of reader only:

| Kind of reader | Examples | Reads | Fill |
|----------------|----------|-------|------|
| **Per-day**: asks what rain falls on a given day | material wetness that settles each day, hay drying, a forecast display | `getForecastDayRain` (the day) or `getForecastRain` (one moment) | none: the real forecast |
| **Per-season**: totals rain over a season | a seasonal rain budget | `getEffectiveRain` | kept |

A per-day reader that used `getEffectiveRain` would add climate rain on top of the real rain days, and for today the real part would be one moment of the forecast (now). Weather Guard's own drought outlook (`getDroughtOutlook`, `isDrySpell`) does not read `getEffectiveRain`: it counts dry time from the engine's rain clock and the real forecast, see the next section.

### The drought outlook

`wg:getDroughtOutlook()` returns `{ isDrySpell, severity, dryDays, dryHours, daysBack, daysAhead, thresholdDays, source }`; `wg:isDrySpell()` returns its `isDrySpell`.

A dry spell is half a month of game time without rain: 15 days at a 30-day month (the Met Eireann definition), 6 days at a 12-day month, 12 game hours at a 1-day month. The threshold is `Environment.daysPerPeriod / 2` days and is measured in game minutes, so a month shorter than 2 days still works.

The dry run that counts is the dry time so far plus the dry time ahead:

- `daysBack`: game days since rain, from the engine's own rain clock (`Weather:getTimeSinceLastRain`). The engine keeps one number, not a day-by-day history: the time since rain, snow or hail last fell (a fall scale above 0.05). It is saved in whole game minutes and sent to a client that joins. `nil` when the clock is unreadable (then only the forecast counts). While rain falls now it reads 0.
- `daysAhead`: game days from now to the first forecast item with a rain scale above 0.1, or to the end of the forecast when it holds no rain. `nil` when the forecast is unreadable (then only the clock counts). It reads the real forecast only; the climate fill is not used.
- `dryDays` (and `dryHours`) is `daysBack + daysAhead`, a fraction of a day. `severity` is 0 at the threshold and 1 at twice the threshold; an engine drought flag on today's or tomorrow's forecast item adds a floor of 0.1 and a 1.2 factor, as before. `source` is always `"forecast"`.

### Two rules the surface keeps

1. **Publish the real surface.** Nothing is advertised that is not built and certified against shipping source.
2. **No silent default on a load-bearing value.** An unreadable field returns `nil` and warns once; it never quietly reads as "dry" or "calm". The one exception is humidity's ruled `0.5` floor, and even that is flagged in the return as `humidityDefaulted`.

## The weather-mode dial

One setting, four positions, admin-only and server-authoritative because it is a shared-world control: one player's choice changes everyone's weather.

| Value | Meaning |
|-------|---------|
| 1 | Real weather only. Opts out of the grounded climate entirely. |
| 2 | Arid |
| 3 | Normal (default) |
| 4 | Wet |

Positions 2/3/4 mean the **real sky leads** and a grounded climate fills only the gaps (short months, past the forecast, no RealisticWeather). There is deliberately no "grounded only" position, because it would make the visible weather lie to the player.

## Core API connections (delegate-when-present, neutral when absent)

- **StateLedger** persists the weather mode when present; own XML fallback (`RealisticFarming_WeatherGuard.xml`) when absent.
- **NetworkSync** syncs the mode to clients, and carries the server-authoritative edit action (`WeatherGuard_SetMode`, admin-gated).
- **SettingsHub** the admin `weatherMode` dial via `registerModule` (`selfPersisted`, since Weather Guard owns its own save).
- **MasterHUD** not required (no overlay of its own).
- **Time Guard** not required. A future per-day forecast cache may ride `subscribeTick("day")` as a read-only subscriber.

## Console commands

```
wgStatus                 Show the mode, the live sky, the measured horizon, and 5 days of forecast reads
wgSetMode <mode>         Set the weather mode: real | arid | normal | wet, or 1-4. Admin only on a
                         server (routed through NetworkSync when present); an invalid argument prints
                         usage and changes nothing. Confirm the new mode with wgStatus.
```

## Where the engine facts come from

FS25 withholds `Weather.lua`, `WeatherForecast.lua` and `Environment.lua` from the SDK dump, the Community LUADOC and FS25-lua-scripting. Every engine read in this mod is therefore certified against code that ships and runs:

- **RealisticWeather** (`Arrow-kb/FS25_RealisticWeather`, cloned locally as `../RealisticWeather-reference`) reimplements and overwrites the withheld classes, so anything it *uses* but never *defines* across its 42 source files is base game.
- **FS25_WeatherForecastHUD** declares no dependencies at all, so it runs against base-game methods with no RealisticWeather involved.

Two facts worth carrying forward:

- **The forecast is engine-synced to clients.** `Weather:sendInitialState` ships the whole `forecastItems` array to a joining client, and `fillWeatherForecast` broadcasts new items to everyone, both via `WeatherAddObjectEvent`. So the forecast getters are safe to read on any peer, and Weather Guard holding no forecast state of its own is the right design rather than a risk.
- **The native horizon is about 9 days, and RealisticWeather does not deepen it.** Confirmed from source (the fill loop runs to `currentMonotonicDay + 9`) and independently from measurement (9.29 to 9.71 days across four savegames carrying 26-36 mods and no RealisticWeather).

The forecast rides its own `WeatherAddObjectEvent`, *not* `WeatherStateEvent` (whose base payload is only `snowHeight` and `timeSinceLastRain`). A consumer should not expect forecast data on the state event.

## Self-test suite

```bash
bash tools/test/run.sh      # syntax + lint + the contract test suite
```

The contract suite locks the pure-logic half: neutral-when-absent returns, the horizon-nil edge, absent-getter fallbacks, mode gating, persistence and sync round-trips, and the read-only fence (a test that calls every getter and asserts the engine state is byte-identical afterwards). `tools/` is excluded from the mod zip.

## Build

```bash
bash build.sh           # build zip only
bash build.sh --deploy  # build and copy to the active mods directory
```
