# WG-T5 and WG-T7 mutation battery: the core-service bind in src/WeatherGuard.lua (_bindBedrock)
# keeps one flag per service and the SettingsHub row has a read callback. Rows live in
# WG-T5T7-bind_test.lua.
#
# Each mutation restores one piece of the defect (or a plausible wrong fix) and must be KILLED by a
# named row. The edit must land (exact occurrence count), the suite runs, then the file is restored
# byte for byte and the restore is hash-proved. "ANCHOR MISMATCH" never counts as a kill.
# KILLED* means killed only by a Lua error: a weak kill, a failure.
#
# Usage (from the repo root): python3 tools/test/mutate_WG_T5T7_bind.py [id-prefix ...]
import hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
def p(rel): return os.path.join(ROOT, rel)

WG = "src/WeatherGuard.lua"

MUTATIONS = [
 ("B1-bound-on-any-service", WG,
  [("    if self.ledgerBound and self.networkSyncBound and self.settingsHubBound then\n        self.bedrockBound = true\n",
    "    if self.ledgerBound or self.networkSyncBound or self.settingsHubBound then\n        self.bedrockBound = true\n", 1)],
  "the original defect: the first service to bind ends the retries"),
 ("B2-ignore-sync-in-done", WG,
  [("    if self.ledgerBound and self.networkSyncBound and self.settingsHubBound then\n",
    "    if self.ledgerBound and self.settingsHubBound then\n", 1)],
  "done without the sync service"),
 ("B3-ignore-hub-in-done", WG,
  [("    if self.ledgerBound and self.networkSyncBound and self.settingsHubBound then\n",
    "    if self.ledgerBound and self.networkSyncBound then\n", 1)],
  "done without the hub"),
 ("B4-never-done", WG,
  [("    if self.ledgerBound and self.networkSyncBound and self.settingsHubBound then\n        self.bedrockBound = true\n",
    "    if false then\n        self.bedrockBound = true\n", 1)],
  "the retry never stops"),
 ("B5-ledger-guard-dropped", WG,
  [("    if ledger ~= nil and not self.ledgerBound then\n", "    if ledger ~= nil then\n", 1)],
  "the ledger registers on every retry"),
 ("B6-sync-guard-dropped", WG,
  [("    if ns ~= nil and not self.networkSyncBound then\n", "    if ns ~= nil then\n", 1)],
  "the sync service registers on every retry"),
 ("B7-hub-guard-dropped", WG,
  [("    if hub ~= nil and not self.settingsHubBound then\n", "    if hub ~= nil then\n", 1)],
  "the hub registers on every retry"),
 ("B8-hub-flag-never-set", WG,
  [("        self.settingsHubBound = true\n", "", 1)],
  "the hub flag is never set"),
 ("B9-ledger-flag-never-set", WG,
  [("        self.ledgerBound = true\n", "", 1)],
  "the ledger flag is never set"),
 ("B10-sync-flag-never-set", WG,
  [("        self.networkSyncBound = true\n", "", 1)],
  "the sync flag is never set"),
 ("D1-delete-keeps-hub-flag", WG,
  [("    self.bedrockBound   = false\n    self.ledgerBound      = false\n    self.networkSyncBound = false\n    self.settingsHubBound = false\n", "    self.bedrockBound   = false\n    self.ledgerBound      = false\n    self.networkSyncBound = false\n", 1)],
  "a second mission never registers the hub again"),
 ("D2-delete-keeps-ledger-flag", WG,
  [("    self.bedrockBound   = false\n    self.ledgerBound      = false\n", "    self.bedrockBound   = false\n", 1)],
  "a second mission never registers the ledger again"),
 ("R1-read-dropped", WG,
  [("            read = function(key)\n                if key == \"weatherMode\" then\n                    return self.weatherMode\n                end\n            end,\n", "", 1)],
  "WG-T5: the row shows the default until changed"),
 ("R2-read-returns-default", WG,
  [("                    return self.weatherMode\n                end\n            end,\n            onChange",
    "                    return WeatherGuard.MODE_DEFAULT\n                end\n            end,\n            onChange", 1)],
  "the row always shows the default"),
 ("R3-read-answers-every-key", WG,
  [("                if key == \"weatherMode\" then\n                    return self.weatherMode\n                end\n            end,\n            onChange",
    "                if true then\n                    return self.weatherMode\n                end\n            end,\n            onChange", 1)],
  "the callback answers for a key it does not own"),
 ("R4-read-off-by-one", WG,
  [("                    return self.weatherMode\n                end\n            end,\n            onChange",
    "                    return self.weatherMode - 1\n                end\n            end,\n            onChange", 1)],
  "the row shows a wrong mode"),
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
