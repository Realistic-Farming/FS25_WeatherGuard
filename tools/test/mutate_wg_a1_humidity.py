#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""WG-A1: humidity from a reference climate by month and hour: does the bar catch the wrong fixes?

33 mutants, each a plausible wrong version, and each must send WG-A1-humidity_model_test.lua RED:

  M01  a rain table means wet
  M02  snow gate missing
  M03  hail gate missing
  M04  wet kept at 0.98
  M05  dry air capped at the wet value
  M06  no cap after rain
  M07  the old 480-minute clock
  M08  no rise after rain
  M09  one month's constant changed
  M10  table in calendar order
  M11  no interpolation: the hour before
  M12  after 21:00 holds the 21:00 value
  M13  day time not wrapped
  M14  the whole hour only
  M15  calendar period, not the visual one
  M16  NaN day time accepted
  M17  NaN rain clock accepted
  M18  humidity follows the window again
  M19  wet threshold is any fall at all
  M20  forecast with today's period
  M21  forecast ignores the visual lock
  M22  forecast reads 15:00 only
  M23  forecast forgets the table hours inside
  M24  forecast returns the highest slot
  M25  forecast counts only slots starting that day
  M26  a day filled to the morning counts
  M27  a day of rain only is nil
  M28  forecast without the rain clock
  M29  forecast hail slot is dry
  M30  forecast day not floored
  M31  wgStatus loses the hour
  M32  a mixed day can read above its rain
  M33  any wet slot makes the day wet

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_wg_a1_humidity.py   (--list prints the ids; --only M1,M3 runs some)
"""
import hashlib
import io
import os
import re
import shutil
import subprocess
import sys

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = 'WG-A1-humidity_model_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "WG": os.path.join(ROOT, *['src', 'WeatherGuard.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M01', 'a rain table means wet', 'WG',
     [('    local rain = type(variation.rain) == "table" and variation.rain or {}\n    local limit = WeatherGuard.FALL_SCALE\n    return ', '    local rain = type(variation.rain) == "table" and variation.rain or {}\n    local limit = WeatherGuard.FALL_SCALE\n    return type(variation.rain) == "table" or ', 1)]),
    ('M02', 'snow gate missing', 'WG',
     [('    if isRaining or isSnowing or isHailing then\n', '    if isRaining or isHailing then\n', 1)]),
    ('M03', 'hail gate missing', 'WG',
     [('    if isRaining or isSnowing or isHailing then\n', '    if isRaining or isSnowing then\n', 1)]),
    ('M04', 'wet kept at 0.98', 'WG',
     [('WeatherGuard.HUMIDITY_WET   = 0.90\n', 'WeatherGuard.HUMIDITY_WET   = 0.98\n', 1)]),
    ('M05', 'dry air capped at the wet value', 'WG',
     [('    return math.min(WeatherGuard.HUMIDITY_CAP, percent / 100 + lift)\n', '    return math.min(WeatherGuard.HUMIDITY_WET, percent / 100 + lift)\n', 1)]),
    ('M06', 'no cap after rain', 'WG',
     [('    return math.min(WeatherGuard.HUMIDITY_CAP, percent / 100 + lift)\n', '    return percent / 100 + lift\n', 1)]),
    ('M07', 'the old 480-minute clock', 'WG',
     [('WeatherGuard.HUMIDITY_TAU   = 660\n', 'WeatherGuard.HUMIDITY_TAU   = 480\n', 1)]),
    ('M08', 'no rise after rain', 'WG',
     [('WeatherGuard.HUMIDITY_LIFT  = 0.20\n', 'WeatherGuard.HUMIDITY_LIFT  = 0\n', 1)]),
    ('M09', "one month's constant changed", 'WG',
     [('    { 62, 66, 69, 55, 42, 39, 48, 57 },\n', '    { 62, 66, 79, 55, 42, 39, 48, 57 },\n', 1)]),
    ('M10', 'table in calendar order', 'WG',
     [('    { 68, 70, 73, 61, 49, 45, 55, 62 },\n    { 62, 66, 69, 55, 42, 39, 48, 57 },\n', '    { 62, 66, 69, 55, 42, 39, 48, 57 },\n    { 68, 70, 73, 61, 49, 45, 55, 62 },\n', 1)]),
    ('M11', 'no interpolation: the hour before', 'WG',
     [('    return from + (to - from) * (hour - hours[i]) / (nextHour - hours[i])\n', '    return from\n', 1)]),
    ('M12', 'after 21:00 holds the 21:00 value', 'WG',
     [('    local from, to, nextHour = row[i], row[i + 1] or row[1], hours[i + 1] or 24\n', '    local from, to, nextHour = row[i], row[i + 1] or row[i], hours[i + 1] or 24\n', 1)]),
    ('M13', 'day time not wrapped', 'WG',
     [('    local hour = (env.dayTime / 3600000) % 24\n', '    local hour = env.dayTime / 3600000\n', 1)]),
    ('M14', 'the whole hour only', 'WG',
     [('    local hour = (env.dayTime / 3600000) % 24\n', '    local hour = math.floor(env.dayTime / 3600000) % 24\n', 1)]),
    ('M15', 'calendar period, not the visual one', 'WG',
     [('    local period = env.currentVisualPeriod or env.currentPeriod\n    local row', '    local period = env.currentPeriod\n    local row', 1)]),
    ('M16', 'NaN day time accepted', 'WG',
     [('    if row == nil or not isNumber(env.dayTime) then\n', '    if row == nil or type(env.dayTime) ~= "number" then\n', 1)]),
    ('M17', 'NaN rain clock accepted', 'WG',
     [('    if not isNumber(minutesSinceRain) then\n        return floor("rain clock")\n', '    if type(minutesSinceRain) ~= "number" then\n        return floor("rain clock")\n', 1)]),
    ('M18', 'humidity follows the window again', 'WG',
     [('    return dryHumidity(percent, minutesSinceRain), false\n', '    local lo, hi = tryCall(weather, "getCurrentMinMaxTemperatures")\n    if isNumber(lo) and isNumber(hi) then percent = percent + (hi - lo - 9) * 0.5 end\n    return dryHumidity(percent, minutesSinceRain), false\n', 1)]),
    ('M19', 'wet threshold is any fall at all', 'WG',
     [('WeatherGuard.FALL_SCALE     = 0.05\n', 'WeatherGuard.FALL_SCALE     = 0\n', 1)]),
    ('M20', "forecast with today's period", 'WG',
     [('        period = tryCall(env, "getPeriodFromDay", day)\n', '        period = env.currentPeriod\n', 1)]),
    ('M21', 'forecast ignores the visual lock', 'WG',
     [('    if env.visualPeriodLocked then\n', '    if false then\n', 1)]),
    ('M22', 'forecast reads 15:00 only', 'WG',
     [('                    local low = math.min(dryAt(row, first), dryAt(row, last))\n', '                    local low = dryAt(row, 15)\n', 1)]),
    ('M23', 'forecast forgets the table hours inside', 'WG',
     [('                        if hour > first and hour < last and row[i] < low then\n', '                        if false then\n', 1)]),
    ('M24', 'forecast returns the highest slot', 'WG',
     [('if driest == nil or low < driest then driest = low end', 'if driest == nil or low > driest then driest = low end', 1)]),
    ('M25', 'forecast counts only slots starting that day', 'WG',
     [('            if last > first then\n', '            if last > first and start >= 0 then\n', 1)]),
    ('M26', 'a day filled to the morning counts', 'WG',
     [('    if reach < 15 then\n', '    if reach <= 0 then\n', 1)]),
    ('M27', 'a day of rain only is nil', 'WG',
     [('        return WeatherGuard.HUMIDITY_WET   -- every slot of the day rains, snows or hails\n', '        return nil\n', 1)]),
    ('M28', 'forecast without the rain clock', 'WG',
     [('    local lowest = dryHumidity(driest, minutesSinceRain)\n', '    local lowest = driest / 100\n', 1)]),
    ('M29', 'forecast hail slot is dry', 'WG',
     [('        or (rain.hailfallScale or 0) > limit\n', '', 1)]),
    ('M30', 'forecast day not floored', 'WG',
     [('    daysAhead = math.floor(daysAhead)\n', '', 1)]),
    ('M31', 'wgStatus loses the hour', 'WG',
     [('        hour ~= nil and string.format("%.2f", hour) or "nil"))\n', '        "?"))\n', 1)]),
    ('M32', 'a mixed day can read above its rain', 'WG',
     [('        return math.min(lowest, WeatherGuard.HUMIDITY_WET)\n', '        return lowest\n', 1)]),
    ('M33', 'any wet slot makes the day wet', 'WG',
     [('        return math.min(lowest, WeatherGuard.HUMIDITY_WET)\n', '        return WeatherGuard.HUMIDITY_WET\n', 1)]),
]


def read(path):
    with io.open(path, "r", encoding="utf-8", newline="") as fh:
        return fh.read()


def write(path, s):
    with io.open(path, "w", encoding="utf-8", newline="") as fh:
        fh.write(s)


def digest(path):
    return hashlib.sha256(read(path).encode("utf-8")).hexdigest()[:12]


def run_bar():
    """(passed, failed, crashed, tail). A Lua error on the bar line is a crash."""
    proc = subprocess.run(["node", "run-tests.mjs"] + SELECT, cwd=HERE, capture_output=True, text=True)
    out = re.sub(r"\x1b\[[0-9;]*m", "", (proc.stdout or "") + (proc.stderr or ""))
    m = BAR_RE.search(out)
    if not m:
        return None, None, False, out.strip()[-600:]
    crashed = "error" in m.group(1).lower()
    return int(m.group(2)), int(m.group(3)), crashed, m.group(0)


def apply(src, edits):
    for needle, repl, count in edits:
        n = src.count(needle)
        if n != count:
            crlf = needle.replace("\n", "\r\n")
            if src.count(crlf) != count:
                return None, "needle found %d time(s), expected %d: %r" % (n, count, needle[:60])
            needle, repl = crlf, repl.replace("\n", "\r\n")
        src = src.replace(needle, repl, count)
    return src, ""


def main(argv):
    if "--list" in argv:
        print(" ".join(m[0] for m in MUTATIONS))
        return 0
    only = None
    if "--only" in argv:
        only = set(argv[argv.index("--only") + 1].split(","))
        unknown = only - {m[0] for m in MUTATIONS}
        if unknown:
            print("ABORT: unknown mutant id(s): %s" % ", ".join(sorted(unknown)))
            return 1
    files = sorted(set(FILES.values()))
    stale = [f + ".bak" for f in files if os.path.exists(f + ".bak")]
    if stale:
        print("ABORT: a stale backup exists (an earlier run was killed mid-mutant): %s\n"
              "Restore the source from it (or from git) and delete it first." % ", ".join(stale))
        return 1
    base = {f: digest(f) for f in files}
    p, f, crashed, tail = run_bar()
    if p is None or crashed or f != 0 or p == 0:
        print("ABORT: the bar is not green before mutating.\n" + tail)
        return 1
    print("baseline        : %d passed, %d failed\n" % (p, f))

    killed, survived, unapplied = 0, [], []
    for mid, name, key, edits in MUTATIONS:
        if only is not None and mid not in only:
            continue
        label = "%s %s" % (mid, name)
        path = FILES[key]
        base_src = read(path)
        mutated, why = apply(base_src, edits)
        if mutated is None or mutated == base_src:
            unapplied.append(label)
            print("  %-48s MUTATION DID NOT APPLY (%s)" % (label, why or "no change"))
            continue
        shutil.copyfile(path, path + ".bak")
        try:
            write(path, mutated)
            mp, mf, mcrash, mtail = run_bar()
        finally:
            shutil.copyfile(path + ".bak", path)
            os.remove(path + ".bak")
        if mf is None:
            print("  %-48s DID NOT RUN\n%s" % (label, mtail))
            survived.append(label)
        elif mcrash:
            killed += 1
            print("  %-48s KILLED (the bar crashed: %s)" % (label, mtail))
        elif mf > 0:
            killed += 1
            print("  %-48s KILLED (%d red)" % (label, mf))
        else:
            survived.append(label)
            print("  %-48s SURVIVED" % label)

    if any(digest(f) != base[f] for f in files):
        print("\nRESULT: restore FAILED, a file is not byte-identical.")
        return 1
    p2, f2, c2, _ = run_bar()
    print("\nafter restore   : %d passed, %d failed (sources byte-identical)" % (p2, f2))
    if c2 or f2 != 0 or p2 != p:
        print("RESULT: the bar is not green again after restore.")
        return 1
    if unapplied or survived:
        print("RESULT: %d killed, %d SURVIVED, %d unapplied.%s%s" % (
            killed, len(survived), len(unapplied),
            (" Survived: " + "; ".join(survived) + ".") if survived else "",
            (" Not applied (a red result would be unattributable): " + "; ".join(unapplied) + ".") if unapplied else ""))
        return 1
    print("RESULT: %d killed, 0 survived, 0 unapplied." % killed)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
