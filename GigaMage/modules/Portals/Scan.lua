----------------------------------------------------------------
-- Scanners shared by every class module: the spellbook and the bags.
-- Both are plain reads of public APIs (C_SpellBook, C_Container), safe at any time.
----------------------------------------------------------------
local _, ns = ...

-- Every active spell in the player's spellbook: { id, name, rank, icon }. Rank is the number in the
-- sub name ("Rank 3"), 0 when there is none. Ordered as the spellbook lists them.
function ns.ScanSpellbook()
	local out = {}
	local sb = C_SpellBook
	if not (sb and sb.GetNumSpellBookSkillLines and sb.GetSpellBookSkillLineInfo and sb.GetSpellBookItemInfo) then return out end
	local bank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
	local spellType = Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.Spell
	for line = 1, sb.GetNumSpellBookSkillLines() do
		local li = sb.GetSpellBookSkillLineInfo(line)
		if li and not li.shouldHide then
			for slot = li.itemIndexOffset + 1, li.itemIndexOffset + li.numSpellBookItems do
				local it = sb.GetSpellBookItemInfo(slot, bank)
				if it and not it.isPassive and (spellType == nil or it.itemType == spellType) then
					local id = it.spellID or it.actionID
					if id and it.name then
						local rank = tonumber((it.subName or ""):match("(%d+)")) or 0
						local icon = it.iconID
						if C_Spell and C_Spell.GetSpellTexture then icon = C_Spell.GetSpellTexture(id) or icon end
						out[#out + 1] = { id = id, name = it.name, rank = rank, icon = icon }
					end
				end
			end
		end
	end
	return out
end

-- Every item in the player's bags, merged by item id: { [itemID] = { id, name, count, icon } }.
function ns.ScanBags()
	local out = {}
	if not (C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerItemInfo) then return out end
	local lastBag = NUM_BAG_SLOTS or 4
	for bag = 0, lastBag do
		for slot = 1, C_Container.GetContainerNumSlots(bag) do
			local info = C_Container.GetContainerItemInfo(bag, slot)
			if info and info.itemID then
				local e = out[info.itemID]
				if not e then
					e = { id = info.itemID, name = info.itemName or "", count = 0, icon = info.iconFileID }
					out[info.itemID] = e
				end
				e.count = e.count + (info.stackCount or 1)
			end
		end
	end
	return out
end

-- Minimum level to use an item, and its name, from the client's item cache. C_Item.GetItemInfo
-- (itemMinLevel is its fifth result) returns nothing for an item the client has not cached; the
-- first miss asks the client to load it, and ITEM_DATA_LOAD_RESULT (see UI.lua) refreshes the
-- buttons. Returns nil, nil when the level cannot be resolved, and a level of 0 or 1 (no real
-- requirement) is also reported as nil so the UI shows nothing rather than a guess.
local requested = {}
ns.itemLoadRequested = requested

function ns.ItemMinLevel(itemID)
	if type(itemID) ~= "number" then return nil, nil end
	local name, level
	if C_Item and C_Item.GetItemInfo then
		local ok, n, _, _, _, lv = pcall(C_Item.GetItemInfo, itemID)
		if ok then name, level = n, lv end
	end
	if type(level) ~= "number" or type(name) ~= "string" then
		if not requested[itemID] and C_Item and C_Item.RequestLoadItemDataByID then
			requested[itemID] = true
			pcall(C_Item.RequestLoadItemDataByID, itemID)
		end
		return nil, nil
	end
	if level <= 1 then return nil, name end
	return level, name
end
