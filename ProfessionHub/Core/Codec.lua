-- ProfessionHub: compact ID lists. The stored form is also the future wire format:
-- spell IDs sorted ascending, base36, comma-joined ("1n5,1n8,..."), plus a 24-bit hash of the list.
local _, PH = ...

local Codec = {}
PH.Codec = Codec

local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"
local floor = math.floor

function Codec.ToB36(n)
    if n == 0 then return "0" end
    local s = ""
    while n > 0 do
        local d = n % 36 + 1
        s = DIGITS:sub(d, d) .. s
        n = floor(n / 36)
    end
    return s
end

function Codec.FromB36(s) return tonumber(s, 36) end

-- Order-independent input, canonical output: the same set always gives the same string and hash.
function Codec.EncodeList(ids)
    local sorted = {}
    for i, id in ipairs(ids) do sorted[i] = id end
    table.sort(sorted)
    local parts = {}
    for i, id in ipairs(sorted) do parts[i] = Codec.ToB36(id) end
    return table.concat(parts, ",")
end

function Codec.DecodeList(str)
    local out = {}
    for part in (str or ""):gmatch("[^,]+") do out[#out + 1] = tonumber(part, 36) end
    return out
end

-- Polynomial hash over the encoded string, kept below 2^24 so it stays exact in Lua's doubles.
function Codec.Hash(str)
    local h = 0
    for i = 1, #str do h = (h * 31 + str:byte(i)) % 16777216 end
    return h
end
