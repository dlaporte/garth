#!/usr/bin/env python3
"""Runs each candidate model through Garth in the simulator: load, plain chat, two tool calls and (with a vision file) an image.
Usage: verify.py [--phone] [name filter]. The simulator (the booted one, or GARTH_SIM=<udid>) answers whether a model works; an iPhone (GARTH_PHONE=<udid>, unlocked)
adds whether it fits. Files are kept in ~/Library/Caches/garth-verify; results are appended to results-<where>.jsonl."""
import json, os, re, subprocess, sys, time, urllib.request, shutil, threading
HERE = os.path.dirname(os.path.abspath(__file__))
APP = "org.davidlaporte.garth"
CACHE = os.path.expanduser("~/Library/Caches/garth-verify")
KEEP_ACTIVE = "Ternary-Bonsai-2.5-27B-PTQ1_0.gguf"      # the phone is left on this model
LOGS = os.path.join(CACHE, "logs")
PROMPTS = [
    ("chat", "What is the capital of France? Answer in one sentence.", {}),
    ("calc", "What is 48217 multiplied by 3906? Use the calculator.", {}),
    ("units", "How many kilometers is 26.2 miles? Use the unit converter.", {}),
    ("vision", "What number is written in this picture, and what shapes do you see?", {"GARTH_TESTIMAGE": "1"}),
]
LEAK = re.compile(r"<\|[a-z_]+\|>|</?think>|<tool_call>|</?start_of_turn>|\[TOOL_CALLS\]|<\|im_(start|end)\|>|^\s*\{\s*\"name\"", re.I)

def get(url):
    return json.load(urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "curl/8"}), timeout=60))

def resolve(m):
    info = get(f"https://huggingface.co/api/models/{m['repo']}")
    tree = get(f"https://huggingface.co/api/models/{m['repo']}/tree/{info['sha']}")
    ggufs = [f for f in tree if f["path"].endswith(".gguf")]
    main = [f for f in ggufs if "mmproj" not in f["path"].lower() and f["path"].endswith(m["quant"] + ".gguf")]
    if not main: raise SystemExit(f"{m['repo']}: no {m['quant']} file")
    proj = [f for f in ggufs if "mmproj" in f["path"].lower()]
    proj.sort(key=lambda f: (0 if "q8" in f["path"].lower() else 1 if "f16" in f["path"].lower() else 2, f["size"]))
    return info["sha"], main[0], (proj[0] if proj else None), (info.get("gguf") or {}).get("architecture")

def fetch(repo, rev, f):
    dest = os.path.join(CACHE, repo.replace("/", "__") + "__" + os.path.basename(f["path"]))
    if not (os.path.exists(dest) and os.path.getsize(dest) == f["size"]):
        subprocess.run(["/usr/bin/curl", "-sSL", "--fail", "-C", "-", "-o", dest, f"https://huggingface.co/{repo}/resolve/{rev}/{f['path']}"], check=True)
    assert os.path.getsize(dest) == f["size"], dest
    return dest

class Simulator:
    where = "simulator"
    env = {"GARTH_REAL": "1", "GARTH_GPU": "0"}          # its emulated GPU computes garbage
    def __init__(self): self.id = os.environ.get("GARTH_SIM", "booted")
    def data(self): return subprocess.check_output(["xcrun", "simctl", "get_app_container", self.id, APP, "data"], text=True).strip()
    def has(self, name): return os.path.exists(os.path.join(self.data(), "Documents", name))
    def place(self, src, name):
        os.makedirs(os.path.join(self.data(), "Documents"), exist_ok=True); shutil.copyfile(src, os.path.join(self.data(), "Documents", name))
    def remove(self, name, log):
        for f in (name, name[:-5] + ".mmproj.gguf"):
            p = os.path.join(self.data(), "Documents", f)
            if os.path.exists(p): os.remove(p)
    def models(self): return json.load(open(os.path.join(self.data(), "Library/Application Support/Garth/models.json")))
    def crashes(self): return set()
    def start(self, env):
        subprocess.run(["xcrun", "simctl", "terminate", self.id, APP], capture_output=True)
        e = dict(os.environ); e.update({"SIMCTL_CHILD_" + k: v for k, v in env.items()})
        return subprocess.Popen(["xcrun", "simctl", "launch", "--console", self.id, APP], env=e, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    def stop(self): subprocess.run(["xcrun", "simctl", "terminate", self.id, APP], capture_output=True)

class Phone:
    """A connected iPhone. It has to stay unlocked; the app keeps the screen awake itself (GARTH_AWAKE)."""
    where = "iphone"
    env = {"GARTH_AWAKE": "1"}
    def __init__(self): self.id = os.environ["GARTH_PHONE"]
    def ctl(self, *a, **k): return subprocess.run(["xcrun", "devicectl", "device", *a, "--device", self.id], capture_output=True, text=True, **k)
    def files(self, *a): return self.ctl("info", "files", *a).stdout
    def has(self, name): return (" " + name + " ") in self.files("--domain-type", "appDataContainer", "--domain-identifier", APP, "--subdirectory", "Documents").replace("\n", " \n ")
    def place(self, src, name):
        r = self.ctl("copy", "to", "--domain-type", "appDataContainer", "--domain-identifier", APP, "--source", src, "--destination", "Documents/" + name)
        if r.returncode != 0: raise RuntimeError("copy to iPhone failed: " + (r.stderr or r.stdout)[-300:])
    def remove(self, name, log):          # the app deletes the model and its vision file itself
        for _ in range(3):
            launch(self, {"GARTH_DELETE_MODEL": name, "GARTH_MODEL": KEEP_ACTIVE}, r"$^", 12, log)
            if not self.has(name): return
        raise RuntimeError(name + " is still on the iPhone")
    def models(self):
        tmp = os.path.join(CACHE, "models-phone.json")
        if os.path.exists(tmp): os.remove(tmp)
        self.ctl("copy", "from", "--domain-type", "appDataContainer", "--domain-identifier", APP, "--source", "Library/Application Support/Garth/models.json", "--destination", tmp)
        return json.load(open(tmp))
    def crashes(self): return set(re.findall(r"^((?:JetsamEvent|Garth)-\S+\.ips)", self.files("--domain-type", "systemCrashLogs"), re.M))
    def start(self, env):
        return subprocess.Popen(["xcrun", "devicectl", "device", "process", "launch", "--console", "--terminate-existing", "--device", self.id,
                                 "--environment-variables", json.dumps(env), APP], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    def stop(self): pass                  # the next launch replaces it

def launch(t, env, until, timeout, log, retry=True):
    """Launches the app and returns its log lines once one matches `until`, the app exits, or time runs out."""
    p = t.start(env)
    lines, done = [], threading.Event()
    def pump():
        with open(log, "a") as fh:
            for line in p.stdout:
                fh.write(line)
                if "GARTH " in line or "error loading model" in line or "unknown model architecture" in line or "could not be, unlocked" in line or "could not be determined" in line:
                    lines.append(line.rstrip())
                    if re.search(until, line): done.set()
        done.set()
    threading.Thread(target=pump, daemon=True).start()
    hit = done.wait(timeout)
    time.sleep(1)
    t.stop(); p.kill()
    if any("could not be, unlocked" in l for l in lines): raise SystemExit("The iPhone is locked. Unlock it and run again.")
    if any("could not be determined" in l for l in lines) and retry: return launch(t, env, until, timeout, log, retry=False)   # the launch itself misfired
    return lines, hit

def grade(kind, lines, tools_expected):
    reply = [l.split("GARTH reply: ", 1)[1] for l in lines if "GARTH reply: " in l]
    tools = [l.split("GARTH tool ", 1)[1].split(" ")[0] for l in lines if "GARTH tool " in l]      # the name; its arguments follow
    turns = [l for l in lines if "GARTH turn: " in l]
    fails = [l.split("GARTH failed: ", 1)[1] for l in lines if "GARTH failed: " in l]
    final = reply[-1] if reply else ""
    flat = final.replace(",", "").replace(" ", "").replace(" ", "")
    r = {"reply": final[:300], "tools": tools, "turns": len(turns), "error": fails[0] if fails else None}
    tps = [float(x) for l in turns for x in re.findall(r"at ([0-9.]+) tok/s", l)]
    r["tok_s"] = round(max(tps), 1) if tps else None
    leak = bool(LEAK.search(final))
    if fails or not final: ok = False
    elif kind == "chat": ok = "paris" in final.lower() and not leak
    elif kind == "calc": ok = "188335602" in flat and (("calculate" in tools) or not tools_expected) and not leak
    elif kind == "units": ok = bool(re.search(r"42\.1[0-9]|42\.2\b", final)) and (("convert_units" in tools) or not tools_expected) and not leak
    else: ok = "42" in final and not leak
    r["pass"] = ok; r["leak"] = leak
    if kind == "chat": r["needless_tool"] = bool(tools)
    return r

def run(t, m):
    rev, main, proj, arch = resolve(m)
    row = {"name": m["name"], "repo": m["repo"], "revision": rev, "file": os.path.basename(main["path"]), "bytes": main["size"],
           "sha256": (main.get("lfs") or {}).get("oid"), "vision_file": os.path.basename(proj["path"]) if proj else None, "architecture": arch, "where": t.where}
    name = row["file"]; pname = name[:-5] + ".mmproj.gguf"
    ledger = os.path.join(CACHE, f"placed-{t.where}.json")          # files this script put there, in case a run is cut short
    placed = json.load(open(ledger)) if os.path.exists(ledger) else []
    mine = name in placed or not t.has(name)       # any other file already there is the owner's: tested as it is and left alone
    if not mine: row["note"] = "tested the copy already installed, which may come from another provider"
    print(f"== {m['name']}: {name} ({main['size']/1e9:.2f} GB){' + vision' if proj else ''}{'' if mine else ' (already installed)'}", flush=True)
    log = os.path.join(LOGS, f"{t.where}-{name}.log"); open(log, "w").close()
    before = t.crashes()
    try:
        if mine:
            json.dump(sorted(set(placed + [name])), open(ledger, "w"))
            t.place(fetch(m["repo"], rev, main), name)
            if proj: t.place(fetch(m["repo"], rev, proj), pname)
        base = {**t.env, "GARTH_TOOLS": "1", "GARTH_TEMP": "1", "GARTH_MODEL": name, "GARTH_RESTORE": "0",
                **json.loads(os.environ.get("GARTH_VERIFY_ENV", "{}"))}        # e.g. '{"GARTH_TRACE": "1"}' to log raw output
        launch(t, base, r"$^", 8, log)                      # first launch only adds the file to the library
        row["tests"] = {}
        for kind, q, extra in PROMPTS:
            if kind == "vision" and not proj: continue
            if kind in ("calc", "units") and row.get("supports_tools") is False: continue      # its template has no tool support: none are offered
            lines, hit = launch(t, {**base, **extra, "GARTH_ASK": q}, r"GARTH (turn finished|failed: )|error loading model", 900, log)
            loaded = [l for l in lines if "GARTH model " in l and " loaded in " in l]
            if loaded:
                row["loaded"] = name in loaded[0]
                mm = re.search(r"loaded in ([0-9.]+)s, ctx (\d+)", loaded[0]); row["load_s"], row["context"] = float(mm[1]), int(mm[2])
            elif "loaded" not in row:
                row["loaded"] = False; row["load_error"] = next((l for l in lines if "error loading model" in l or "failed: " in l), "no load line")[-200:]
            g = grade(kind, lines, row.get("supports_tools") is not False); g["finished"] = hit
            row["tests"][kind] = g
            mem = [int(x) for l in lines for x in re.findall(r"footprint (\d+) MB", l)]
            if mem: row["footprint_mb"] = max(mem + [row.get("footprint_mb", 0)])
            print(f"   {kind:6} {'PASS' if g['pass'] else 'FAIL'} tools={g['tools']} {g['reply'][:110]!r} {g['error'] or ''}", flush=True)
            if row.get("loaded") is False: break
            if kind == "chat":                               # what the app learned about the model when it loaded
                rec = next((x for x in t.models()["models"] if x["id"] == name), {})
                row["supports_tools"] = rec.get("supportsTools"); row["supports_thinking"] = rec.get("supportsThinking"); row["format"] = rec.get("format")
    finally:
        if mine:
            t.remove(name, log)
            json.dump([p for p in placed if p != name], open(ledger, "w"))
    killed = sorted(t.crashes() - before)
    if killed: row["crash_reports"] = killed; print(f"   crash reports: {killed}", flush=True)
    with open(os.path.join(HERE, f"results-{t.where}.jsonl"), "a") as fh: fh.write(json.dumps(row) + "\n")

if __name__ == "__main__":
    os.makedirs(LOGS, exist_ok=True)
    args = [a for a in sys.argv[1:] if a != "--phone"]
    t = Phone() if "--phone" in sys.argv else Simulator()
    want = args[0].lower() if args else ""
    for m in json.load(open(os.path.join(HERE, "models.json"))):
        if want in m["name"].lower():
            try: run(t, m)
            except Exception as e: print(f"   ERROR {m['name']}: {e}", flush=True)
