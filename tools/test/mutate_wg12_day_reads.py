# Issue 12 (option B) and issue 13 (option E) mutation battery: the day reads
# getForecastDayRain, getForecastDayTemperature, getForecastDayHumidity
# (src/WeatherGuard.lua). Rows live in WG-12-day_reads_test.lua; the contract test runs with it.
#
# Each mutation puts one plausible wrong version into the source and must be KILLED by a named
# row. For each: assert the edit LANDED (exact occurrence count), run the suite, record
# KILLED/SURVIVED with the named rows, restore byte-for-byte and PROVE the restore with a hash.
# "DID NOT APPLY" never counts as a kill. KILLED* means killed only by a Lua error: a weak kill,
# a failure.
#
# Not run, and why:
# - the engine's own getDailyForecast and the forecast fill: engine code, mocked in the rows.
# - the in-game values: see the PR body.
#
# Anchors are written with "\n"; in a CRLF file they are matched as "\r\n".
#
# Usage (from the repo root): python3 tools/test/mutate_wg12_day_reads.py [id-prefix ...]
import hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
def p(rel): return os.path.join(ROOT, rel)

WG = "src/WeatherGuard.lua"

def M(mid, old, new, why, n=1): return (mid, WG, [(old, new, n)], why)

MUTATIONS = [
 M("R1-threshold-inclusive",
   "                if rain > WeatherGuard.MIN_RAIN_THRESHOLD then\n                    rainMs = rainMs + (to - from)",
   "                if rain >= WeatherGuard.MIN_RAIN_THRESHOLD then\n                    rainMs = rainMs + (to - from)",
   "a scale of exactly 0.1 counts as rain hours"),
 M("R2-peak-is-last",
   "                if rain > peak then\n                    peak = rain\n                end\n",
   "                peak = rain\n",
   "the day's rain scale is the last item's, not the largest"),
 M("R3-no-clip-at-day-start",
   "    local from = math.max(s, 0)\n",
   "    local from = s\n",
   "an item from the day before counts its whole length"),
 M("R4-no-clip-at-day-end",
   "    local to   = math.min(e, DAY_MS)\n",
   "    local to   = e\n",
   "an item that runs past midnight counts its whole length on both days"),
 M("R5-empty-day-is-a-table",
   "    if coveredMs <= 0 then\n        return nil   -- past the horizon",
   "    if coveredMs < 0 then\n        return nil   -- past the horizon",
   "past the horizon reads as a dry day of zeros"),
 M("R6-unreadable-rain-reads-zero",
   "                local rain = self:_rainScaleOfItem(it)\n                if rain == nil then\n                    return nil\n                end\n                coveredMs",
   "                local rain = self:_rainScaleOfItem(it) or 0\n                coveredMs",
   "an unreadable item quietly reads as dry"),
 M("R7-hours-unit",
   "        rainHours    = rainMs / 3600000,",
   "        rainHours    = rainMs / 60000,",
   "rain hours in minutes"),
 M("R8-negative-day-read",
   "    daysAhead = tonumber(daysAhead) or 0\n    if daysAhead ~= daysAhead or daysAhead < 0 then\n        return nil\n    end\n    daysAhead = math.floor(daysAhead)\n\n    local items = weather.forecastItems",
   "    daysAhead = tonumber(daysAhead) or 0\n    daysAhead = math.floor(daysAhead)\n\n    local items = weather.forecastItems",
   "a negative day is read as a past day"),
 M("T1-sentinel-passes",
   "    local high = isNumber(daily.highTemperature) and daily.highTemperature or nil\n",
   "    local high = daily.highTemperature\n",
   "math.huge reaches the consumer as a high"),
 M("T2-high-low-swapped",
   "    return { high = high, low = low }\n",
   "    return { high = low, low = high }\n",
   "high and low swapped"),
 M("T3-no-horizon-guard",
   "    local horizon = self:getForecastHorizonDays()\n    if horizon ~= nil and daysAhead > horizon then\n        return nil\n    end\n\n    local forecast = weather.forecast\n    if forecast == nil or type(forecast.getDailyForecast) ~= \"function\" then\n        WGLogger.warnOnce(\"dailyForecast\"",
   "    local forecast = weather.forecast\n    if forecast == nil or type(forecast.getDailyForecast) ~= \"function\" then\n        WGLogger.warnOnce(\"dailyForecast\"",
   "past the horizon the engine's extrapolated day is passed on"),
 M("T4-half-covered-day-is-nil",
   "    if high == nil and low == nil then\n        return nil\n    end\n    return { high = high, low = low }",
   "    if high == nil or low == nil then\n        return nil\n    end\n    return { high = high, low = low }",
   "a day with only its high covered loses the high"),
 M("H1-clock-of-now",
   "    local minutes = (target - lastRainEnd) / 60000\n",
   "    local minutes = clockNow\n",
   "the day read uses the rain clock of now"),
 M("H2-month-of-now",
   "        period = tryCall(env, \"getPeriodFromDay\", day)\n    end\n    local row = period ~= nil and WeatherGuard.HUMIDITY_DRY[period] or nil\n    if row == nil then\n        return nil\n    end\n    return dryHumidity(",
   "        period = env.currentVisualPeriod\n    end\n    local row = period ~= nil and WeatherGuard.HUMIDITY_DRY[period] or nil\n    if row == nil then\n        return nil\n    end\n    return dryHumidity(",
   "the day read uses the current month row"),
 M("H3-wrong-hour",
   "    local target = daysAhead * DAY_MS_F + topFraction * DAY_MS_F - nowTime\n",
   "    local target = daysAhead * DAY_MS_F + 0.5 * DAY_MS_F - nowTime\n",
   "the clock is read at noon, not the warmest hour"),
 M("H4-later-rain-counts",
   "            if s > target then\n                break   -- ascending",
   "            if false then\n                break   -- ascending",
   "rain after the warmest hour resets that day's clock"),
 M("H5-rain-start-not-end",
   "                    lastRainEnd = math.max(lastRainEnd, math.min(e, target))\n",
   "                    lastRainEnd = math.max(lastRainEnd, s)\n",
   "the clock counts from the start of the rain, not its end"),
 M("H6-no-saturation-in-rain",
   "    return minutes, covering.season, minutes <= 0\n",
   "    return minutes, covering.season, false\n",
   "rain at the warmest hour reads as a damp dry hour, not saturated"),
 M("H7-no-now-floor",
   "    if target < 0 then\n        target = 0\n    end\n",
   "",
   "today after the warmest hour reads a moment in the past"),
 M("H8-unknown-month-defaults",
   "    if row == nil then\n        return nil\n    end\n    return dryHumidity(dryAt(row, curveTopFraction()",
   "    row = row or WeatherGuard.HUMIDITY_DRY[1]\n    return dryHumidity(dryAt(row, curveTopFraction()",
   "a month with no table row reads a made-up one"),
 M("H9-wrong-table-hour",
   "dryHumidity(dryAt(row, curveTopFraction() * 24), minutes)",
   "dryHumidity(dryAt(row, 12), minutes)",
   "the table is read at noon, not at the warmest hour"),
 M("F1-fill-removed-from-effective-rain",
   "    -- Dry day inside horizon: short-month fill (step 4)\n    return self:_effectiveRainShortMonth(targetDay)\n",
   "    -- Dry day inside horizon: short-month fill (step 4)\n    return { rainScale = 0, isRaining = false, source = \"real\", rainWasFilled = false }\n",
   "per-season readers lose the fill (issue 13: they keep it)"),
 M("F2-day-read-takes-the-fill",
   "    if coveredMs <= 0 then\n        return nil   -- past the horizon, or a gap in the fill\n    end\n",
   "    if coveredMs <= 0 then\n        return nil   -- past the horizon, or a gap in the fill\n    end\n    local eff = self:getEffectiveRain(daysAhead)\n    if eff.rainWasFilled then peak = math.max(peak, eff.rainScale) end\n",
   "the day read takes the climate fill (issue 13: no fill on per-day reads)"),
]

def sha(b): return hashlib.sha256(b).hexdigest()


def run_suite():
    r = subprocess.run(["node", "run-tests.mjs"], cwd=os.path.join(ROOT, "tools", "test"),
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    out = r.stdout + r.stderr
    strip = lambda l: (re.sub(r"\x1b\[[0-9;]*m", "", l).strip()
                       .encode("ascii", "replace").decode("ascii"))
    fails = [strip(l) for l in out.splitlines() if "FAIL" in l and "assertions passed" not in l]
    crashes = [strip(l) for l in out.splitlines() if "Lua error while loading/running" in l]
    return r.returncode, fails, crashes


only = sys.argv[1:]
rc, fails, crashes = run_suite()
if rc != 0:
    print("BASELINE IS NOT GREEN; fix that before trusting any mutation result.")
    for l in fails[:10]:
        print("   " + l)
    sys.exit(2)
print("baseline green")

killed, crashkills, survived, badedit = [], [], [], []

for mid, rel, edits, why in MUTATIONS:
    if only and not any(mid.startswith(o) for o in only):
        continue
    path = p(rel)
    with open(path, "rb") as f:
        original = f.read()
    crlf = b"\r\n" in original
    enc = lambda s: (s.replace("\n", "\r\n") if crlf else s).encode("utf-8")

    ok, mutated = True, original
    for old, new, want in edits:
        ob, nb = enc(old), enc(new)
        n = mutated.count(ob)
        if n != want:
            badedit.append((mid, "anchor matched %dx, expected %d" % (n, want)))
            print("  !! %s: ANCHOR MISMATCH (%d != %d), mutation NOT applied" % (mid, n, want))
            ok = False
            break
        mutated = mutated.replace(ob, nb, want)
    if not ok:
        continue

    with open(path, "wb") as f:
        f.write(mutated)
    with open(path, "rb") as f:
        landed = f.read()
    if landed == original or landed != mutated:
        with open(path, "wb") as f:
            f.write(original)
        badedit.append((mid, "edit did not land"))
        print("  !! %s: EDIT DID NOT LAND" % mid)
        continue

    try:
        rc, fails, crashes = run_suite()
    finally:
        with open(path, "wb") as f:
            f.write(original)
    with open(path, "rb") as f:
        if sha(f.read()) != sha(original):
            print("  !! %s: RESTORE FAILED, stopping" % mid)
            sys.exit(3)

    named = [l for l in fails if l.startswith("FAIL ")]
    if rc != 0:
        killed.append(mid)
        tag = "KILLED  "
        if crashes and not named:
            crashkills.append(mid)
            tag = "KILLED* "
    else:
        survived.append((mid, why))
        tag = "SURVIVED"
    print("  %s %s  [%s]" % (tag, mid, rel))
    print("        (%s)" % why)
    for l in named[:4]:
        print("        " + l[:170])
    for l in crashes[:2]:
        print("        CRASH " + l[:170])

print("\n==== MUTATION RESULT ====")
print("killed   %d (of which %d only by a Lua error, marked KILLED*)" % (len(killed), len(crashkills)))
print("survived %d" % len(survived))
for mid, why in survived:
    print("   SURVIVED %s: %s" % (mid, why))
print("bad edit %d" % len(badedit))
for mid, why in badedit:
    print("   BAD EDIT %s: %s" % (mid, why))
print("all files restored byte-identical (hash-checked per mutation)")
sys.exit(1 if (survived or badedit or crashkills) else 0)
