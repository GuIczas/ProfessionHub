"""Run ProfessionHub's route outside the game (Lua 5.1 via lupa).

Loads the Core and Data files in TOC order with tools/offline/stubs.lua standing in for the WoW API, plus a
SavedVariables file for real character data, then prints the route for one character and skill line.

  python -I tools/offline/run.py <SavedVariables ProfessionHub.lua> <skillLine> [goal] [character name]
"""
import os
import sys

from lupa import lua51

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ADDON = os.path.join(ROOT, "ProfessionHub")


def toc_files():
    out = []
    with open(os.path.join(ADDON, "ProfessionHub.toc"), encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and line.endswith(".lua"):
                out.append(line.replace("\\", os.sep))
    return out


def main():
    saved, line = sys.argv[1], int(sys.argv[2])
    goal = sys.argv[3] if len(sys.argv) > 3 else "crafts"
    who_name = sys.argv[4] if len(sys.argv) > 4 else None
    lua = lua51.LuaRuntime(unpack_returned_tuples=True)
    run = lambda path: lua.execute(open(path, encoding="utf-8").read())
    if goal == "cheapest":
        lua.execute("OFFLINE_PRICES = true")
    if os.environ.get("OFFLINE_REAL"):
        lua.execute("OFFLINE_REAL = true")
    run(os.path.join(ROOT, "tools", "offline", "stubs.lua"))
    run(saved)  # defines ProfessionHubDB

    # Pick the character and pretend to be it.
    lua.execute("""
        local want = ...
        for guid, c in pairs(ProfessionHubDB.chars) do
            if not OFFLINE.guid and (not want or c.name == want) then
                OFFLINE.guid, OFFLINE.faction, OFFLINE.name = guid, c.faction, c.name
            end
        end
    """, who_name)

    ph = lua.table()
    loader = lua.eval("function(src, name, ns) local f = assert(loadstring(src, '@' .. name)); return f('ProfessionHub', ns) end")
    for rel in toc_files():
        loader(open(os.path.join(ADDON, rel), encoding="utf-8").read(), rel, ph)

    lua.execute("""
        local PH, line, goal = ...
        -- What the game does at load: ADDON_LOADED and PLAYER_LOGIN handlers set up the databases.
        PH.DB:Init()
        PH.cdb = ProfessionHubCharDB or {}
        local c = PH.db.chars[OFFLINE.guid]
        OFFLINE.known = {}
        for _, id in ipairs(PH.Codec.DecodeList(c.known and c.known[line])) do OFFLINE.known[id] = true end
        print(("character %s (%s), skill line %d, goal %s"):format(c.name, c.faction, line, goal))
        -- The Route tab's own list function, as the window calls it.
        if PH.MissingUI then
            local UI = PH.MissingUI
            UI.state.guid = OFFLINE.guid
            PH.MissingUI.cfg().goal = goal
            local view = UI.views.route
            view.build(nil, CreateFrame())
            local rows, status, empty = view.list(c, line)
            print(("route tab: %d rows, status %s, empty %s"):format(#rows, tostring(status), tostring(empty)))
            local b = { skill = CreateFrame(), name = CreateFrame(), badge = CreateFrame(), source = CreateFrame(),
                headerBg = CreateFrame() }
            for _, r in ipairs(rows) do view.draw(b, r) view.tooltip(b, r) end
            print("route tab: all rows drawn and tooltipped")
            local kv = UI.views.known
            kv.build(nil, CreateFrame())
            local krows = kv.list(c, line)
            for _, r in ipairs(krows) do kv.draw(b, r) kv.tooltip(b, r) end
            print(("known tab: %d rows drawn"):format(#krows))
            UI.cfg().knownScope = "mine"
            for _, search in ipairs({ false, "leather" }) do
                kv.search = search or nil
                local mrows, mstatus = kv.list(c, 0)
                for _, r in ipairs(mrows) do kv.draw(b, r) kv.tooltip(b, r) end
                print(("known tab, my characters, all professions, search %s: %d rows, %s"):format(tostring(search), #mrows, mstatus))
            end
            kv.search = nil
            local plist = kv.professionList(c)
            print(("known tab, my characters: %d profession buttons"):format(#plist))
            -- The whole window: build it, then refresh every tab (shown() is false in stubs, so force it).
            UI.state.line = line
            UI:Toggle("missing")
            local f = _G.ProfessionHubMissingFrame
            for _, tab in ipairs(UI.viewOrder) do
                UI.cfg().tab = tab
                UI:Refresh()
                print(("  tab %s refreshed"):format(tab))
            end
            print("window: built, all tabs refreshed (skin blizzard=" .. tostring(PH.Skin.blizzard) .. ")")
        end
        local who = assert(PH.Route.Subject(OFFLINE.guid, c, line), "no route subject for this profession")
        local t0 = os.clock()
        local route = PH.Route:For(who, goal, true)
        print(("worked out in %.2f s: %d steps, priced=%s"):format(os.clock() - t0, #route.steps, tostring(route.priced)))
        for _, s in ipairs(route.steps) do
            if s.kind == "rank" then
                print(("  [rank] %s to %d at skill %d (level %d) cost %s"):format(PH.Route.RANK_NAMES[s.rank], s.cap, s.skill,
                    s.level or 0, tostring(s.cost)))
            elseif s.kind == "gap" then
                print(("  %3d-%3d  GAP"):format(s.from, s.to))
            elseif s.kind == "buy" then
                print(("  buy tool %d"):format(s.itemID))
            else
                print(("  %3d-%3d  %-5s %7d x%-3d %s%s"):format(s.from, s.to, s.kind, s.recipeID, s.count or 0,
                    s.learn and ("learn from " .. tostring(s.how) .. " @" .. tostring(s.learnSkill)) or "",
                    s.tool and " (tool)" or ""))
            end
        end
    """, ph, line, goal)

    # Extra checks: OFFLINE_EXTRA=<file.lua> runs after everything else, with PH as a global.
    extra = os.environ.get("OFFLINE_EXTRA")
    if extra:
        lua.globals().PH = ph
        run(extra)


if __name__ == "__main__":
    main()
