"""A fake guild for ProfessionHub sync tests: several clients (one Lua 5.1 runtime each, via lupa) on one GUILD channel
with latency, one virtual clock and one guild roster. Used by sync_test.py and guild_test.py."""
import heapq
import itertools
import os
import random
import sys

from lupa import lua51

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from run import ADDON, ROOT, toc_files  # noqa: E402

GUILD = "Test Guild"
clock = {"now": 1000.0}
timers = []                      # (due, seq, client, fn)
seq = itertools.count()
clients = []                     # every Client, online or not
channel_log = []
roster = []                      # (name, guid, rank): the fake guild roster every client reads
online_names = set()             # names shown online in the roster
surnames = {}                    # name -> realm suffix: Forever shows "Mirel Duskmoor" in the roster and as sender,
                                 # while UnitName("player") (the addon's character name) is just "Mirel"


def full_name(n):
    return n + " " + surnames[n] if n in surnames else n


def rank_of(name):
    for n, g, r in roster:
        if n == name:
            return r
    return 4


def roster_info(i):
    if not 0 < i <= len(roster):
        return (None,)
    n, g, r = roster[i - 1]
    if not g:
        return (n,)
    return (full_name(n) + "-Testrealm", "Rank", r, 60, "Shaman", "Zone", "", "", n in online_names) + (None,) * 7 + (g,)


class Client:
    def __init__(self, name, chars, hidden_sender=False):
        self.name, self.hidden_sender = name, hidden_sender
        lua = self.lua = lua51.LuaRuntime(unpack_returned_tuples=True)
        lua.execute(open(os.path.join(ROOT, "tools", "offline", "stubs.lua"), encoding="utf-8").read())
        g = lua.globals()
        g.OFFLINE.guid, g.OFFLINE.name, g.OFFLINE.faction = chars[0]["guid"], name, "Horde"
        g.IsInGuild = lambda: True
        g.GetGuildInfo = lambda unit: (GUILD, "Rank", rank_of(chars[0]["name"]), None)
        g.GetTime = lambda: clock["now"]
        g.GetServerTime = lambda: int(clock["now"])
        g.issecretvalue = lambda v: False
        g.GetNumGuildMembers = lambda: len(roster)
        g.GetGuildRosterInfo = lambda i: roster_info(i)
        g.Ambiguate = lambda n, mode: n.split("-")[0]
        g.C_Timer.After = lambda delay, fn: heapq.heappush(timers, (clock["now"] + delay, next(seq), self, fn))
        ns = self.ph = lua.table()
        loader = lua.eval("function(src, name, ns) local f = assert(loadstring(src, '@' .. name)); return f('ProfessionHub', ns) end")
        for rel in toc_files():
            loader(open(os.path.join(ADDON, rel), encoding="utf-8").read(), rel, ns)
        lua.execute("local PH = ... PH.DB:Init()", ns)
        # Characters of this player: the first is logged in, the rest are alts in the same guild.
        for c in chars:
            roster.append((c["name"], c["guid"], c.get("rank", 4)))
            online_names.add(c["name"]) if c is chars[0] else None
            lua.execute("""
                local PH, guid, name, rev, line, list = ...
                local c = { name = name, realm = "Testrealm", class = "SHAMAN", faction = "Horde",
                    guild = ..., profs = { [line] = { rank = 300, max = 300 } }, known = { [line] = list },
                    hash = {}, cooldowns = { [18560] = 1700000000 }, rev = rev, updated = 1700000000 }
                PH.db.chars[guid] = c
            """, ns, c["guid"], c["name"], c["rev"], c["line"], c["known"])
            lua.execute("local PH, guid, g = ... PH.db.chars[guid].guild = g", ns, c["guid"], GUILD)
        lua.execute("local PH, guid = ... PH.me = PH.db.chars[guid] PH.DB:UpdateGuild()", ns, chars[0]["guid"])
        ns.Sync.transmit = self.transmit

    def transmit(self, msg):
        channel_log.append((clock["now"], self.name, msg))
        sender = None if self.hidden_sender else full_name(self.name) + "-Testrealm"
        for c in clients:                              # the game echoes guild messages to the sender too
            def deliver(c=c):
                if c.online:
                    c.lua.execute("local PH, p, m, s = ... PH.Sync:OnMessage(p, m, 'GUILD', s)",
                                  c.ph, "PHUB1", msg, sender)
            heapq.heappush(timers, (clock["now"] + random.uniform(0.2, 0.6), next(seq), c, deliver))
        return 0

    online = True

    def members(self):
        return self.lua.eval("function(PH) local out = {} for guid, r in pairs(PH.Sync.Holdings(PH.me.guild)) do out[#out+1] = r.name .. '@' .. r.rev end table.sort(out) return table.concat(out, ' ') end")(self.ph)

    def lua_do(self, code):
        return self.lua.execute("local PH = ... " + code, self.ph)


def run_until(t):
    while timers and timers[0][0] <= t:
        due, _, client, fn = heapq.heappop(timers)
        clock["now"] = due
        if client.online:
            fn()
    clock["now"] = t


def b36(v):
    return "".join("0123456789abcdefghijklmnopqrstuvwxyz"[d] for d in digits36(v))


def inject(cl, msg, sender="Evil-Testrealm"):
    """One message straight into one client, as if a (possibly modified) guildmate sent it."""
    cl.lua.execute("local PH, p, m, s = ... PH.Sync:OnMessage(p, m, 'GUILD', s)", cl.ph, "PHUB1", msg, sender)


def member(cl, guid, field):
    return cl.lua.eval("function(PH, g, f) local m = PH.Sync.Holdings(PH.me.guild)[g] return m and m[f] end")(cl.ph, guid, field)


def stat(cl, field):
    return cl.lua.eval("function(PH, f) return PH.Sync.stats[f] end")(cl.ph, field)


def char(guid, name, rev, line=165, n=40, start=9000):
    ids = sorted(random.sample(range(start, start + 4000), n))
    return {"guid": guid, "name": name, "rev": rev, "line": line, "known": ",".join(b36(i) for i in ids)}


def digits36(v):
    out = []
    while v:
        out.append(v % 36)
        v //= 36
    return reversed(out or [0])


state = {"failed": False}


def check(label, cond):
    print(("PASS " if cond else "FAIL ") + label)
    if not cond:
        state["failed"] = True


