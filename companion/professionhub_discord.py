"""ProfessionHub Discord companion: keeps the guild's board up to date in a Discord channel through a webhook.

It reads ProfessionHub's saved data (WTF/Account/*/SavedVariables/ProfessionHub.lua), which the game writes on
/reload, logout and exit, and keeps these messages in one channel up to date (edited in place, never re-posted):
  - the board: open crafting requests and the guild bank's needs; rebuilt hourly so expired requests drop off
  - who can craft: one message per profession, recipe -> guildmates who know it (split when long)

Decided 2026-12-14: a webhook board (no bot account, no commands), Python standard library only.
Idea from Guild Forge's Discord companion (Unlicense); the code here is ProfessionHub's own (GPL v3).

  python professionhub_discord.py            watch the saved file and update Discord when it changes
  python professionhub_discord.py --once     update once and exit
  python professionhub_discord.py --dry-run  print the messages instead of sending them

Settings: config.json next to this file (see config.example.json). The webhook URL can also come from the
PROFESSIONHUB_WEBHOOK environment variable. Keep the URL private: anyone who has it can post in that channel.
"""
import argparse
import glob
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
CONFIG_PATH = os.path.join(HERE, "config.json")
STATE_PATH = os.path.join(HERE, "state.json")
USER_AGENT = "DiscordBot (https://github.com/professionhub, 0.1)"

PROFESSIONS = {164: "Blacksmithing", 165: "Leatherworking", 171: "Alchemy", 197: "Tailoring", 202: "Engineering",
               333: "Enchanting", 186: "Mining", 182: "Herbalism", 393: "Skinning", 185: "Cooking", 129: "First Aid",
               356: "Fishing", 755: "Jewelcrafting", 773: "Inscription"}
NO_RECIPES = {182, 356, 393}            # gathering: their "recipes" are rank spells
COLOUR = 0xD8AA55
DESC_LIMIT, MESSAGE_LIMIT = 4000, 5800  # Discord: 4096 per embed description, 6000 per message


# ---------------------------------------------------------------------------
# Reading SavedVariables: a small parser for the Lua tables the game writes
# ---------------------------------------------------------------------------
class LuaParser:
    def __init__(self, text):
        self.s, self.i = text, 0

    def ws(self):
        s, n = self.s, len(self.s)
        while self.i < n:
            c = s[self.i]
            if c in " \t\r\n,;":
                self.i += 1
            elif s.startswith("--", self.i):
                end = s.find("\n", self.i)
                self.i = n if end < 0 else end + 1
            else:
                break

    def value(self):
        self.ws()
        s = self.s
        c = s[self.i]
        if c == "{":
            return self.table()
        if c == '"':
            return self.string()
        for word, val in (("true", True), ("false", False), ("nil", None)):
            if s.startswith(word, self.i):
                self.i += len(word)
                return val
        j = self.i
        while j < len(s) and s[j] in "0123456789+-.eExXabcdefABCDEF":
            j += 1
        text = s[self.i:j]
        self.i = j
        try:
            return int(text, 0)
        except ValueError:
            return float(text)

    def string(self):
        s, out = self.s, []
        self.i += 1
        while True:
            c = s[self.i]
            if c == '"':
                self.i += 1
                return "".join(out)
            if c == "\\":
                nxt = s[self.i + 1]
                if nxt.isdigit():
                    j = self.i + 1
                    while j < self.i + 4 and s[j].isdigit():
                        j += 1
                    out.append(chr(int(s[self.i + 1:j])))
                    self.i = j
                    continue
                out.append({"n": "\n", "t": "\t", "r": "\r"}.get(nxt, nxt))
                self.i += 2
                continue
            out.append(c)
            self.i += 1

    def table(self):
        self.i += 1
        out, n = {}, 0
        while True:
            self.ws()
            if self.s[self.i] == "}":
                self.i += 1
                return out
            if self.s[self.i] == "[":
                self.i += 1
                key = self.value()
                self.ws()
                self.i += 1                         # ]
                self.ws()
                self.i += 1                         # =
                out[key] = self.value()
            else:
                n += 1
                out[n] = self.value()

    def assignments(self):
        out = {}
        while True:
            self.ws()
            if self.i >= len(self.s):
                return out
            j = self.i
            while self.s[j] not in " =":
                j += 1
            name = self.s[self.i:j]
            self.i = self.s.index("=", j) + 1
            out[name] = self.value()


def read_saved(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return LuaParser(f.read()).assignments().get("ProfessionHubDB") or {}


def find_files(wow_dir, account=""):
    pattern = os.path.join(wow_dir, "WTF", "Account", account or "*", "SavedVariables", "ProfessionHub.lua")
    return sorted(glob.glob(pattern))


# ---------------------------------------------------------------------------
# One guild's view, merged over every account's saved file (newest rev wins)
# ---------------------------------------------------------------------------
def b36list(text):
    return [int(x, 36) for x in (text or "").split(",") if x]


def newer(a, b):
    return b if a is None or (b or {}).get("rev", 0) > (a or {}).get("rev", 0) else a


class Guild:
    def __init__(self, key):
        self.key = key
        self.chars, self.requests = {}, {}
        self.bank, self.stock, self.config = None, None, None
        self.names, self.item_names = {}, {}

    def days(self):
        return int((self.config or {}).get("days") or 3)


def load(files, wanted=""):
    guilds = {}
    for path in files:
        db = read_saved(path)
        for key, g in (db.get("guilds") or {}).items():
            gd = guilds.setdefault(key, Guild(key))
            for guid, m in (g.get("members") or {}).items():
                gd.chars[guid] = newer(gd.chars.get(guid), m)
            for guid, doc in (g.get("requests") or {}).items():
                gd.requests[guid] = newer(gd.requests.get(guid), doc)
            gd.bank = newer(gd.bank, g.get("bank"))
            gd.stock = newer(gd.stock, g.get("stock"))
            gd.config = newer(gd.config, g.get("config"))
        for guid, c in (db.get("chars") or {}).items():         # the account's own characters
            if c.get("guild") in guilds:
                g = guilds[c["guild"]]
                g.chars[guid] = newer(g.chars.get(guid), c)
        for g in guilds.values():
            g.names.update(db.get("names") or {})
            g.item_names.update(db.get("itemNames") or {})
    if not guilds:
        return None
    if wanted:
        return guilds.get(wanted)
    return max(guilds.values(), key=lambda g: len(g.chars))     # the guild we know most about


# ---------------------------------------------------------------------------
# Messages
# ---------------------------------------------------------------------------
def recipe_name(g, rid):
    return g.names.get(rid) or "Recipe #%d" % rid


def char_name(g, guid):
    c = g.chars.get(guid)
    return (c or {}).get("name") or "?"


def fit(lines, limit=DESC_LIMIT):
    out, used = [], 0
    for i, line in enumerate(lines):
        if used + len(line) + 1 > limit - 40:
            out.append("…and %d more" % (len(lines) - i))
            break
        out.append(line)
        used += len(line) + 1
    return "\n".join(out)


def board(g, now, data_at=None):
    reqs = []
    limit = g.days() * 86400
    for guid, doc in g.requests.items():
        poster = doc.get("name") or char_name(g, guid)
        for e in (doc.get("list") or {}).values():
            if now - e.get("t", 0) <= limit:
                reqs.append((e.get("t", 0), poster, e))
    reqs.sort(key=lambda r: -r[0])
    lines = []
    for t, poster, e in reqs:
        prof = PROFESSIONS.get(e.get("line"), "")
        line = "**%d× %s** — %s · <t:%d:R>%s" % (e.get("qty", 1), recipe_name(g, e["recipe"]), poster, t,
                                                (" · " + prof) if prof else "")
        if e.get("taken"):
            line += " · taken by **%s**" % e["taken"]
        if e.get("note"):
            line += "\n> " + e["note"]
        lines.append(line)
    requests_embed = {"title": "Open crafting requests (%d)" % len(reqs), "colour": COLOUR,
                      "description": fit(lines) if lines else "No open requests. Post one in game: minimap bag icon → Requests → New request."}

    needs = (g.bank or {}).get("needs") or {}
    counts = (g.stock or {}).get("counts") or {}
    rows, accepted = [], {}
    for iid, n in needs.items():
        have, want = counts.get(iid), n.get("want", 0) or 0
        name = g.item_names.get(iid) or "Item #%d" % iid
        if want > 0:
            rows.append(((have or 0) >= want, name, have, want, n.get("note")))
        else:  # accepted, no target: grouped by its category, with the bank's count when it holds some
            accepted.setdefault(n.get("note") or "Other", []).append(name + (" (%d)" % have if have else ""))
    rows.sort(key=lambda r: (r[0], r[1]))
    lines = []
    for done, name, have, want, note in rows:
        mark = "✅" if done else "🔸"
        line = "%s %s — **%s** / %d" % (mark, name, "?" if have is None else have, want)
        if note:
            line += " · " + note
        lines.append(line)
    if accepted:
        lines.append("%s**Also accepted** (bank count in brackets):" % ("\n" if rows else ""))
        for cat in sorted(accepted):
            lines.append("**%s:** %s" % (cat, ", ".join(sorted(accepted[cat]))))
    stock = g.stock or {}
    if stock.get("at"):
        lines.append("\n_Bank counted by %s <t:%d:R>_" % (stock.get("by") or "?", stock["at"]))
    count = sum(len(v) for v in accepted.values())
    title = " · ".join(t for t in ("Guild bank", "%d needed" % len(rows) if rows else "",
                                     "%d accepted" % count if count else "") if t)
    if not rows and not count:
        title = "Guild bank needs (0)"
    bank_embed = {"title": title, "colour": COLOUR,
                  "description": fit(lines) if rows or accepted else "Nothing listed. Officers add items in game: Guild window → Bank needs."}
    return {"key": "board", "embeds": [requests_embed, bank_embed],
            "content": "**%s** — guild board · data from <t:%d:R>" % (g.key, data_at or now)}


def crafts(g):
    by_line = {}
    for guid, c in g.chars.items():
        for line, text in (c.get("known") or {}).items():
            if line in NO_RECIPES:
                continue
            for rid in b36list(text):
                by_line.setdefault(line, {}).setdefault(rid, set()).add(c.get("name") or "?")
    messages = []
    for line in sorted(by_line, key=lambda l: PROFESSIONS.get(l, str(l))):
        prof = PROFESSIONS.get(line, "Profession %d" % line)
        recipes = sorted(by_line[line].items(), key=lambda kv: recipe_name(g, kv[0]).lower())
        lines = ["%s — %s" % (recipe_name(g, rid), ", ".join(sorted(who))) for rid, who in recipes]
        # Split into embeds of <= DESC_LIMIT and messages of <= MESSAGE_LIMIT characters.
        chunks, cur = [], []
        for ln in lines:
            if sum(len(x) + 1 for x in cur) + len(ln) + 1 > DESC_LIMIT:
                chunks.append(cur)
                cur = []
            cur.append(ln)
        if cur:
            chunks.append(cur)
        part, embeds, size = 1, [], 0
        for i, ch in enumerate(chunks):
            text = "\n".join(ch)
            if embeds and size + len(text) > MESSAGE_LIMIT:
                messages.append({"key": "crafts:%d:%d" % (line, part), "embeds": embeds})
                part, embeds, size = part + 1, [], 0
            title = "%s — who can craft (%d recipes)" % (prof, len(lines)) if i == 0 else "%s (continued)" % prof
            embeds.append({"title": title, "colour": COLOUR, "description": text})
            size += len(text) + len(title)
        messages.append({"key": "crafts:%d:%d" % (line, part), "embeds": embeds})
    return messages


def build(g, settings, now=None, data_at=None):
    now = int(now or time.time())
    msgs = [board(g, now, int(data_at) if data_at else None)]
    if settings.get("crafts", True):
        msgs.extend(crafts(g))
    return msgs


# ---------------------------------------------------------------------------
# Discord webhook: post once, then edit the same messages
# ---------------------------------------------------------------------------
def call(method, url, body=None):
    data = json.dumps(body).encode() if body is not None else None
    for _ in range(5):
        req = urllib.request.Request(url, data=data, method=method,
                                     headers={"Content-Type": "application/json", "User-Agent": USER_AGENT})
        try:
            with urllib.request.urlopen(req, timeout=20) as resp:
                text = resp.read().decode() or "{}"
                return resp.status, json.loads(text) if text.strip().startswith("{") else {}
        except urllib.error.HTTPError as e:
            if e.code == 429:                                   # rate limited: wait as long as Discord asks
                try:
                    wait = float(json.loads(e.read().decode()).get("retry_after", 1))
                except ValueError:
                    wait = 2
                time.sleep(min(wait, 30) + 0.2)
                continue
            return e.code, {}
    return 429, {}


def payload(msg):
    body = {"embeds": [{"title": e["title"][:256], "description": e["description"], "color": e["colour"]}
                       for e in msg["embeds"]][:10], "allowed_mentions": {"parse": []}}
    body["content"] = msg.get("content", "")
    return body


def sync(webhook, msgs, state):
    """Edit the messages we posted before, post new ones, delete ones that are gone. Returns what changed."""
    changed = []
    wanted = {m["key"] for m in msgs}
    for msg in msgs:
        body = payload(msg)
        digest = hashlib.sha1(json.dumps(body["embeds"], sort_keys=True).encode()).hexdigest()
        known = state.get(msg["key"])
        if known and known.get("hash") == digest and msg["key"] != "board":
            continue
        if known:
            status, _ = call("PATCH", "%s/messages/%s" % (webhook, known["id"]), body)
            if status == 200:
                state[msg["key"]] = {"id": known["id"], "hash": digest}
                changed.append("edited " + msg["key"])
                continue
            if status != 404:
                changed.append("could not edit %s (HTTP %d)" % (msg["key"], status))
                continue
        status, data = call("POST", webhook + "?wait=true", body)
        if status == 200 and data.get("id"):
            state[msg["key"]] = {"id": data["id"], "hash": digest}
            changed.append("posted " + msg["key"])
        else:
            changed.append("could not post %s (HTTP %d)" % (msg["key"], status))
    for key in [k for k in state if k not in wanted]:
        call("DELETE", "%s/messages/%s" % (webhook, state[key]["id"]))
        del state[key]
        changed.append("deleted " + key)
    return changed


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
def load_json(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--once", action="store_true", help="update once and exit")
    ap.add_argument("--dry-run", action="store_true", help="print the messages, send nothing")
    ap.add_argument("--file", help="read this ProfessionHub.lua instead of searching the WoW folder")
    ap.add_argument("--config", default=CONFIG_PATH)
    args = ap.parse_args(argv)
    if sys.stdout is None:  # started without a window (pythonw): write what it would print to a log next to the script
        log = open(os.path.join(HERE, "companion.log"), "a", encoding="utf-8", buffering=1)
        sys.stdout = sys.stderr = log
        print(time.strftime("%Y-%m-%d %H:%M:%S"), "started")
    elif hasattr(sys.stdout, "reconfigure"):                    # Windows consoles default to a code page
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")

    settings = load_json(args.config, {})
    webhook = os.environ.get("PROFESSIONHUB_WEBHOOK") or settings.get("webhook_url", "")
    files = [args.file] if args.file else find_files(settings.get("wow_dir", r"C:\Program Files (x86)\World of Warcraft\_forever_"),
                                                     settings.get("account", ""))
    if not files:
        sys.exit("No ProfessionHub.lua found. Set wow_dir in config.json to your _forever_ folder.")
    if not webhook and not args.dry_run:
        sys.exit("Set webhook_url in config.json (or PROFESSIONHUB_WEBHOOK). See README.md.")
    webhook = webhook.split("?")[0].rstrip("/")

    state = load_json(STATE_PATH, {})
    last, built = None, 0
    while True:
        try:
            stamp = max(os.path.getmtime(p) for p in files)
            # New saved data, or an hour since the last build: expired requests drop off even while nobody plays.
            # Messages whose embeds didn't change are not edited (sync compares a digest).
            if stamp != last or time.time() - built >= 3600:
                g = load(files, settings.get("guild", ""))
                if not g:
                    print("No guild data yet: log in with a guild character and /reload once.")
                else:
                    msgs = build(g, settings, data_at=stamp)
                    if args.dry_run:
                        for m in msgs:
                            print("=== %s ===" % m["key"])
                            if m.get("content"):
                                print(m["content"])
                            for e in m["embeds"]:
                                print("## " + e["title"])
                                print(e["description"])
                        return
                    done = sync(webhook, msgs, state)
                    with open(STATE_PATH, "w", encoding="utf-8") as f:
                        json.dump(state, f, indent=1)
                    print(time.strftime("%H:%M:%S"), "; ".join(done) or "nothing changed")
                last, built = stamp, time.time()
        except Exception as e:  # e.g. no network yet at Windows login: keep running and try again next round
            if args.once or args.dry_run:
                raise
            print(time.strftime("%H:%M:%S"), "error, retrying:", e)
        if args.once:
            return
        time.sleep(max(15, int(settings.get("interval", 60))))


if __name__ == "__main__":
    main()
