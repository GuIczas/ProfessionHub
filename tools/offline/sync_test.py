"""Guild sync between several ProfessionHub clients, outside the game (Lua 5.1 via lupa).

Each client is its own Lua runtime with the addon loaded. Their guild messages go over one fake GUILD channel
(echoed back to the sender, as the game does) and all timers run on one virtual clock.

  python tools/offline/sync_test.py
"""
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from harness import *  # noqa: E402,F401,F403
from harness import surnames  # noqa: E402
import harness  # noqa: E402

random.seed(99)
A = [char("Player-93-0A000001", "Garrak", 12), char("Player-93-0A000002", "Zuna", 5, line=197, n=120)]
B = [char("Player-93-0B000001", "Brakka", 30, line=171, n=60)]
C = [char("Player-93-0C000001", "Mirel", 8, line=164, n=20)]

clients = harness.clients
a, b = Client("Garrak", A), Client("Brakka", B)
clients[:] = [a, b]

# 1. Two players online, neither knows the other: a digest from A makes them exchange everything.
a.lua_do("PH.Sync:SendDigest()")
run_until(clock["now"] + 30)
want = "Brakka@30 Garrak@12 Zuna@5"
check("A and B hold each other's characters (incl. A's offline alt)", a.members() == want and b.members() == want)
check("record content survives the wire (Zuna's 120 recipes)",
      b.lua.eval("function(PH) local m = PH.db.guilds['%s'].members['Player-93-0A000002'] return m and m.known[197] end" % GUILD)(b.ph) == A[1]["known"])
check("relayed flag: Zuna came via Garrak", b.lua.eval(
    "function(PH) return PH.db.guilds['%s'].members['Player-93-0A000002'].via end" % GUILD)(b.ph) == "Garrak")
check("owner flag: Garrak sent himself", b.lua.eval(
    "function(PH) return PH.db.guilds['%s'].members['Player-93-0A000001'].via end" % GUILD)(b.ph) is None)
check("confirmed: Garrak (from himself) yes, Zuna (his alt, sent by Garrak) no",
      member(b, "Player-93-0A000001", "confirmed") is True and member(b, "Player-93-0A000002", "confirmed") is None)

# 2. A logs off; C logs in. B must relay A's characters to C.
a.online = False
surnames["Mirel"] = "Duskmoor"     # seen 2026-12-14: guildmates with surnames were refused ("name does not match")
c = Client("Mirel", C)
clients.append(c)
before = len(channel_log)
c.lua_do("PH.Sync:SendDigest()")
run_until(clock["now"] + 30)
check("C got A's characters relayed by B while A is offline",
      c.members() == "Brakka@30 Garrak@12 Mirel@8 Zuna@5")
check("B got C", b.members() == "Brakka@30 Garrak@12 Mirel@8 Zuna@5")
fulls = [m for _, who, m in channel_log[before:] if m.startswith("F|")]
starts = [m.split("|")[1] for m in fulls if "|1/" in m]
check("no record started twice in that exchange (%d record sends)" % len(starts), len(starts) == len(set(starts)))

# 3. B learns a recipe: rev goes up, the update reaches C without any digest.
b.lua_do("""local c = PH.me c.known[171] = c.known[171] .. ',zzz' c.rev = c.rev + 1 PH:Fire('CHAR_UPDATED', c)""")
run_until(clock["now"] + 30)
check("C has Brakka's new rev 31", "Brakka@31" in c.members())

# 4. Digests now match: a digest round sends no records.
before = len(channel_log)
b.lua_do("PH.Sync:SendDigest()")
run_until(clock["now"] + 30)
extra = [m for _, _, m in channel_log[before:] if not m.startswith(("D|", "V|"))]   # digest + version line
check("in-sync digest causes no other traffic", extra == [])

# 5. An older relay can't overwrite a newer record; my own characters are never overwritten.
c.lua_do("""PH.Sync:OnMessage('PHUB1', 'F|93-0B000001|1|1/1|n=Brakka;p=;u=0', 'GUILD', 'Evil-Testrealm')""")
check("older rev from a relay is ignored", "Brakka@31" in c.members())
b.lua_do("""PH.Sync:OnMessage('PHUB1', 'F|93-0B000001|zz|1/1|n=Brakka;p=;u=0', 'GUILD', 'Evil-Testrealm')""")
check("my own character can't be overwritten by others (data kept, rev reclaimed above the fake's)",
      b.lua.eval("function(PH) local c = PH.db.chars['Player-93-0B000001'] return c.known[171] ~= nil and c.rev > 1295 end")(b.ph))
run_until(clock["now"] + 30)
brakka_rev = member(b, "Player-93-0B000001", "rev")
check("the reclaimed record reached C", member(c, "Player-93-0B000001", "rev") == brakka_rev)

# 6. Hidden senders (the game can hide who sent a message): sync still works.
a.online = True
for cl in clients:
    cl.hidden_sender = True
a.lua_do("PH.Sync:SendDigest()")
run_until(clock["now"] + 40)
check("with hidden senders A still gets Mirel and Brakka's reclaimed rev",
      a.members() == "Brakka@%d Garrak@12 Mirel@8 Zuna@5" % brakka_rev)

# 6b. Three synced players online, a fourth logs in: one inventory answer, few duplicate record sends.
for cl in clients:
    cl.hidden_sender = False
D = [char("Player-93-0D000001", "Tolva", 3, line=202, n=10)]
d = Client("Tolva", D)
clients.append(d)
before = len(channel_log)
d.lua_do("PH.Sync:SendDigest()")
run_until(clock["now"] + 40)
check("newcomer D got everyone", d.members() == "Brakka@%d Garrak@12 Mirel@8 Tolva@3 Zuna@5" % brakka_rev)
check("everyone got D", all(cl.members() == d.members() for cl in clients))
burst = channel_log[before:]
inv = [m for _, _, m in burst if m.startswith("I|") and "|1/" in m]
starts = [m.split("|")[1] for _, _, m in burst if m.startswith("F|") and "|1/" in m]
dupes = len(starts) - len(set(starts))
print("     4-player join: %d inventories, %d record sends for %d records (%d duplicates), %d messages"
      % (len(inv), len(starts), len(set(starts)), dupes, len(burst)))
check("at most one duplicate record send", dupes <= 1)

# 8. Attacks from a modified client ("Evil", a guild member whose client sends whatever it likes).
roster.append(("Evil", "Player-93-0E000001", 4))
now = int(clock["now"])
real = B[0]["known"]
for cl in clients:
    inject(cl, "F|93-0B000001|%s|1/1|n=Brakka;r=Testrealm;p=171.300.300.;k171=1" % b36(now + 200))
run_until(clock["now"] + 30)
check("poisoned Brakka (rev now+200, fake recipes) is reclaimed: everyone holds his real list again",
      all(cl.lua.eval("function(PH) local m = PH.Sync.Holdings(PH.me.guild)['Player-93-0B000001'] return m.known[171] end")(cl.ph)
          not in (None, "1") for cl in clients)
      and all(member(cl, "Player-93-0B000001", "rev") > now + 200 for cl in clients))
check("...and others hold it as confirmed (straight from Brakka)",
      all(member(cl, "Player-93-0B000001", "confirmed") for cl in clients if cl is not b))

def refused(msg, label, sender="Evil-Testrealm"):
    before = stat(a, "rejected")
    inject(a, msg, sender)
    check("refused: " + label, stat(a, "rejected") == before + 1)

mirel_rev = member(a, "Player-93-0C000001", "rev")
now = int(clock["now"])
refused("F|93-0C000001|%s|1/1|n=Mirel;p=164.300.300." % b36(now + 5000), "rev far in the future")
refused("F|93-0F000001|%s|1/1|n=Ghost;p=164.300.300." % b36(now), "character not in the guild")
refused("F|93-0C000001|%s|1/1|n=Mallory;p=164.300.300." % b36(now), "name does not match the roster")
refused("F|93-0C000001|%s|1/1|n=Mirel;p=164.999.300." % b36(now), "impossible skill")
check("Mirel's record untouched by all of that", member(a, "Player-93-0C000001", "rev") == mirel_rev)

# 9. Members who left are dropped, but only when the whole roster is readable.
saved = list(roster)
roster[:] = [e for e in roster if e[0] != "Tolva"]
roster.append(("Hidden", None, 4))                         # one member without a readable GUID
check("incomplete roster: nothing dropped", a.lua.eval("function(PH) return PH.Sync.PruneRoster() end")(a.ph) == 0)
roster.pop()
check("Tolva left the guild: dropped", a.lua.eval("function(PH) return PH.Sync.PruneRoster() end")(a.ph) == 1
      and "Tolva" not in a.members())
roster[:] = saved

# 7. Pacing: no client sent more than 10 messages in any 1-second window.
worst = 0
for who in ("Garrak", "Brakka", "Mirel"):
    times = [t for t, n, _ in channel_log if n == who]
    for i, t in enumerate(times):
        worst = max(worst, sum(1 for u in times[i:] if u - t < 1.0))
check("pacing: at most %d messages per second per client" % worst, worst <= 10)
check("every message fits in 255 characters", all(len(m) <= 255 for _, _, m in channel_log))
print("%d messages in all" % len(channel_log))
sys.exit(1 if harness.state['failed'] else 0)
