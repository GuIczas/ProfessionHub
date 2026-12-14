-- ProfessionHub: the recipes a character knows (what it can craft), as plain rows for UI/KnownView.lua.
-- Works for any character record: you, your alts, and later guildmates (same record shape).
local _, PH = ...

local Known = {}
PH.Known = Known

-- Rows { id, name, skill, difficulty, item, reagents } for character record `c` and skill line `line`, hardest
-- first (orange, yellow, green, gray), then by learn skill, highest first. opts: search (lowercase text).
local ORDER = { orange = 1, yellow = 2, green = 3, gray = 4, red = 5, unknown = 6 }

function Known:List(c, line, opts)
    opts = opts or {}
    local prof = c.profs and c.profs[line]
    local rank = prof and prof.rank or 0
    local rows = {}
    for _, id in ipairs(PH.Codec.DecodeList(c.known and c.known[line])) do
        local name = PH.Missing.RecipeName(id)
        if not opts.search or name:lower():find(opts.search, 1, true) then
            local yellow, gray = PH.RecipeYellow[id], PH.RecipeGray[id]
            local skill = PH.Sources.LearnSkill(id)
            -- Known recipes are never "red": colour them by where the character's skill is now.
            local difficulty = PH.Missing.Difficulty(math.min(skill or 1, rank), yellow, gray, rank)
            if difficulty == "red" or difficulty == "unknown" then difficulty = yellow and "orange" or "unknown" end
            rows[#rows + 1] = { id = id, name = name, skill = skill, difficulty = difficulty, yellow = yellow, gray = gray,
                item = PH.RecipeOutputs[id], reagents = PH.Prices.ReagentsOf(id) }
        end
    end
    table.sort(rows, function(a, b)
        if ORDER[a.difficulty] ~= ORDER[b.difficulty] then return ORDER[a.difficulty] < ORDER[b.difficulty] end
        if (a.skill or 0) ~= (b.skill or 0) then return (a.skill or 0) > (b.skill or 0) end
        return a.name < b.name
    end)
    return rows
end

-- Known recipes across several characters (decided 2026-12-14: Known tab scope "My characters", later "Guild").
-- `chars` = { [guid] = character record }. line = a skill line, or 0 for all professions.
-- Returns a display list: when line is 0, { header = true, line, count } before each profession's rows.
-- Rows: { id, name, line, skill, difficulty, item, reagents, who = { { name, guid, rank } } }, one per recipe,
-- `difficulty` = the hardest any knower still has it at (so orange means someone still gets skill-ups).
local NAME_ORDER = function(a, b) return a.name < b.name end

function Known:Across(chars, line, opts)
    opts = opts or {}
    local byId, lines = {}, {}
    for guid, c in pairs(chars) do
        for l, str in pairs(c.known or {}) do
            if (line == 0 or l == line) and PH.Missing.HasRecipes(l) then
                local rank = c.profs and c.profs[l] and c.profs[l].rank or 0
                for _, id in ipairs(PH.Codec.DecodeList(str)) do
                    local r = byId[id]
                    if not r then
                        local name = PH.Missing.RecipeName(id)
                        if not opts.search or name:lower():find(opts.search, 1, true) then
                            r = { id = id, name = name, line = l, skill = PH.Sources.LearnSkill(id), who = {},
                                item = PH.RecipeOutputs[id], reagents = PH.Prices.ReagentsOf(id),
                                yellow = PH.RecipeYellow[id], gray = PH.RecipeGray[id] }
                            byId[id] = r
                            lines[l] = lines[l] or {}
                            table.insert(lines[l], r)
                        else
                            byId[id] = false
                        end
                    end
                    if r then
                        -- unconfirmed: a guildmate's record we did not get from that character itself
                        table.insert(r.who, { name = c.name or "?", guid = guid, rank = rank,
                            unconfirmed = not PH.db.chars[guid] and not c.confirmed, via = c.via })
                        local d = PH.Missing.Difficulty(math.min(r.skill or 1, rank), r.yellow, r.gray, rank)
                        if d == "red" or d == "unknown" then d = r.yellow and "orange" or "unknown" end
                        if not r.difficulty or ORDER[d] < ORDER[r.difficulty] then r.difficulty = d end
                    end
                end
            end
        end
    end
    local order = {}
    for l, list in pairs(lines) do
        table.sort(list, function(a, b)
            if (a.skill or 0) ~= (b.skill or 0) then return (a.skill or 0) > (b.skill or 0) end
            return a.name < b.name
        end)
        for _, r in ipairs(list) do table.sort(r.who, NAME_ORDER) end
        order[#order + 1] = l
    end
    table.sort(order)
    local out, total = {}, 0
    for _, l in ipairs(order) do
        if line == 0 then out[#out + 1] = { header = true, line = l, count = #lines[l] } end
        for _, r in ipairs(lines[l]) do out[#out + 1] = r end
        total = total + #lines[l]
    end
    return out, total
end

-- The professions any of `chars` knows recipes of, sorted by name: { line }.
function Known.LinesOf(chars)
    local seen, out = {}, {}
    for _, c in pairs(chars) do
        for l, str in pairs(c.known or {}) do
            if not seen[l] and str ~= "" and PH.Missing.HasRecipes(l) then
                seen[l] = true
                out[#out + 1] = l
            end
        end
    end
    table.sort(out)
    return out
end
