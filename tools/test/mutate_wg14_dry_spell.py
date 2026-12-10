# Issue 14 mutation battery: the dry-spell outlook (src/weather/DroughtScanner.lua) and
# WeatherGuard:_dryMinutesAhead (src/WeatherGuard.lua). Rows live in WG-14-dry_spell_test.lua.
# Each mutation puts one plausible wrong version into the source and must be KILLED by a named
# row; the anchor must match exactly once; the file is restored and hash-checked after each.
# KILLED* means killed only by a Lua error: a weak kill, counted as a failure.
# Usage (from the repo root): python3 tools/test/mutate_wg14_dry_spell.py [id-prefix ...]
import hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
def p(rel): return os.path.join(ROOT, rel)

WG = "src/WeatherGuard.lua"
DS = "src/weather/DroughtScanner.lua"

def M(mid, old, new, why, n=1): return (mid, WG, [(old, new, n)], why)
def D(mid, old, new, why, n=1): return (mid, DS, [(old, new, n)], why)

MUTATIONS = [
 D("S1-threshold-ignores-month",
   "    local thresholdMin = dpm * 0.5 * MIN_PER_DAY\n",
   "    local thresholdMin = 30 * 0.5 * MIN_PER_DAY\n",
   "the threshold is 15 days at every month length"),
 D("S2-threshold-whole-month",
   "    local thresholdMin = dpm * 0.5 * MIN_PER_DAY\n",
   "    local thresholdMin = dpm * 1.0 * MIN_PER_DAY\n",
   "a spell is a whole month, not half"),
 D("S3-threshold-exclusive",
   "    if dryMin >= thresholdMin then\n",
   "    if dryMin > thresholdMin then\n",
   "exactly half a month is not a spell"),
 D("S4-back-dropped",
   "    local dryMin = (aheadMin or 0) + (backMin or 0)\n",
   "    local dryMin = (aheadMin or 0)\n",
   "the engine's rain clock is not counted (the old forward-only outlook)"),
 D("S5-ahead-dropped",
   "    local dryMin = (aheadMin or 0) + (backMin or 0)\n",
   "    local dryMin = (backMin or 0)\n",
   "the dry forecast is not counted"),
 D("S6-clock-in-hours-as-minutes",
   "    local dryMin = (aheadMin or 0) + (backMin or 0)\n",
   "    local dryMin = (aheadMin or 0) + (backMin or 0) * 60\n",
   "the clock is read in the wrong unit"),
 D("S7-bad-clock-reads-zero-and-hides-nil",
   "            backMin = v\n        end\n",
   "            backMin = v\n        else\n            backMin = 0\n        end\n",
   "an unreadable clock reads as a back value of 0 instead of nil"),
 D("S8-negative-clock-accepted",
   "v == v and v >= 0 and v < math.huge",
   "v == v and v < math.huge",
   "a negative clock shortens the run"),
 D("S9-no-month-guard",
   "    if type(dpm) ~= \"number\" or dpm ~= dpm or dpm <= 0 or dpm == math.huge then\n        return neutral()\n    end\n",
   "    dpm = dpm or 1\n",
   "a missing month length reads as 1 day"),
 D("S10-severity-unscaled",
   "        severity = clamp((dryMin - thresholdMin) / thresholdMin, 0, 1)\n",
   "        severity = clamp((dryMin - thresholdMin) / (15 * MIN_PER_DAY), 0, 1)\n",
   "severity scaled by 15 days at every month length"),
 D("S11-boost-removed",
   "        severity = math.min(1.0, severity * 1.2)\n",
   "        severity = severity\n",
   "the engine drought flag no longer boosts a spell"),
 D("S12-days-in-hours",
   "        dryDays = dryMin / MIN_PER_DAY,\n",
   "        dryDays = dryMin / 60,\n",
   "dryDays reported in hours"),
 D("S13-source-blend",
   "        source = \"forecast\",\n    }\nend",
   "        source = \"blend\",\n    }\nend",
   "the old climate-fill label comes back"),
 D("S14-stale-clock-while-raining",
   "    if aheadMin == 0 and endsInRain then\n        backMin = 0\n    end\n",
   "",
   "a stale clock is kept while it rains now"),
 D("S15-unreadable-forecast-hides-clock",
   "    if aheadMin == nil and backMin == nil then\n        return neutral()\n    end\n",
   "    if aheadMin == nil then\n        return neutral()\n    end\n",
   "an unreadable forecast hides a long dry clock"),
 M("A1-threshold-inclusive",
   "                if rain > WeatherGuard.MIN_RAIN_THRESHOLD then\n                    return math.max(0, s) / 60000, true",
   "                if rain >= WeatherGuard.MIN_RAIN_THRESHOLD then\n                    return math.max(0, s) / 60000, true",
   "a scale of exactly 0.1 ends the dry run"),
 M("A2-rain-start-not-end",
   "                    return math.max(0, s) / 60000, true",
   "                    return math.max(0, e) / 60000, true",
   "the dry run ends where the rain item ends"),
 M("A3-past-item-counts",
   "            if e > 0 then\n                local rain = self:_rainScaleOfItem(it)\n                if rain == nil then\n                    return nil\n                end\n                if rain > WeatherGuard.MIN_RAIN_THRESHOLD then\n                    return math.max(0, s)",
   "            if e > -1e12 then\n                local rain = self:_rainScaleOfItem(it)\n                if rain == nil then\n                    return nil\n                end\n                if rain > WeatherGuard.MIN_RAIN_THRESHOLD then\n                    return math.max(0, s)",
   "a rain item that is already over ends the run at 0"),
 M("A4-unreadable-rain-reads-dry",
   "                local rain = self:_rainScaleOfItem(it)\n                if rain == nil then\n                    return nil\n                end\n                if rain > WeatherGuard.MIN_RAIN_THRESHOLD then\n                    return math.max(0, s)",
   "                local rain = self:_rainScaleOfItem(it) or 0\n                if rain > WeatherGuard.MIN_RAIN_THRESHOLD then\n                    return math.max(0, s)",
   "an unreadable item quietly reads as dry"),
 M("A5-no-now-offset",
   "    local dryEnd  = 0   -- ms from now where the dry run reaches\n    for _, it in ipairs(items) do\n        if type(it) == \"table\" and type(it.startDay) == \"number\"\n            and type(it.startDayTime) == \"number\" then\n            local s = (it.startDay - today) * DAY_MS_F + it.startDayTime - nowTime",
   "    local dryEnd  = 0   -- ms from now where the dry run reaches\n    for _, it in ipairs(items) do\n        if type(it) == \"table\" and type(it.startDay) == \"number\"\n            and type(it.startDayTime) == \"number\" then\n            local s = (it.startDay - today) * DAY_MS_F + it.startDayTime",
   "the time of day is not subtracted: today's run is read from 00:00"),
 M("A6-run-ends-at-last-start",
   "                dryEnd = math.max(dryEnd, e)\n",
   "                dryEnd = math.max(dryEnd, s)\n",
   "with no rain ahead, the run ends at the last item's start, not its end"),
 M("A7-minutes-as-ms",
   "    return dryEnd / 60000, false\n",
   "    return dryEnd / 1000, false\n",
   "the no-rain return in the wrong unit"),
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
