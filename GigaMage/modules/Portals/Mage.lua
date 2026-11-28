----------------------------------------------------------------
-- Mage class module.
--
-- A module is a table handed to ns.RegisterClass:
--   art        texture of the launcher button
--   reagents   { key, itemID, name, min = <profile field> }  watched by Reagents.lua
--   Actions()  the secure button list, in sections, built from the spellbook and the bags. A section
--              says how the ring shows it: style "button" puts each action on the ring as its own
--              round button, style "flyout" puts one group button on the ring that opens a radial
--              flyout of every action. reagent names the reagent whose count tints the button.
--
-- Spell and item facts:
--   * Study (spell 1302508) creates a Bundle of Scrolls (item 277651), costs one Light Feather
--     (item 17056), one hour cooldown. Confirmed on wowhead.com/forever.
--   * Rune of Teleportation 17031, Rune of Portals 17032 and Light Feather 17056 are confirmed on
--     wowhead.com/forever.
--   * Water, food, teleport and portal spells are found by spellbook name ("Conjure Water",
--     "Teleport: ...", "Portal: ...") so a Forever id that differs from Classic Era does not
--     matter. The Classic Era ids below only rank the conjure spells and are unverified on Forever.
--   * Scrolls are found by their known item ids plus the name prefix "Scroll of". Scrolls that are
--     not yet deciphered carry unrelated names and are not listed.
----------------------------------------------------------------
local _, ns = ...

local M = {}
ns.Mage = M

M.art = "Interface\\AddOns\\GigaMage\\Media\\mage_portal"

M.STUDY_SPELL = 1302508
M.BUNDLE_ITEM = 277651

M.reagents = {
	{ key = "teleport", itemID = 17031, name = "Rune of Teleportation", min = "minTeleport" },
	{ key = "portals",  itemID = 17032, name = "Rune of Portals",       min = "minPortals" },
	{ key = "feathers", itemID = 17056, name = "Light Feather",         min = "minFeathers" },
}

-- Lowest rank first.
local WATER_IDS = { 5504, 5505, 5506, 6127, 10138, 10139, 10140 }
local FOOD_IDS = { 587, 597, 990, 6129, 10144, 10145, 28612 }

-- The item each conjure rank creates. No API names the item a spell creates, so this is a static
-- table read from the "Create Item" effect on wowhead.com/forever/spell=<id> (item ids come from the
-- item links on those pages; the pages show no rank number or required level). The minimum level is
-- never stored here: UI asks the client for itemMinLevel of the created item and shows nothing if
-- it cannot be resolved.
M.CONJURE_ITEM = {
	[5504] = 5350, [5505] = 2288, [5506] = 2136, [6127] = 3772, [10138] = 8077, [10139] = 8078, [10140] = 8079,
	[587] = 5349, [597] = 1113, [990] = 1114, [6129] = 1487, [10144] = 8075, [10145] = 8076, [28612] = 22895,
}

local SCROLL_IDS = {}
for _, id in ipairs({
	215257, 275067, 274947, 213564, 275069,
	217495, 277484, 277483, 277487, 277485, 277488, 277489, 277486, 277490,
	277493, 277496, 277494, 277497, 277498, 277495, 277492, 277491, 217496,
	277504, 277499, 277500, 277501, 277502,
	M.BUNDLE_ITEM,
}) do SCROLL_IDS[id] = true end

local function Starts(name, prefix)
	return name:sub(1, #prefix) == prefix
end

-- Every known rank of a conjure spell, highest first. A rank is the number in the sub name
-- ("Rank 3"); a spell without one takes its place in the id list (lowest rank first in it), and
-- ties go to the higher spell id.
local function AllConjure(known, ids, prefix)
	local place = {}
	for i, id in ipairs(ids) do place[id] = i end
	local out, seen = {}, {}
	local function rank(s) return s.rank > 0 and s.rank or place[s.id] or 0 end
	for _, s in ipairs(known) do
		if not seen[s.id] and (place[s.id] or Starts(s.name, prefix)) then
			seen[s.id] = true
			out[#out + 1] = s
		end
	end
	table.sort(out, function(a, b)
		local ra, rb = rank(a), rank(b)
		if ra ~= rb then return ra > rb end
		return a.id > b.id
	end)
	return out
end

local function SpellAction(s, section, role)
	return { kind = "spell", id = s.id, name = s.name, icon = s.icon, section = section, role = role }
end

local function ByName(a, b) return a.name < b.name end

-- Returns an ordered list of { key, label, actions = { ... } }, empty sections left out.
function M.Actions()
	local known = ns.ScanSpellbook()
	local bags = ns.ScanBags()
	local sections = {}
	local function add(key, label, actions, style, reagent, short, noBadge)
		if #actions > 0 then
			sections[#sections + 1] = { key = key, label = label, actions = actions, style = style,
				reagent = reagent, short = short, noBadge = noBadge }
		end
	end

	-- Water and Food are flyout groups of every known rank, highest first. A rank carries the item
	-- it conjures so the flyout can show the level needed to use it.
	for _, def in ipairs({
		{ "water", "Conjure Water", WATER_IDS, "Water" },
		{ "food", "Conjure Food", FOOD_IDS, "Food" },
	}) do
		local acts = {}
		for _, sp in ipairs(AllConjure(known, def[3], def[2])) do
			local act = SpellAction(sp, def[1], def[1])
			act.levelItem = M.CONJURE_ITEM[sp.id]
			acts[#acts + 1] = act
		end
		add(def[1], def[2], acts, "flyout", nil, def[4], true)
	end

	local tele, port = {}, {}
	for _, s in ipairs(known) do
		if Starts(s.name, "Teleport:") then tele[#tele + 1] = SpellAction(s, "teleport")
		elseif Starts(s.name, "Portal:") then port[#port + 1] = SpellAction(s, "portal") end
	end
	table.sort(tele, ByName); table.sort(port, ByName)
	add("teleport", "Teleports", tele, "flyout", "teleport", "Tele")
	add("portal", "Portals", port, "flyout", "portals", "Port")

	local scrolls = {}
	for id, e in pairs(bags) do
		if SCROLL_IDS[id] or Starts(e.name, "Scroll of ") then
			local usable = true
			if C_Item and C_Item.IsUsableItem then
				local ok, u = pcall(C_Item.IsUsableItem, id)
				if ok and u == false then usable = false end
			end
			if usable then
				scrolls[#scrolls + 1] = { kind = "item", id = id, name = e.name, icon = e.icon, count = e.count, section = "scroll" }
			end
		end
	end
	table.sort(scrolls, ByName)
	add("scroll", "Scrolls", scrolls, "flyout", nil, "Scroll")

	-- Study turns a Light Feather into a Bundle of Scrolls, only inside a library. The game checks
	-- the location; the button simply tries. TODO: tell the player when they are not in a library.
	local study = {}
	for _, s in ipairs(known) do
		if s.id == M.STUDY_SPELL then study[#study + 1] = SpellAction(s, "study", "study") end
	end
	if #study == 0 and C_SpellBook and C_SpellBook.IsSpellKnown and C_SpellBook.IsSpellKnown(M.STUDY_SPELL) then
		-- Skill line spells (Research) can sit outside the class spellbook pages.
		local name = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(M.STUDY_SPELL)) or "Study"
		local icon = C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(M.STUDY_SPELL)
		study[1] = { kind = "spell", id = M.STUDY_SPELL, name = name, icon = icon, section = "study", role = "study" }
	end
	add("study", "Study", study, "button", "feathers")

	return sections
end

ns.RegisterClass("MAGE", M)
