-- ProfessionHub: the leveling route of a profession, worked out from the recipe data: which recipe to craft over
-- which stretch of skill, the parts to make on the way, the tools to get, and where each rank is trained.
-- No frames here (UI/RouteView.lua draws it).
--
-- Ported from ProfessionsForever's Core/Guide.lua (GPL v3, see NOTICE.txt): the dynamic-programming solver, parts,
-- tools, pricing and kept plans. Adapted to ProfessionHub's data access; goals are "crafts" (Fewest crafts) and
-- "cheapest" (decided 2026-12-14; Most profit, the crafting queue and the shopping list are not ported).
local _, PH = ...

local Route = {}
PH.Route = Route

local MAX_SKILL = 300
-- The skill a rank opens at and the character level it asks: crafting professions and Fishing, then gathering ones,
-- then Cooking and First Aid.
local RANKS = { { cap = 75, skill = 1 }, { cap = 150, skill = 50 }, { cap = 225, skill = 125 }, { cap = 300, skill = 200 } }
local RANK_NAMES = { "Apprentice", "Journeyman", "Expert", "Artisan" }
local CRAFTING_LEVELS, GATHERING_LEVELS, SECONDARY_LEVELS = { 0, 10, 20, 35 }, { 0, 0, 10, 25 }, { 0, 0, 0, 35 }
local RANK_LEVELS = { [182] = GATHERING_LEVELS, [186] = GATHERING_LEVELS, [393] = GATHERING_LEVELS,
    [185] = SECONDARY_LEVELS, [129] = SECONDARY_LEVELS }
-- Cooking, First Aid and Fishing get Artisan from a quest, which opens at 225, and Expert from a skill book.
local ARTISAN_QUEST_SKILL = { [185] = 225, [129] = 225, [356] = 225 }
local EXPERT_BOOKS = { [129] = 16084, [185] = 16072, [356] = 16083 }

-- The professions with a route: those leveled by crafting, and Mining for its smelting.
local COVERED = { [129] = true, [164] = true, [165] = true, [171] = true, [185] = true, [186] = true, [197] = true,
    [202] = true, [333] = true }
function Route.Covers(skillLine) return COVERED[skillLine] == true end
Route.RANK_NAMES = RANK_NAMES

-- What a point of skill costs where no recipe gives one: more than any real route, so a gap is the last resort.
-- Counted in crafts for Fewest crafts and in copper for Cheapest.
local GAP_COST, GAP_COPPER = 1e6, 1e9
-- Changing recipe costs half a craft (for Cheapest, a share of a typical craft's cost), so the route doesn't hop
-- between recipes that are as good as each other.
local SWITCH_COST, SWITCH_SHARE = 0.5, 0.25
-- What a reagent nothing prices counts as, each, for Cheapest: 10 gold, so a recipe that needs one is a last resort.
local UNPRICED = 100000
-- Parts and the recipes that use them depend on each other; the route settles in a few rounds.
local ROUNDS = 6
-- A recipe item's vendor price when none was seen: four times what a vendor pays for it.
local RECIPE_MARKUP = 4

local ReagentsOf = function(id) return PH.Prices.ReagentsOf(id) end
local function Made(id) return PH.Prices:AverageMade(id) end

---------------------------------------------------------------------------
-- Data helpers (PF's Waypoint and Core functions, on ProfessionHub's data)
---------------------------------------------------------------------------
local function hasId(list, id)
    return ("," .. (list or "") .. ","):find("," .. id .. ",", 1, true) ~= nil
end

local function sourceIds(recipeID, kind)
    for k, ids in (PH.RecipeSources[recipeID] or ""):gmatch("(%u)%l:([%d,]+)") do
        if k == kind then return ids end
    end
end

-- Whether any trainer, of either faction, teaches the recipe.
local function HasTrainer(recipeID)
    local skip = PH.NpcData.trainerNot and PH.NpcData.trainerNot[recipeID]
    for _, ids in ipairs({ sourceIds(recipeID, "T") or "", PH.NpcData.trainerRecipes[recipeID] or "" }) do
        for v in ids:gmatch("%d+") do
            if not hasId(skip, v) then return true end
        end
    end
    return false
end

-- What a trainer asks for the recipe: skill, cost in copper, and whether that was seen in Forever.
local function TrainerLearn(recipeID)
    local seen = PH.NpcData.trainerLearn[recipeID]
    if seen then return seen[1], seen[2], true end
    local learn = PH.RecipeTrainerLearn[recipeID]
    if learn then return learn[1], learn[2], learn[3] or false end
end

-- What a trainer asks for a rank, by the cap it gives, and whether that price was seen in Forever.
local function RankPrice(skillLine, cap)
    local rec = PH.NpcData.trainerRanks[skillLine]
    if rec and rec[cap] then return rec[cap], true end
    local built = PH.RankTrainerPrices[skillLine] and PH.RankTrainerPrices[skillLine][cap]
    if built then return built[1], built[2] or false end
end

local function RankBook(skillLine, cap)
    return cap == 225 and EXPERT_BOOKS[skillLine] or nil
end

-- The items that teach a recipe (PH.RecipeItems turned around).
local itemsOf
local function RecipeItemsOf(recipeID)
    if not itemsOf then
        itemsOf = {}
        for item, recipe in pairs(PH.RecipeItems) do
            itemsOf[recipe] = itemsOf[recipe] or {}
            table.insert(itemsOf[recipe], item)
        end
    end
    return itemsOf[recipeID] or {}
end
Route.RecipeItemsOf = RecipeItemsOf

-- A vendor of the character's faction that always has the recipe's item: not a limited supply, not one known
-- not to sell it (Sources:For leaves those out) and not one that wants a quest done first.
local function SteadyVendor(recipeID, faction)
    for _, s in ipairs(PH.Sources:For(recipeID, faction)) do
        if s.kind == "V" and not s.note then return s end
    end
end

local SIDES = { Alliance = "A", Horde = "H" }
local function OtherFaction(recipeID, faction)
    local side = PH.RecipeFaction[recipeID]
    return side ~= nil and side ~= SIDES[faction]
end

local lineRecipes = {}
local function LineRecipes(skillLine)
    local ids = lineRecipes[skillLine]
    if not ids then
        ids = {}
        for id in (PH.RecipeLines[skillLine] or ""):gmatch("%d+") do ids[#ids + 1] = tonumber(id) end
        lineRecipes[skillLine] = ids
    end
    return ids
end

-- The chance a craft at `skill` gives a skill up: 1 below yellow, falling to 0 at gray, plus the talent bonus.
function Route.SkillUpChance(recipeID, skill, bonus)
    local yellow, gray = PH.RecipeYellow[recipeID], PH.RecipeGray[recipeID]
    if not yellow then return 0 end
    if skill < yellow then return 1 end
    if skill >= gray then return 0 end
    return math.min(1, (gray - skill) / (gray - yellow) + (bonus or 0))
end
local SkillUpChance = Route.SkillUpChance

-- The logged-in character's skill-up bonus from the Overtime profession talent (0 to 0.2); 0 when unreadable.
local OVERTIME_NODE, OVERTIME_PER_POINT = 110290, 0.04
function Route.OwnBonus()
    local ok, bonus = pcall(function()
        local configID = C_Traits.GetConfigIDByTreeID(Constants.LegacyConsts.LEGACY_TREE_PROFESSIONS_ID)
        if not configID then return 0 end
        local info = C_Traits.GetNodeInfo(configID, OVERTIME_NODE)
        local rank = info and tonumber(info.activeRank or info.currentRank) or 0
        return math.min(math.max(rank, 0), info and info.maxRanks or 5) * OVERTIME_PER_POINT
    end)
    return ok and bonus or 0
end

-- Fewest crafts: every craft counts one, and a little more for each reagent, so of two recipes that take as many
-- crafts the one asking less wins.
local function CraftsCost(recipeID)
    local qty = 0
    for _, r in ipairs(ReagentsOf(recipeID)) do qty = qty + r.qty end
    return 1 + qty / 1000
end

-- Whether every character has the recipe from the start. The game's mark is not always right, so a recipe a
-- trainer teaches never counts.
local function Starter(recipeID)
    return PH.RecipeStarter[recipeID] and not HasTrainer(recipeID)
end

---------------------------------------------------------------------------
-- Saved per character (PH.db.route, keyed by GUID): skipped recipes, the recipe in hand, kept plans
---------------------------------------------------------------------------
local function store(part, guid, create)
    local all = PH.db.route[part]
    if create and not all[guid] then all[guid] = {} end
    return all[guid]
end

function Route:Skipped(who) return store("skipped", who.guid) end

function Route:SetSkipped(who, recipeID, skipped)
    local list = store("skipped", who.guid, skipped)
    if skipped then
        list[recipeID] = true
    elseif list then
        list[recipeID] = nil
        if next(list) == nil then PH.db.route.skipped[who.guid] = nil end
    end
    self:Forget(who)
end

local function Current(who, skillLine)
    local own = store("current", who.guid)
    return own and own[skillLine]
end

local function SetCurrent(who, skillLine, recipeID)
    local own = store("current", who.guid, recipeID ~= nil)
    if own then
        own[skillLine] = recipeID
        if next(own) == nil then PH.db.route.current[who.guid] = nil end
    end
end

---------------------------------------------------------------------------
-- Learning
---------------------------------------------------------------------------
-- When nothing confirmed says, a recipe is guessed to be learned where it turns yellow: hardly any are learned
-- above that point, so the guess may come a few skill-ups late but never names one the trainer won't teach yet.
local function GuessedSkill(recipeID)
    return math.max(1, PH.RecipeYellow[recipeID])
end

-- The skill a trainer asks for the recipe; nil when no trainer teaches it. Second result: true for an estimate.
local function TrainerSkill(recipeID)
    if not HasTrainer(recipeID) then return end
    local skill, _, seen = TrainerLearn(recipeID)
    if skill and (seen or skill <= PH.RecipeYellow[recipeID]) then return skill end
    if not skill and PH.RecipeMinSkill[recipeID] then return PH.RecipeMinSkill[recipeID] end
    return GuessedSkill(recipeID), true
end

-- How a recipe that is not known is learned, for the route: the skill, whether it is an estimate, and "trainer" or
-- "vendor". Drops, quests and limited supplies are not counted on.
local function Learnable(x, recipeID)
    local skill, guess = TrainerSkill(recipeID)
    if skill then return skill, guess, "trainer" end
    if SteadyVendor(recipeID, x.faction) then
        local need = PH.RecipeMinSkill[recipeID]
        if need then return need, nil, "vendor" end
        return GuessedSkill(recipeID), true, "vendor"
    end
end

-- The recipes of a profession that make each item, none with a cooldown.
local lineMakers = {}
local function LineMakers(skillLine)
    local makers = lineMakers[skillLine]
    if not makers then
        makers = {}
        for _, id in ipairs(LineRecipes(skillLine)) do
            local item = PH.RecipeOutputs[id]
            if item and not PH.CooldownData[id] then
                makers[item] = makers[item] or {}
                table.insert(makers[item], id)
            end
        end
        lineMakers[skillLine] = makers
    end
    return makers
end

local function CanCraft(o, recipeID)
    local spec = PH.RecipeSpecialization[recipeID]
    return (o.known(recipeID) or Starter(recipeID)) and not (spec and not o.hasSpec(spec))
end

---------------------------------------------------------------------------
-- Tools (PH.RecipeTools: an Enchanting rod, an Arclight Spanner, a Blacksmith Hammer). A character without one
-- gets it the cheapest way: bought where a vendor sells it (PH.ToolPrice), else made by its own profession. A
-- recipe can't be used before its tools can be had. A tool already held costs nothing and adds no step.
---------------------------------------------------------------------------
local toolKeys = {}
local function ToolKeys(recipeID)
    local keys = toolKeys[recipeID]
    if not keys then
        keys = {}
        for key in (PH.RecipeTools[recipeID] or ""):gmatch("-?%d+") do keys[#keys + 1] = tonumber(key) end
        toolKeys[recipeID] = keys
    end
    return keys
end

local LearnFrom

-- How the character of `x` gets the tool of a key: "held", { key, buy, price } for one a vendor sells,
-- { key, make, item, from, known, how, guess, learnAt } for one its profession makes, false when there is no way.
local function ToolWay(x, key)
    local ways = x.toolWays
    if ways[key] ~= nil then return ways[key] end
    ways[key] = false                                     -- while worked out, so a self-requiring tool has no way
    local items, way = PH.ToolItems[key] or "", false
    for v in items:gmatch("%d+") do
        if x.holds(tonumber(v)) then way = "held" break end
    end
    if not way then
        for v in items:gmatch("%d+") do
            local item = tonumber(v)
            if PH.ToolPrice[item] then way = { key = key, buy = item, price = PH.ToolPrice[item] } break end
        end
    end
    if not way then
        for v in items:gmatch("%d+") do
            local item = tonumber(v)
            for _, id in ipairs(LineMakers(x.skillLine)[item] or {}) do
                local from, guess, how, known, learnAt = LearnFrom(x, id)
                if from and not (way and way.from <= from) then
                    way = { key = key, make = id, item = item, from = from, guess = guess, how = how, known = known,
                        learnAt = learnAt }
                end
            end
        end
    end
    ways[key] = way
    return way
end

-- The skill from which the character of `x` can craft a recipe (now for a known one, else where it is learned, and
-- no sooner than a missing tool can be made); nil for one it can't use. Then: estimate?, how, known, learn skill.
function LearnFrom(x, id)
    local spec = PH.RecipeSpecialization[id]
    if (spec and not x.hasSpec(spec)) or OtherFaction(id, x.faction) then return end
    local known = x.known(id) or Starter(id) or false
    local from, guess, how, learnAt = x.from, nil, nil, nil
    if not known then
        learnAt, guess, how = x.learnable(x, id)
        if not learnAt then return end
        from = learnAt
    end
    for _, key in ipairs(ToolKeys(id)) do
        local way = ToolWay(x, key)
        if not way then return end
        if way ~= "held" and way.make then from = math.max(from, way.from) end
    end
    return from, guess, how, known, learnAt
end

---------------------------------------------------------------------------
-- Candidates and their prices
---------------------------------------------------------------------------
-- Prices the candidates for Cheapest: c.mats is one craft's reagents at o.unit's prices (less the share o.factor
-- says is already held), c.unpriced is true when a reagent has no price. A reagent nothing prices takes the cost of
-- making it with a candidate, else UNPRICED. For Fewest crafts every craft counts one.
local function PriceCandidates(o, list)
    if not o.unit then
        for _, c in ipairs(list) do c.cost = CraftsCost(c.id) end
        return
    end
    local makers = {}
    for _, c in ipairs(list) do
        local item = PH.RecipeOutputs[c.id]
        if item then
            makers[item] = makers[item] or {}
            table.insert(makers[item], c)
        end
    end
    -- A reagent's recipe a trainer teaches counts as craftable from the skill it is taught at, so a craft's cost
    -- doesn't jump the day the recipe is learned. Prices are kept per stretch of skill between those skills.
    local teach, marks = {}, {}
    for item, ids in pairs(LineMakers(o.skillLine)) do
        for _, id in ipairs(PH.ReagentUses[item] and ids or {}) do
            if PH.RecipeYellow[id] and not CanCraft(o, id) and not (o.skipped and o.skipped[id]) then
                local from, _, how = LearnFrom(o, id)
                if from and how == "trainer" then
                    teach[id] = from
                    marks[#marks + 1] = from
                end
            end
        end
    end
    table.sort(marks)
    local function Mark(skill)
        local at = 0
        for _, m in ipairs(marks) do
            if m > skill then break end
            at = m
        end
        return at
    end
    local memos, busy, Mats = {}, {}, nil
    local function Unit(itemID, at)
        local memo = memos[at]
        if not memo then memo = {} memos[at] = memo end
        if memo[itemID] ~= nil then return memo[itemID] or nil end
        local unit = o.unit(itemID)
        if not unit and makers[itemID] and not busy[itemID] then
            busy[itemID] = true
            for _, c in ipairs(makers[itemID]) do
                local cost, unpriced = Mats(c.id, at)
                local each = cost / Made(c.id)
                if not unpriced and not (unit and unit <= each) then unit = each end
            end
            busy[itemID] = nil
        end
        if not busy[itemID] then
            busy[itemID] = true
            for _, id in ipairs(LineMakers(o.skillLine)[itemID] or {}) do
                if CanCraft(o, id) or (teach[id] and teach[id] <= at) then
                    local cost, unpriced = Mats(id, at)
                    local each = cost / Made(id)
                    if not unpriced and not (unit and unit <= each) then unit = each end
                end
            end
            busy[itemID] = nil
        end
        memo[itemID] = unit or false
        return unit
    end
    function Mats(id, at)
        local total, unpriced = 0, false
        for _, r in ipairs(ReagentsOf(id)) do
            local unit = Unit(r.itemID, at)
            if unit then
                total = total + unit * r.qty * (o.factor and o.factor[r.itemID] or 1)
            else
                total, unpriced = total + UNPRICED * r.qty, true
            end
        end
        return total, unpriced
    end
    for _, c in ipairs(list) do
        local byMark = {}
        function c.priceAt(skill)
            local at = Mark(skill)
            local e = byMark[at]
            if not e then
                e = {}
                e.mats, e.unpriced = Mats(c.id, at)
                e.cost = math.max(1, e.mats)
                byMark[at] = e
            end
            return e.mats, e.cost, e.unpriced
        end
        c.mats, c.cost, c.unpriced = c.priceAt(math.max(o.from, c.from or 0))
    end
end

-- What a craft's materials typically cost across the profession: the cost of switching recipes is set from it.
local function TypicalMats(o, ids)
    local all = {}
    for _, id in ipairs(ids) do
        local total = 0
        for _, r in ipairs(ReagentsOf(id)) do
            local unit = o.unit(r.itemID)
            total = unit and total and total + unit * r.qty
        end
        if total then all[#all + 1] = total end
    end
    table.sort(all)
    return all[math.ceil(#all / 2)] or 0
end

-- The recipes the route may use: { id, from, gray, cost, learn (one-time cost), known, how, guess, chance[skill],
-- point[skill] (what a point of skill there counts as) }. None with a cooldown, of another specialization, skipped
-- or already gray.
local function Candidates(o)
    local out, every = {}, {}
    for _, id in ipairs(LineRecipes(o.skillLine)) do
        local spec = PH.RecipeSpecialization[id]
        local gray = PH.RecipeGray[id]
        if PH.RecipeYellow[id] and gray and not PH.CooldownData[id] and not (spec and not o.hasSpec(spec))
                and not (o.skipped and o.skipped[id]) then
            local from, guess, how, known, learnAt = LearnFrom(o, id)
            if from then every[#every + 1] = id end
            if from and gray > o.from then
                local c = { id = id, from = from, gray = gray, learn = known and 0 or o.learnCost(id, how), known = known,
                    how = how, guess = guess, learnAt = learnAt, chance = {} }
                for s = o.from, o.to - 1 do
                    c.chance[s] = s >= from and SkillUpChance(id, s, o.bonus) or 0
                end
                out[#out + 1] = c
            end
        end
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    PriceCandidates(o, out)
    if o.unit then o.typical = TypicalMats(o, every) end
    for _, c in ipairs(out) do
        c.point = {}
        for s = o.from, o.to - 1 do
            local chance = c.chance[s]
            if chance > 0 then
                local cost = c.cost
                if c.priceAt then cost = select(2, c.priceAt(s)) end
                c.point[s] = cost / chance
            end
        end
    end
    -- [skill] = the indexes of the candidates that give a skill up there.
    o.active = {}
    for s = o.from, o.to - 1 do o.active[s] = {} end
    for i, c in ipairs(out) do
        for s = math.max(o.from, c.from), math.min(c.gray, o.to) - 1 do
            if c.chance[s] > 0 then table.insert(o.active[s], i) end
        end
    end
    return out
end

-- The cap of the rank a skill is leveled in: 75 below 75, 150 from 75, and so on.
function Route.Bracket(skill)
    for _, rank in ipairs(RANKS) do
        if skill < rank.cap then return rank.cap end
    end
    return MAX_SKILL
end

---------------------------------------------------------------------------
-- The solver: the cheapest way through skill points a .. b-1 (dynamic programming over (skill, recipe in hand)).
-- A recipe's one-time cost and the cost of switching are paid each time the route turns to it.
---------------------------------------------------------------------------
local function Solve(o, list, a, b, points, costs)
    local n = #list
    local SWITCH, GAP, active = o.switch, o.gap, o.active
    local cur, back = {}, {}
    for i = 0, n do cur[i] = math.huge end              -- index 0 is the gap
    if a == o.from and o.current then                    -- the recipe in hand is already turned to
        for i, c in ipairs(list) do
            if c.id == o.current then cur[i] = 0 end
        end
    end
    local best, bestIndex = 0, -1
    for s = a, b - 1 do
        local row, nextBest, nextIndex = {}, math.huge, 0
        local at = active[s]
        for k = 0, #at do
            local i = at[k] or 0
            local c = list[i]
            local turn = best + (c and c.learn or 0) + SWITCH
            local value
            if cur[i] <= turn then
                value, row[i] = cur[i], i
            else
                value, row[i] = turn, bestIndex
            end
            value = value + (c and c.point[s] or GAP)
            cur[i] = value
            if value < nextBest then nextBest, nextIndex = value, i end
        end
        back[s] = row
        best, bestIndex = nextBest, nextIndex
    end
    local i = bestIndex
    for s = b - 1, a, -1 do
        local c = list[i]
        points[s] = c or false
        costs[s] = c and c.point[s] or GAP
        i = back[s][i]
    end
end

-- The route's points as stretches { c, from, to, crafts, part, block }, in skill order.
local function Stretches(o, points, fixed)
    local out, last = {}, nil
    for s = o.from, o.to - 1 do
        local block = fixed[s]
        local c = block and block.c or points[s] or nil
        if not (last and last.c == c and last.block == block) then
            last = { c = c, from = s, to = s, crafts = 0, part = block and true or nil, block = block }
            out[#out + 1] = last
        end
        last.to = s + 1
        if block then
            last.crafts = block.crafts
        elseif c then
            last.crafts = last.crafts + 1 / c.chance[s]
        end
    end
    return out
end

---------------------------------------------------------------------------
-- Parts: a reagent the later steps use, made by the route itself where its crafts still give skill-ups
---------------------------------------------------------------------------
local function PartMakers(list)
    local makers = {}
    for _, c in ipairs(list) do
        local item = PH.RecipeOutputs[c.id]
        if item and PH.ReagentUses[item] and not (makers[item] and makers[item].from <= c.from) then makers[item] = c end
    end
    return makers
end

local function CraftsFrom(st, a)
    if a <= st.from then return st.crafts end
    if st.part then return st.crafts * (st.to - a) / (st.to - st.from) end
    local crafts = 0
    for s = a, st.to - 1 do crafts = crafts + 1 / st.c.chance[s] end
    return crafts
end

-- How many crafts of each part's recipe the steps need: [candidate] = { crafts, first, tool }.
local function Demand(o, stretches, makers, byId)
    local need = {}
    for _, st in ipairs(stretches) do
        for _, r in ipairs(st.c and ReagentsOf(st.c.id) or {}) do
            local maker = makers[r.itemID]
            if maker and maker ~= st.c and st.to > maker.from then
                local first = math.max(st.from, maker.from)
                local d = need[maker]
                if not d then d = { crafts = 0, first = first } need[maker] = d end
                d.crafts = d.crafts + CraftsFrom(st, first) * r.qty / Made(maker.id)
                d.first = math.min(d.first, first)
            end
        end
    end
    -- One craft of each tool the steps need that the character lacks and its profession makes.
    local wanted = {}
    for _, st in ipairs(stretches) do
        for _, key in ipairs(st.c and ToolKeys(st.c.id) or {}) do
            local way = ToolWay(o, key)
            local maker = way and way ~= "held" and way.make and byId[way.make]
            if maker and maker ~= st.c and not wanted[maker] then
                wanted[maker] = true
                local d = need[maker]
                if not d then d = { crafts = 0, first = st.from } need[maker] = d end
                d.crafts, d.first, d.tool = d.crafts + 1, math.min(d.first, st.from), true
            end
        end
    end
    for _, st in ipairs(stretches) do
        local d = st.c and not st.part and need[st.c]
        if d and st.from <= d.first then d.crafts = d.crafts - st.crafts end
    end
    -- Parts already held need no crafts.
    for c, d in pairs(o.held and need or {}) do
        if not d.tool then
            d.crafts = d.crafts - o.held(PH.RecipeOutputs[c.id]) / Made(c.id)
            if d.crafts <= 0 then need[c] = nil end
        end
    end
    return need
end

-- Making a part instead of buying it pays only while its skill-ups are worth more than what making it costs over
-- its price.
local function PartExtra(o, c)
    local unit = o.unit and o.unit(PH.RecipeOutputs[c.id])
    return unit and math.max(0, c.mats - unit * Made(c.id)) or 0
end

-- Where the parts are made: a block { c, from, to, crafts } per part, at the start that saves the most, no later
-- than its first user. Earlier recipes choose first; blocks never overlap.
local function PlaceBlocks(o, need, costs)
    local order = {}
    for c in pairs(need) do order[#order + 1] = c end
    table.sort(order, function(x, y) if x.from ~= y.from then return x.from < y.from end return x.id < y.id end)
    local blocks, taken = {}, {}
    for _, c in ipairs(order) do
        local d = need[c]
        local extra = PartExtra(o, c)
        local pick, pickSaved = nil, 0
        for x = math.max(o.from, c.from), math.min(d.first, c.gray - 1, o.to - 1) do
            local s, crafts, saved = x, 0, 0
            while s < o.to and s < c.gray and not taken[s] do
                local one = 1 / c.chance[s]
                if crafts + one > d.crafts + (d.tool and 0 or 0.5) then break end
                crafts, saved, s = crafts + one, saved + costs[s] - one * extra, s + 1
            end
            if saved > pickSaved then
                pick, pickSaved = { c = c, from = x, to = s, crafts = crafts, tool = d.tool and PH.RecipeOutputs[c.id] or nil }, saved
            end
        end
        if pick then
            blocks[#blocks + 1] = pick
            for s = pick.from, pick.to - 1 do taken[s] = pick end
        end
    end
    table.sort(blocks, function(x, y) return x.from < y.from end)
    return blocks, taken
end

local function SameBlocks(a, b)
    if #a ~= #b then return false end
    for i, x in ipairs(a) do
        local y = b[i]
        if x.c ~= y.c or x.from ~= y.from or x.to ~= y.to then return false end
    end
    return true
end

-- The rank steps the route passes: { kind = "rank", rank, cap, skill, level, bracket }.
local function RankSteps(o)
    local out = {}
    local levels = RANK_LEVELS[o.skillLine] or CRAFTING_LEVELS
    for i, rank in ipairs(RANKS) do
        local below = RANKS[i - 1] and RANKS[i - 1].cap or 0
        if rank.cap > o.maxRank and o.to > below then
            local skill = i == #RANKS and ARTISAN_QUEST_SKILL[o.skillLine] or rank.skill
            out[#out + 1] = { kind = "rank", rank = i, cap = rank.cap, skill = math.max(o.from, skill), level = levels[i],
                bracket = math.max(below, RANKS[1].cap) }
        end
    end
    return out
end

-- The route for one profession. `o`: skillLine, from, to, maxRank, bonus, faction, known(id), hasSpec(id),
-- holds(item), held(item), skipped, current, and for Cheapest: unit(item), factor, learnCost(id, how).
-- Steps, in order, none crossing a rank's cap:
--   { kind = "craft", recipeID, from, to, crafts, bracket, learn, how, learnSkill, guess }
--   { kind = "part", ... }  the same, for a part the later steps use (with `tool`: one craft of a tool)
--   { kind = "rank", rank, cap, skill, level, bracket }
--   { kind = "gap", from, to, bracket }
function Route:Build(o)
    o.to = o.to or MAX_SKILL
    o.learnCost = o.learnCost or function() return 0 end
    o.learnable = o.learnable or Learnable
    o.holds = o.holds or function() return false end
    o.toolWays = {}
    local list = Candidates(o)
    local makers = PartMakers(list)
    local byId = {}
    for _, c in ipairs(list) do byId[c.id] = c end
    o.switch, o.gap = SWITCH_COST, GAP_COST
    if o.unit then o.switch, o.gap = o.typical * SWITCH_SHARE, GAP_COPPER end

    local plain, costs = {}, {}
    Solve(o, list, o.from, o.to, plain, costs)
    local points, blocks, fixed = plain, {}, {}
    local stretches = Stretches(o, points, fixed)
    for _ = 1, ROUNDS do
        local newBlocks, taken = PlaceBlocks(o, Demand(o, stretches, makers, byId), costs)
        if SameBlocks(newBlocks, blocks) then break end
        blocks, fixed, points = newBlocks, taken, {}
        local a = o.from
        for s = o.from, o.to do                          -- solve each run of points between the blocks
            if s == o.to or fixed[s] then
                if s > a then Solve(o, list, a, s, points, {}) end
                a = s + 1
            end
        end
        stretches = Stretches(o, points, fixed)
    end

    local steps, crafts, learned = {}, 0, {}
    local ranks, nextRank = RankSteps(o), 1
    for _, whole in ipairs(stretches) do
        local a = whole.from
        while a < whole.to do                            -- cut at each rank's cap
            local cap = Route.Bracket(a)
            local b = math.min(whole.to, cap)
            while ranks[nextRank] and ranks[nextRank].skill <= a do
                steps[#steps + 1] = ranks[nextRank]
                nextRank = nextRank + 1
            end
            local c = whole.c
            if c then
                local n = CraftsFrom(whole, a) - (b < whole.to and CraftsFrom(whole, b) or 0)
                steps[#steps + 1] = { kind = whole.part and "part" or "craft", recipeID = c.id, from = a, to = b,
                    crafts = n, bracket = cap, learn = not c.known and not learned[c] or nil, how = c.how,
                    learnSkill = c.learnAt, guess = c.guess, tool = whole.block and whole.block.tool or nil }
                learned[c] = true
                crafts = crafts + n
            else
                steps[#steps + 1] = { kind = "gap", from = a, to = b, bracket = cap }
            end
            a = b
        end
    end
    for i = nextRank, #ranks do steps[#steps + 1] = ranks[i] end
    return { skillLine = o.skillLine, from = o.from, to = o.to, crafts = crafts, steps = steps, bonus = o.bonus,
        faction = o.faction }
end

---------------------------------------------------------------------------
-- Costs
---------------------------------------------------------------------------
-- What a recipe item or skill book costs at its vendor, in copper; nil while the item has not loaded.
local function BookPrice(item)
    local price = PH.Prices:VendorUnit(item)
    if price then return price end
    local sell = select(11, C_Item.GetItemInfo(item))
    if sell then return sell * RECIPE_MARKUP end
    C_Item.RequestLoadItemDataByID(item)
end

-- What learning a recipe costs once: the trainer's price, or the recipe item's at its vendor.
local function LearnCost(recipeID, how)
    if how == "trainer" then
        local _, cost = TrainerLearn(recipeID)
        return cost or 0
    end
    local best
    for _, item in ipairs(RecipeItemsOf(recipeID)) do
        local price = BookPrice(item)
        if price and not (best and best <= price) then best = price end
    end
    return best or 0
end

-- What training a rank step costs, the skill book it is learned from, and whether the price is 1.12's.
local function RankCost(skillLine, s)
    if s.rank == #RANKS and ARTISAN_QUEST_SKILL[skillLine] then return 0 end
    local book = RankBook(skillLine, s.cap)
    if book then return BookPrice(book), book end
    local cost, seen = RankPrice(skillLine, s.cap)
    return cost, nil, cost and not seen or nil
end

-- Tops a part step up by the few crafts the steps after it are short of once counts are whole crafts.
local TOP_UP = 3
local function RoundCounts(route)
    local need, makes, last = {}, {}, {}
    for _, s in ipairs(route.steps) do
        if s.recipeID then
            s.count = math.ceil(s.crafts - 1e-6)
            for _, r in ipairs(ReagentsOf(s.recipeID)) do need[r.itemID] = (need[r.itemID] or 0) + r.qty * s.count end
            if s.kind == "part" then
                local item = PH.RecipeOutputs[s.recipeID]
                makes[item], last[item] = (makes[item] or 0) + s.count * Made(s.recipeID), s
            end
        end
    end
    for item, s in pairs(last) do
        local short = math.ceil(((need[item] or 0) - makes[item]) / Made(s.recipeID))
        if short > 0 and short <= TOP_UP then s.count = s.count + short end
    end
end

-- The recipe to make a reagent with instead of buying it, when that costs less (or it has no price).
local function Maker(route, c, itemID, learned, teach, skill)
    local price, best, bestEach, bestWay = c.buy(itemID), nil, nil, nil
    for _, id in ipairs(LineMakers(route.skillLine)[itemID] or {}) do
        local way = not (learned[id] or CanCraft(c, id)) and teach(id, skill) or nil
        if learned[id] or CanCraft(c, id) or way then
            local cost = 0
            for _, r in ipairs(ReagentsOf(id)) do
                local unit = c.unit(r.itemID)
                cost = unit and cost and cost + unit * r.qty
            end
            local each = cost and cost / Made(id)
            if each and not (price and price <= each) and not (bestEach and bestEach <= each) then
                best, bestEach, bestWay = id, each, way
            end
        end
    end
    return best, bestWay
end

-- What a step crafted for its skill-ups makes is kept for the later steps that use it (s.kept, in items).
local function KeepForLaterSteps(steps)
    local pool = {}
    for _, s in ipairs(steps) do
        if s.recipeID then
            for _, r in ipairs(ReagentsOf(s.recipeID)) do
                local need = r.qty * s.count
                for _, p in ipairs(pool[r.itemID] or {}) do
                    local take = math.min(need, p.left)
                    p.left, p.step.kept, need = p.left - take, p.step.kept + take, need - take
                end
            end
            s.kept = 0
            local item = PH.RecipeOutputs[s.recipeID]
            if item then
                pool[item] = pool[item] or {}
                table.insert(pool[item], { step = s, left = math.floor(s.count * Made(s.recipeID)) })
            end
        end
    end
end

-- Prices a route and totals its materials. `c`: unit, buy, held, holds, known, hasSpec, skipped, faction,
-- makeParts, ownedFree, learnCost, rankCost, old. Each craft/part step gets count, mats { { itemID, need, parts,
-- buy, have, cost } }, cost, unpriced, learnCost. The route gets brackets { cap, cost, learn, items, recipes } and
-- cost, unpriced, oldDays.
function Route:Price(route, c)
    local planned = {}
    for _, s in ipairs(route.steps) do
        if not s.extra then planned[#planned + 1] = s end
    end
    route.steps = planned
    RoundCounts(route)
    KeepForLaterSteps(planned)
    local parts, held, brackets, byCap = {}, {}, {}, {}
    local steps, learned, making = {}, {}, {}
    local function Bracket(cap)
        local b = byCap[cap]
        if not b then
            b = { cap = cap, cost = 0, learn = 0, items = {}, byItem = {}, recipes = {} }
            byCap[cap] = b
            brackets[#brackets + 1] = b
        end
        return b
    end
    route.cost, route.unpriced, route.oldDays = 0, nil, nil
    local x = { skillLine = route.skillLine, from = route.from, known = c.known, hasSpec = c.hasSpec, learnable = Learnable,
        holds = c.holds or function() return false end, faction = route.faction, toolWays = {} }
    local tooled, madeItem = {}, {}
    local function Teach(id, skill)
        if not PH.RecipeYellow[id] or (c.skipped and c.skipped[id]) then return end
        local from, guess, how, _, learnAt = LearnFrom(x, id)
        if from and how == "trainer" and from <= skill then return { guess = guess, learnAt = learnAt } end
    end
    local function MissingTool(key)
        for v in (PH.ToolItems[key] or ""):gmatch("%d+") do
            if madeItem[tonumber(v)] then return end
        end
        local way = ToolWay(x, key)
        return way and way ~= "held" and way or nil
    end
    local function Step(s)
        local b = Bracket(s.bracket)
        if s.recipeID then
            for _, key in ipairs(ToolKeys(s.recipeID)) do
                local way = not tooled[key] and MissingTool(key)
                tooled[key] = true
                if way and way.buy then
                    Step({ kind = "buy", extra = true, itemID = way.buy, price = way.price, from = s.from, to = s.from,
                        bracket = s.bracket })
                elseif way then
                    Step({ kind = "part", extra = true, tool = way.item, recipeID = way.make, from = s.from, to = s.from,
                        crafts = 1, count = 1, bracket = s.bracket, kept = 0, learn = not (way.known or learned[way.make]) or nil,
                        how = way.how, learnSkill = way.learnAt, guess = way.guess })
                end
            end
            if PH.RecipeOutputs[s.recipeID] then madeItem[PH.RecipeOutputs[s.recipeID]] = true end
            -- First the reagents cheaper to make: each a step of its own, ahead of this one.
            for _, r in ipairs(c.makeParts and ReagentsOf(s.recipeID) or {}) do
                if held[r.itemID] == nil then held[r.itemID] = c.held(r.itemID) end
                local short = r.qty * s.count - (parts[r.itemID] or 0) - held[r.itemID]
                local maker, way
                if short > 0 and not making[r.itemID] then maker, way = Maker(route, c, r.itemID, learned, Teach, s.from) end
                if maker then
                    local n = math.ceil(short / Made(maker) - 1e-6)
                    making[r.itemID] = true
                    Step({ kind = "part", extra = true, recipeID = maker, from = s.from, to = s.from, crafts = n, count = n,
                        bracket = s.bracket, kept = 0, learn = way and true or nil, how = way and "trainer" or nil,
                        learnSkill = way and way.learnAt or nil, guess = way and way.guess or nil })
                    making[r.itemID] = nil
                end
            end
            learned[s.recipeID] = true
            s.mats, s.cost, s.unpriced = {}, 0, nil
            for i, r in ipairs(ReagentsOf(s.recipeID)) do
                local need = r.qty * s.count
                local fromParts = math.min(parts[r.itemID] or 0, need)
                parts[r.itemID] = (parts[r.itemID] or 0) - fromParts
                local buy = need - fromParts
                if held[r.itemID] == nil then held[r.itemID] = c.held(r.itemID) end
                local have = math.min(held[r.itemID], buy)
                held[r.itemID] = held[r.itemID] - have
                local charged = c.ownedFree and buy - have or buy
                local unit = c.unit(r.itemID)
                local cost = unit and unit * charged or 0
                if not unit and charged > 0 then s.unpriced = true end
                local days = unit and charged > 0 and c.old(r.itemID)
                if days then route.oldDays = math.max(route.oldDays or 0, days) end
                s.cost = s.cost + cost
                s.mats[i] = { itemID = r.itemID, need = need, parts = fromParts, buy = buy, have = have, cost = cost }
                if buy > 0 then
                    local e = b.byItem[r.itemID]
                    if not e then
                        e = { itemID = r.itemID, need = 0, have = 0, cost = 0 }
                        b.byItem[r.itemID] = e
                        b.items[#b.items + 1] = e
                    end
                    e.need, e.have, e.cost = e.need + buy, e.have + have, e.cost + cost
                end
            end
            local item = PH.RecipeOutputs[s.recipeID]
            if s.kind == "part" then
                parts[item] = (parts[item] or 0) + math.floor(s.count * Made(s.recipeID))
            elseif item and s.kept > 0 then
                parts[item] = (parts[item] or 0) + s.kept
            end
            s.learnCost = s.learn and c.learnCost(s.recipeID, s.how) or nil
            if s.learn then b.recipes[#b.recipes + 1] = s end
            b.cost, b.learn = b.cost + s.cost, b.learn + (s.learnCost or 0)
            route.cost = route.cost + s.cost + (s.learnCost or 0)
            route.unpriced = route.unpriced or s.unpriced
        elseif s.kind == "rank" then
            s.cost, s.book, s.classic = c.rankCost(route.skillLine, s)
            if s.cost then
                b.learn = b.learn + s.cost
                route.cost = route.cost + s.cost
            end
        elseif s.kind == "buy" then
            s.cost = s.price
            b.items[#b.items + 1] = { itemID = s.itemID, need = 1, have = 0, cost = s.price }
            b.cost = b.cost + s.price
            route.cost = route.cost + s.price
        end
        steps[#steps + 1] = s
    end
    for _, s in ipairs(planned) do Step(s) end
    route.steps = steps
    route.brackets = brackets
end

---------------------------------------------------------------------------
-- Kept plans. Once the player levels along a route (a skill-up while it is shown), its steps are kept in
-- PH.db.route.plans[guid][skill line] = { goal, from, time, steps }, and Route:For gives that route back, moved on
-- to the skill now and priced at today's prices, until Route:Forget. Worked out again at every new price, the
-- list would change under players who had bought its materials.
---------------------------------------------------------------------------
local PLAN_FIELDS = { "kind", "recipeID", "from", "to", "crafts", "bracket", "learn", "how", "learnSkill", "guess", "tool",
    "rank", "cap", "skill", "level" }

local function SavePlan(route)
    local steps = {}
    for _, s in ipairs(route.steps) do
        if not s.extra then
            local copy = {}
            for _, k in ipairs(PLAN_FIELDS) do copy[k] = s[k] end
            steps[#steps + 1] = copy
        end
    end
    store("plans", route.who.guid, true)[route.skillLine] = { goal = route.goal, from = route.from, time = route.time,
        steps = steps }
end

function Route:Lock(route)
    route.locked = true
    SavePlan(route)
end

function Route:IsKept(who)
    local own = store("plans", who.guid)
    return own and own[who.skillLine] ~= nil
end

function Route:Forget(who)
    local own = store("plans", who.guid)
    if own then
        own[who.skillLine] = nil
        if next(own) == nil then PH.db.route.plans[who.guid] = nil end
    end
end

local function Restore(self, who, goal, plan, c, o, priced)
    local steps = {}
    for _, p in ipairs(plan.steps) do
        if not (p.kind == "rank" and p.cap <= who.maxRank) then
            local s = {}
            for _, k in ipairs(PLAN_FIELDS) do s[k] = p[k] end
            if s.learn and who.known(s.recipeID) then s.learn = nil end
            steps[#steps + 1] = s
        end
    end
    local route = { skillLine = who.skillLine, from = plan.from, to = MAX_SKILL, steps = steps, bonus = who.bonus,
        faction = who.faction, priced = priced, goal = goal, who = who, context = c, locked = true, time = plan.time }
    if o.from > plan.from then return self:Advance(route, o.from) and route or nil end
    self:Price(route, c)
    for _, s in ipairs(route.steps) do
        if s.kind ~= "rank" then
            SavePlan(route)
            return route
        end
    end
end

-- What working a kept route out again would save, in copper; nil when the new route is the same or saves next to
-- nothing. Both are counted at what is still to buy.
local SAVING_MIN, SAVING_SHARE = 100, 0.01
function Route:Better(route)
    if not (route.locked and route.priced) or route.goal == "crafts" then return end
    local fresh = self:For(route.who, route.goal, true)
    local function crafts(r)
        local out = {}
        for _, s in ipairs(r.steps) do
            if s.recipeID and not s.extra then out[#out + 1] = s end
        end
        return out
    end
    local a, b = crafts(route), crafts(fresh)
    local same = #a == #b
    for i = 1, same and #a or 0 do
        if a[i].recipeID ~= b[i].recipeID or a[i].from ~= b[i].from or a[i].to ~= b[i].to then same = false break end
    end
    if same then return end
    local function outlay(r)
        self:Price(r, setmetatable({ ownedFree = true }, { __index = r.context }))
        local cost, unpriced = r.cost, r.unpriced
        self:Price(r, r.context)
        return cost, unpriced
    end
    local old, oldUnpriced = outlay(route)
    local new, newUnpriced = outlay(fresh)
    if newUnpriced and not oldUnpriced then return end
    local saving = old - new
    return saving >= math.max(SAVING_MIN, math.abs(old) * SAVING_SHARE) and saving or nil
end

---------------------------------------------------------------------------
-- Whose route
---------------------------------------------------------------------------
-- The subject for character record `ch` (PH.db.chars[guid]) and a skill line it has: guid, own, skillLine, rank,
-- maxRank, bonus, faction, known(id), hasSpec(id). nil when the profession is not one with a route or is maxed.
function Route.Subject(guid, ch, skillLine)
    local p = ch and ch.profs and ch.profs[skillLine]
    if not (p and COVERED[skillLine]) then return end
    local own = guid == UnitGUID("player")
    local set = {}
    for _, id in ipairs(PH.Codec.DecodeList(ch.known and ch.known[skillLine])) do set[id] = true end
    return {
        guid = guid, own = own, skillLine = skillLine, rank = p.rank or 0, maxRank = p.max or 0,
        bonus = own and Route.OwnBonus() or (ch.bonus or 0), faction = ch.faction,
        known = function(id) return set[id] == true or (own and IsPlayerSpell(id)) end,
        hasSpec = function(id) return p.spec == id or (own and IsPlayerSpell(id)) end,
    }
end

-- How many of an item `who` holds toward its route: bags and bank for the logged-in character; 0 for an alt.
local function HeldBy(who, itemID)
    if not (who.own and itemID) then return 0 end
    return C_Item.GetItemCount(itemID, true) or 0
end

-- The route of `who` from its skill now, priced. `goal` is "cheapest" or "crafts"; without a price addon the route
-- is the one with the fewest crafts and carries no costs (route.priced false). A kept plan is given back in place
-- of a new route, unless `fresh`.
function Route:For(who, goal, fresh)
    local P = PH.Prices
    local priced = P:Available()
    local function Unit(itemID) return (P:ReagentUnit(itemID)) end
    local function Buy(itemID) return (P:BuyUnit(itemID)) end
    local function Held(itemID) return HeldBy(who, itemID) end
    local function Holds(itemID) return HeldBy(who, itemID) > 0 end
    local function OldDays(itemID)
        local _, source = P:ReagentUnit(itemID)
        return source == "auction" and P:OldDays(itemID) or nil
    end
    local ownedFree = PH.db.settings.ownedFree
    local skipped = self:Skipped(who)
    local o = { skillLine = who.skillLine, from = math.max(1, who.rank), maxRank = who.maxRank, bonus = who.bonus,
        faction = who.faction, holds = Holds, known = who.known, hasSpec = who.hasSpec, skipped = skipped,
        current = Current(who, who.skillLine), held = Held }
    local c = { unit = priced and Unit or function() end, buy = priced and Buy or function() end, held = Held,
        holds = Holds, ownedFree = ownedFree, skipped = skipped, known = who.known, hasSpec = who.hasSpec,
        makeParts = priced and goal ~= "crafts", learnCost = LearnCost, rankCost = RankCost, old = OldDays }
    local route
    local plan = not fresh and store("plans", who.guid)
    plan = plan and plan[who.skillLine]
    if plan and plan.goal == goal and o.from >= plan.from then
        route = Restore(self, who, goal, plan, c, o, priced)
        if route then return route end
        self:Forget(who)
    end
    if priced and goal ~= "crafts" then
        o.unit, o.learnCost = Unit, LearnCost
        if ownedFree then
            -- What is held is free only as far as it goes: each pass prices a reagent by the share of it the pass
            -- before had to buy, starting from "free if any is held".
            o.factor = setmetatable({}, { __index = function(t, itemID)
                local share = Held(itemID) > 0 and 0 or 1
                t[itemID] = share
                return share
            end })
            for _ = 1, 2 do
                route = self:Build(o)
                self:Price(route, c)
                local need, have = {}, {}
                for _, b in ipairs(route.brackets) do
                    for _, e in ipairs(b.items) do
                        need[e.itemID], have[e.itemID] = (need[e.itemID] or 0) + e.need, (have[e.itemID] or 0) + e.have
                    end
                end
                for itemID, n in pairs(need) do o.factor[itemID] = (n - have[itemID]) / n end
            end
        end
    end
    route = self:Build(o)
    self:Price(route, c)
    route.priced, route.goal, route.who = priced, goal, who
    route.context = c
    route.time = time()
    return route
end

function Route:Reprice(route) self:Price(route, route.context) end

-- Moves a route on to `skill` after skill-ups, without working it out again. False when no step is left.
function Route:Advance(route, skill)
    local steps, current = {}, nil
    for _, s in ipairs(route.steps) do
        if s.kind == "craft" and s.from < skill and s.to > skill then current = s.recipeID end
        if s.kind == "rank" then
            steps[#steps + 1] = s
            s.skill = math.max(s.skill, skill)
        elseif s.to > skill then
            if s.from < skill then
                if s.kind == "part" then
                    s.crafts = s.crafts * (s.to - skill) / (s.to - s.from)
                elseif s.kind == "craft" then
                    local crafts = 0
                    for at = skill, s.to - 1 do crafts = crafts + 1 / SkillUpChance(s.recipeID, at, route.bonus) end
                    s.crafts = crafts
                end
                s.from = skill
            end
            steps[#steps + 1] = s
        end
    end
    route.steps, route.from = steps, skill
    SetCurrent(route.who, route.skillLine, current)
    self:Reprice(route)
    for _, s in ipairs(steps) do
        if s.kind ~= "rank" then
            if route.locked then SavePlan(route) end
            return true
        end
    end
    if route.locked then self:Forget(route.who) end
    return false
end

-- Where to learn a step's recipe: a trainer or steady vendor source for waypoints (Sources:For entries).
function Route.LearnSource(step, faction)
    if not step.recipeID then return end
    for _, s in ipairs(PH.Sources:For(step.recipeID, faction)) do
        if (step.how == "trainer" and s.kind == "T") or (step.how == "vendor" and s.kind == "V" and not s.note) then
            return s
        end
    end
end
