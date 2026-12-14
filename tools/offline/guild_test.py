"""Request board, bank needs, bank stock and guild settings between several ProfessionHub clients (see harness.py).

  python tools/offline/guild_test.py
"""
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from harness import *  # noqa: E402,F401,F403
import harness  # noqa: E402

random.seed(5)
GA, GB, GC = "Player-93-0A000001", "Player-93-0B000001", "Player-93-0C000001"
A = [dict(char(GA, "Garrak", 12), rank=0)]                       # Guild Master
B = [dict(char(GB, "Brakka", 30, line=171, n=60), rank=1)]         # officer
C = [dict(char(GC, "Mirel", 8, line=164, n=20), rank=3)]           # member

# Surnames as Forever shows them (roster and senders); Garrak has none. Seen 2026-12-14.
harness.surnames.update({"Brakka": "Ironvale", "Mirel": "Duskmoor", "Tolva": "Stonehoof"})
a, b, c = Client("Garrak", A), Client("Brakka", B), Client("Mirel", C)
clients[:] = [a, b, c]
for cl in clients:   # chat output into a list per client
    cl.log = cl.lua.eval("function(PH) PH.log = {} PH.Print = function(_, m) table.insert(PH.log, m) end return PH.log end")(cl.ph)


def ev(cl, code, *args):
    return cl.lua.eval("function(PH, ...) " + code + " end")(cl.ph, *args)


def board(cl):
    return ev(cl, """local out = {} for _, r in ipairs(PH.Guild.Board()) do
        out[#out + 1] = r.poster .. ':' .. r.e.qty .. 'x' .. r.e.recipe .. (r.e.taken and ('/' .. r.e.taken) or '') end
        table.sort(out) return table.concat(out, ' ')""")


def logged(cl, text):
    return any(text in m for m in cl.log.values())


def settle(seconds=30):
    run_until(clock["now"] + seconds)


recipe = int(B[0]["known"].split(",")[0], 36)                     # something Brakka can make
for cl in clients:
    cl.lua_do("PH.Sync:SendDigest()")
settle()

# 1. Post: everyone sees it; Brakka (who can make it) is told.
ok = ev(a, "local e, why = PH.Guild.Post(...) return e and e.id or why", recipe, 171, 2, "for my alt")
check("Garrak posts a request", ok == 1)
settle()
want = "Garrak:2x%d" % recipe
check("Brakka and Mirel see it on the board", board(b) == want and board(c) == want)
check("Brakka is told it can be made by one of their characters", logged(b, "can make it"))
check("Mirel (can't make it) is not told", not logged(c, "can make it"))

# 2. Take: Brakka takes it, Garrak's client records it, Mirel sees who has it.
ev(b, "PH.Guild.Take(...)", GA, 1, False)
settle()
check("Garrak's copy says taken by Brakka", board(a) == want + "/Brakka Ironvale")
check("Mirel sees it taken by Brakka", board(c) == want + "/Brakka Ironvale")
ev(c, "PH.Guild.Take(...)", GA, 1, False)
settle()
check("a second taker does not replace the first", board(c) == want + "/Brakka Ironvale")

# 3. Done: it leaves every board.
ev(a, "PH.Guild.Close(1)")
settle()
check("closed request leaves every board", board(a) == "" and board(b) == "" and board(c) == "")

# 4. A request reaches a late joiner through relays while the poster is offline.
ev(a, "PH.Guild.Post(...)", recipe, 171, 1, None)
settle()
a.online = False
online_names.discard("Garrak")
D = [dict(char("Player-93-0D000001", "Tolva", 3, line=202, n=10), rank=4)]
d = Client("Tolva", D)
clients.append(d)
d.log = d.lua.eval("function(PH) PH.log = {} PH.Print = function(_, m) table.insert(PH.log, m) end return PH.log end")(d.ph)
d.lua_do("PH.Sync:SendDigest()")
settle(40)
check("Tolva gets Garrak's request relayed while Garrak is offline", board(d) == "Garrak:1x%d" % recipe)
check("...marked unconfirmed", ev(d, "return PH.Guild.Board()[1].confirmed") is None)
a.online = True
online_names.add("Garrak")

# 5. Guild settings: only the GM changes them; everyone follows them.
check("an officer can't change guild settings", ev(b, "local ok = PH.Guild.SetConfig('max', 2) return ok") is False)
check("the GM can", ev(a, "local ok = PH.Guild.SetConfig('max', 2) return ok") is True)
settle()
check("everyone online gets max 2", all(ev(cl, "return PH.Guild.Config().max") == 2 for cl in clients))
ev(b, "PH.Guild.Post(...)", recipe, 171, 1, None)
ev(b, "PH.Guild.Post(...)", recipe, 171, 1, None)
third = ev(b, "local e, why = PH.Guild.Post(...) return e and 'posted' or why", recipe, 171, 1, None)
check("a third open request is refused under max 2 (%s)" % third, third != "posted")

# 6. Bank needs: officers edit, members can't; forged or hidden-sender lists are refused.
check("a member can't edit bank needs", ev(c, "local ok = PH.Guild.SetNeed(2318, 20, 'x') return ok") is False)
check("an officer can", ev(b, "local ok = PH.Guild.SetNeed(2318, 20, 'light leather') return ok") is True)
settle()
check("everyone gets the bank need", all(ev(cl, "local n = PH.Guild.ForItem(2318) return n and n.want") == 20 for cl in clients))
now = int(clock["now"])
roster.append(("Evil", "Player-93-0E000001", 4))
before = stat(c, "rejected")
inject(c, "O|n|%s|1/1|by=Brakka;n=%s.%s.free gold" % (b36(now + 5), b36(2318), b36(1)))
check("a bank list from a low rank is refused", stat(c, "rejected") == before + 1)
inject(c, "O|n|%s|1/1|by=Brakka;n=%s.%s.x" % (b36(now + 6), b36(2318), b36(1)), sender=None)
check("a bank list with a hidden sender is refused", stat(c, "rejected") == before + 2)
check("Mirel's bank need is unchanged", ev(c, "return PH.Guild.ForItem(2318).want") == 20)

# 7. Bank stock: whoever opens the bank counts it; a forged count is refused.
ev(c, "PH.Guild.SetStock({ [2318] = 5, [9999] = 40 })")
settle()
check("Mirel's count reaches Brakka (only listed items kept)",
      ev(b, "local _, have = PH.Guild.ForItem(2318) local s = PH.Guild.OfficerDoc('s') return have == 5 and s.counts[9999] == nil and s.by"))
before = stat(b, "rejected")
inject(b, "O|s|%s|1/1|by=Mirel;at=%s;c=%s.%s" % (b36(int(clock["now"]) + 5), b36(now), b36(2318), b36(999)))
check("a count sent by someone else in Mirel's name is refused", stat(b, "rejected") == before + 1)

# 8. A newcomer with nothing gets the bank list and settings from an online officer.
E = [dict(char("Player-93-0F000001", "Yarra", 2, line=129, n=5), rank=4)]
e = Client("Yarra", E)
clients.append(e)
e.lua_do("PH.Sync:SendDigest()")
settle(40)
check("newcomer gets bank needs, stock and settings",
      ev(e, "local n, have = PH.Guild.ForItem(2318) return n and n.want == 20 and have == 5 and PH.Guild.Config().max == 2"))

# 9. The officers' accepted-items list (Data/BankList.lua): an officer imports it, everyone gets it.
n_list = ev(b, "return #PH.BankList.items")
check("the built-in list has the PDF's items", n_list == 115)
check("a member can't import the list", ev(c, "local n = PH.Guild.ImportList(PH.BankList.items) return n") == 0)
added = ev(b, "local n = PH.Guild.ImportList(PH.BankList.items) return n")
check("an officer imports every item not already listed", added == n_list - (1 if ev(b, "for _, e in ipairs(PH.BankList.items) do if e[1] == 2318 then return true end end return false") else 0))
settle(40)
count = "local n = 0 for _, r in ipairs(PH.Guild.Needs()) do if r.want == 0 then n = n + 1 end end return n"
check("every client has the accepted items", all(ev(cl, count) == added for cl in (a, c, d, e)))
check("an item that had a target keeps it", ev(c, "local n = PH.Guild.ForItem(2318) return n.want") == 20)
check("accepted items carry their category", ev(c, "local n = PH.Guild.ForItem(14047) return n and n.want == 0 and n.note") == "Cloth")
check("importing again adds nothing", ev(b, "return (PH.Guild.ImportList(PH.BankList.items))") == 0)
check("an officer can remove the accepted items again", ev(b, "return (PH.Guild.ClearAccepted())") == added)
settle(40)
check("...and that reaches everyone", ev(c, count) == 0 and ev(c, "local n = PH.Guild.ForItem(2318) return n.want") == 20)

# 10. Versions: each digest carries the addon version; an older client is told once about a newer one.
for cl, v in ((a, "0.1.3"), (b, "0.1.4"), (c, "0.1.3")):
    cl.lua_do("PH.version = '%s'" % v)
a.lua_do("PH.__said = {} PH.Print = function(self, m) table.insert(PH.__said, m) end")
b.lua_do("PH.Sync:SendDigest()")
settle(20)
b.lua_do("PH.Sync:SendDigest()")
settle(20)
said = ev(a, "local n = 0 for _, m in ipairs(PH.__said) do if m:find('newer ProfessionHub %(0.1.4%)') then n = n + 1 end end return n")
check("an older client is told about the newer version once", said == 1)
check("versions are recorded per player", ev(c, "return PH.Sync.versions['Brakka Ironvale']") == "0.1.4")
check("0.1.10 counts as newer than 0.1.9", ev(a, "return PH.Sync.CompareVersions('0.1.10', '0.1.9')") == 1)

check("every message fits in 255 characters", all(len(m) <= 255 for _, _, m in channel_log))
print("%d messages in all" % len(channel_log))
sys.exit(1 if harness.state["failed"] else 0)
