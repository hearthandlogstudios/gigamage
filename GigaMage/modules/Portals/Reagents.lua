----------------------------------------------------------------
-- Reagent watch: counts against per-profile minimums, the badge state, and the merchant hint.
-- The class module lists the reagents (ns.ClassModule().reagents); this file is class neutral.
----------------------------------------------------------------
local _, ns = ...

local function Count(itemID)
	if C_Item and C_Item.GetItemCount then
		local ok, n = pcall(C_Item.GetItemCount, itemID)
		if ok and type(n) == "number" then return n end
	end
	return 0
end

-- { { key, itemID, name, have, min, low, buy } ... } for the current class, empty without a module.
function ns.ReagentStatus()
	local out = {}
	local mod = ns.ClassModule()
	if not (mod and mod.reagents and ns.profile) then return out end
	for _, r in ipairs(mod.reagents) do
		local have = Count(r.itemID)
		local min = tonumber(ns.profile[r.min]) or 0
		out[#out + 1] = {
			key = r.key, itemID = r.itemID, name = r.name,
			have = have, min = min, low = have < min, buy = math.max(0, min - have),
		}
	end
	return out
end

function ns.AnyReagentLow()
	for _, r in ipairs(ns.ReagentStatus()) do
		if r.low then return true end
	end
	return false
end

-- "low" (red) when any reagent is under its minimum, else "online" (green) when an alt answered
-- a ping, else "idle" (grey).
function ns.BadgeState()
	if ns.AnyReagentLow() then return "low" end
	if ns.AnyAltOnline and ns.AnyAltOnline() then return "online" end
	return "idle"
end

-- When a merchant window opens, print one line naming what to buy. Never buys.
local function MerchantItemID(i)
	if GetMerchantItemID then
		local ok, id = pcall(GetMerchantItemID, i)
		if ok and type(id) == "number" then return id end
	end
	if GetMerchantItemLink then
		local ok, link = pcall(GetMerchantItemLink, i)
		if ok and type(link) == "string" then return tonumber(link:match("item:(%d+)")) end
	end
end

function ns.MerchantHint()
	if not GetMerchantNumItems then return nil end
	local low = {}
	for _, r in ipairs(ns.ReagentStatus()) do
		if r.low then low[r.itemID] = r end
	end
	if next(low) == nil then return nil end
	local parts = {}
	for i = 1, GetMerchantNumItems() do
		local id = MerchantItemID(i)
		local r = id and low[id]
		if r then
			parts[#parts + 1] = string.format("%d %s (have %d, want %d)", r.buy, r.name, r.have, r.min)
			low[id] = nil
		end
	end
	if #parts == 0 then return nil end
	return "this merchant sells what you are low on. Buy " .. table.concat(parts, ", ") .. "."
end

ns.On("MERCHANT_SHOW", function()
	local line = ns.MerchantHint()
	if line then ns.Print(line) end
end)
