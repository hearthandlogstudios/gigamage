----------------------------------------------------------------
-- Alts: who is online, one click invites, and auto accept on the alt side.
--
-- Online detection is an addon message handshake, because the friends list is unreliable on
-- Forever. GigaMage on every character answers PING with PONG. Both go by WHISPER to the alt's
-- name over C_ChatInfo.SendAddonMessage (ChatInfoDocumentation.lua), after
-- C_ChatInfo.RegisterAddonMessagePrefix. SendAddonMessage is not SendChatMessage: it is not a
-- restricted chat post, so it is fine from a timer. The result enum has TargetOffline (12), which
-- marks an alt offline at once.
--
-- Trust: the alt list plus the main. A PING is answered only for a trusted sender, and a party
-- invite is auto accepted only from a trusted name.
----------------------------------------------------------------
local _, ns = ...

local ONLINE_TTL = 90      -- seconds a PONG keeps an alt lit
local PING_EVERY = 45      -- seconds between pings while the panel is open
local TARGET_OFFLINE = 12  -- Enum.SendAddonMessageResult.TargetOffline

ns.online = {}             -- normalized name -> { at, class, level, zone }
ns.log = {}
local LOG_MAX = 20

function ns.Log(what)
	ns.log[#ns.log + 1] = { at = time(), what = what }
	while #ns.log > LOG_MAX do table.remove(ns.log, 1) end
end

local function Now() return GetTime and GetTime() or 0 end

----------------------------------------------------------------
-- The list
----------------------------------------------------------------
function ns.AltList()
	return ns.db and ns.db.alts or {}
end

local function Entry(name)
	for _, a in ipairs(ns.AltList()) do
		if ns.NamesMatch(a.name, name) then return a end
	end
end

function ns.AddAlt(name, same)
	name = ns.Trim(name)
	if name == "" then return false end
	if Entry(name) then return false end
	table.insert(ns.AltList(), { name = name, same = same and true or false })
	return true
end

function ns.RemoveAlt(index)
	table.remove(ns.AltList(), index)
end

-- Trusted for invites and pings: any listed alt, or the main.
-- Exact full name match only (see ns.SameCharacter); realm is optional and, when given by the
-- caller (from a GUID), overrides any suffix on the name.
function ns.IsTrusted(name, realm)
	if not ns.db or type(name) ~= "string" or ns.Trim(name) == "" then return false end
	if ns.SameCharacter(name, realm, ns.db.main or "") then return true end
	for _, a in ipairs(ns.AltList()) do
		if ns.SameCharacter(name, realm, a.name) then return true end
	end
	return false
end

function ns.AltInfo(entry)
	local info = ns.online[ns.NormName(entry.name)]
	if info and Now() - info.at <= ONLINE_TTL then return info end
end

function ns.IsOnline(entry)
	return ns.AltInfo(entry) ~= nil
end

function ns.AnyAltOnline()
	for _, a in ipairs(ns.AltList()) do
		if not a.same and ns.IsOnline(a) then return true end
	end
	return false
end

----------------------------------------------------------------
-- Where an alt is. The panel groups alts by town and sorts towns north first, so each PONG carries
-- the town text, a continent and the alt's y on the continent map.
--
-- Forever API (forever branch of Gethe/wow-ui-source, Blizzard_APIDocumentationGenerated):
--   C_Map.GetBestMapForUnit(unit) -> uiMapID?        MapDocumentation.lua:49
--   C_Map.GetMapInfo(uiMapID) -> UiMapDetails         MapDocumentation.lua:312 (fields at ~702:
--       mapID, name, mapType, parentMapID, flags)
--   C_Map.GetPlayerMapPosition(uiMapID, unit) -> vector2?   MapDocumentation.lua:437
--   Enum.UIMapType.Continent = 2                      MapConstantsDocumentation.lua:99
-- The position is in 0..1 with y growing southward, so a smaller y is further north.
-- All three are SecretArguments = AllowedWhenUntainted and none is HasRestrictions. Every call is
-- pcalled and every result is checked for secrecy anyway; when anything is missing the static
-- table below supplies the continent and a north to south rank.
----------------------------------------------------------------
local CONT_KALIMDOR, CONT_EASTERN, CONT_OTHER = "kalimdor", "eastern", "other"
ns.CONT = { kalimdor = CONT_KALIMDOR, eastern = CONT_EASTERN, other = CONT_OTHER }
ns.CONT_LABEL = { kalimdor = "Kalimdor", eastern = "Eastern Kingdoms", other = "Elsewhere" }
local CONT_CODE = { kalimdor = "K", eastern = "E", other = "X" }
-- A code this version does not know (an older build sent "O" for Outland) decodes to nil: the alt shows as Unknown.
local CODE_CONT = { K = CONT_KALIMDOR, E = CONT_EASTERN, X = CONT_OTHER }
-- Continent map ids (UiMapIDs, data not part of the API docs) and the English map names as a second try.
local MAP_CONT = { [1414] = CONT_KALIMDOR, [1415] = CONT_EASTERN }
local NAME_CONT = { ["Kalimdor"] = CONT_KALIMDOR, ["Eastern Kingdoms"] = CONT_EASTERN }
local CONTINENT_TYPE = 2 -- Enum.UIMapType.Continent

-- Fallback only: continent and an approximate y (0 north, 1 south) for towns where the map call gives nothing.
ns.TOWNS = {
	["Everlook"] = { CONT_KALIMDOR, 0.10 }, ["Darnassus"] = { CONT_KALIMDOR, 0.14 },
	["Moonglade"] = { CONT_KALIMDOR, 0.20 }, ["Astranaar"] = { CONT_KALIMDOR, 0.30 },
	["Orgrimmar"] = { CONT_KALIMDOR, 0.36 }, ["Ratchet"] = { CONT_KALIMDOR, 0.45 },
	["Thunder Bluff"] = { CONT_KALIMDOR, 0.50 }, ["Cenarion Hold"] = { CONT_KALIMDOR, 0.60 },
	["Theramore"] = { CONT_KALIMDOR, 0.72 }, ["Gadgetzan"] = { CONT_KALIMDOR, 0.82 },
	["Undercity"] = { CONT_EASTERN, 0.08 },
	["Light's Hope Chapel"] = { CONT_EASTERN, 0.12 }, ["Ironforge"] = { CONT_EASTERN, 0.40 },
	["Stormwind"] = { CONT_EASTERN, 0.68 }, ["Booty Bay"] = { CONT_EASTERN, 0.90 },
}
-- Static place -> continent table: every Classic zone and its main towns, used only when a PONG
-- carries no continent of its own. Names are matched case-insensitively. A name that is not here
-- is Unknown, never a guess.
local ZONE_LISTS = {
	[CONT_KALIMDOR] = { "Teldrassil", "Darnassus", "Dolanaar", "Darkshore", "Auberdine", "Ashenvale", "Astranaar", "Azshara",
		"Felwood", "Winterspring", "Everlook", "Moonglade", "Nighthaven", "Stonetalon Mountains", "Stonetalon", "Sun Rock Retreat",
		"Desolace", "Nijel's Point", "Shadowprey Village", "The Barrens", "Barrens", "Northern Barrens", "Southern Barrens",
		"The Crossroads", "Crossroads", "Ratchet", "Camp Taurajo", "Mulgore", "Thunder Bluff", "Bloodhoof Village", "Durotar",
		"Orgrimmar", "Razor Hill", "Sen'jin Village", "Dustwallow Marsh", "Theramore Isle", "Theramore", "Brackenwall Village",
		"Mudsprocket", "Thousand Needles", "Freewind Post", "Feralas", "Feathermoon Stronghold", "Camp Mojache", "Tanaris",
		"Gadgetzan", "Un'Goro Crater", "Marshal's Refuge", "Silithus", "Cenarion Hold", "Hyjal", "Mount Hyjal", "Splintertree Post",
		"Valormok", "Thalanaar", "Forest Song", "Zoram'gar Outpost", "Talrendis Point", "Bloodvenom Post", "Talonbranch Glade" },
	[CONT_EASTERN] = { "Dun Morogh", "Ironforge", "Kharanos", "Loch Modan", "Thelsamar", "Wetlands", "Menethil Harbor",
		"Elwynn Forest", "Stormwind", "Goldshire", "Westfall", "Sentinel Hill", "Redridge Mountains", "Redridge", "Lakeshire",
		"Duskwood", "Darkshire", "Stranglethorn Vale", "Booty Bay", "Grom'gol Base Camp", "Deadwind Pass", "Karazhan",
		"Swamp of Sorrows", "Stonard", "Blasted Lands", "Nethergarde Keep", "Badlands", "Kargath", "Searing Gorge", "Thorium Point",
		"Burning Steppes", "Morgan's Vigil", "Flame Crest", "The Hinterlands", "Hinterlands", "Aerie Peak", "Revantusk Village",
		"Eastern Plaguelands", "Western Plaguelands", "Light's Hope Chapel", "Andorhal", "Tirisfal Glades", "Brill", "Undercity",
		"Silverpine Forest", "The Sepulcher", "Hillsbrad Foothills", "Southshore", "Tarren Mill", "Alterac Mountains", "Alterac",
		"Arathi Highlands", "Hammerfall", "Refuge Pointe" },
}
local ZONE_CONT = {}
for cont, list in pairs(ZONE_LISTS) do
	for _, name in ipairs(list) do ZONE_CONT[name:lower()] = cont end
end
ns.ZONES = ZONE_CONT

local TOWN_ALIAS = { ["Stormwind City"] = "Stormwind",
	["The Undercity"] = "Undercity" }
local function CanonTown(name)
	name = ns.Trim(name)
	return TOWN_ALIAS[name] or name
end

-- The continent of a named place from the static tables, or nil.
function ns.ContinentOfPlace(name)
	if type(name) ~= "string" or name == "" then return nil end
	local canon = CanonTown(name)
	local t = ns.TOWNS[canon]
	return (t and t[1]) or ZONE_CONT[canon:lower()]
end

-- The town text: the minimap (subzone) text when it names a known town, else the zone when it does,
-- else the zone itself (a field zone), else whatever the minimap says.
function ns.TownName(minimap, zone)
	local m, z = CanonTown(minimap), CanonTown(zone)
	if ns.TOWNS[m] then return m end
	if ns.TOWNS[z] then return z end
	if z ~= "" then return z end
	return m
end

local function Clean(s) return (ns.Trim(s):gsub("|", "")) end

-- The continent a map name stands for, by name: "Kalimdor", "Eastern Kingdoms".
local function ContinentOfName(name)
	if type(name) ~= "string" then return nil end
	local n = name:lower()
	if NAME_CONT[name] then return NAME_CONT[name] end
	if n:find("kalimdor", 1, true) then return CONT_KALIMDOR end
	if n:find("eastern kingdoms", 1, true) then return CONT_EASTERN end
	return nil
end

-- Walks parentMapID up from the player's map until mapType is Continent, then decides by that
-- continent map's id and its name. Returns the continent key (nil when the continent is not one
-- we know: no guess), the continent uiMapID, the continent map's name and the player's own mapID.
-- Returns nothing when the API is missing, secret or the player is on no continent.
function ns.PlayerContinent()
	if not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetMapInfo) then return nil end
	local ok, id = pcall(C_Map.GetBestMapForUnit, "player")
	if not ok or type(id) ~= "number" or ns.IsSecret(id) then return nil end
	local own = id
	local continentType = (Enum and Enum.UIMapType and Enum.UIMapType.Continent) or CONTINENT_TYPE
	for _ = 1, 12 do
		local okInfo, info = pcall(C_Map.GetMapInfo, id)
		if not okInfo or type(info) ~= "table" or ns.IsSecret(info.mapType) then return nil end
		if info.mapType == continentType then
			local name = type(info.name) == "string" and not ns.IsSecret(info.name) and info.name or ""
			return MAP_CONT[id] or ContinentOfName(name), id, name, own
		end
		local parent = info.parentMapID
		if type(parent) ~= "number" or parent == 0 or parent == id or ns.IsSecret(parent) then return nil end
		id = parent
	end
	return nil
end

-- The player's y on the continent map (0 north .. 1 south), or nil.
function ns.PlayerContinentY(mapID)
	if not (mapID and C_Map and C_Map.GetPlayerMapPosition) then return nil end
	local ok, pos = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
	if not ok or pos == nil or ns.IsSecret(pos) then return nil end
	local y
	if type(pos) == "table" then
		if pos.GetXY then
			local okXY, _, py = pcall(pos.GetXY, pos)
			if okXY then y = py end
		else
			y = pos.y
		end
	end
	if type(y) ~= "number" or ns.IsSecret(y) then return nil end
	return y
end

-- Fills a missing continent and a missing y from the static tables. Tries the town, then each extra
-- place name (the raw zone and subzone as the alt reported them). Still unknown stays CONT_OTHER.
function ns.ResolveLocation(town, continent, y, ...)
	local t = ns.TOWNS[CanonTown(town)]
	if not continent or continent == CONT_OTHER then
		continent = ns.ContinentOfPlace(town)
		if not continent then
			for i = 1, select("#", ...) do
				continent = ns.ContinentOfPlace((select(i, ...)))
				if continent then break end
			end
		end
		continent = continent or CONT_OTHER
	end
	if y == nil and t and t[1] == continent then y = t[2] end
	return continent, y
end

-- The town, the continent as the map reports it (nil when none: nothing is guessed on this side),
-- the y, and the raw facts for the saved file: { zone, subzone, mapID, continentName }.
function ns.MyLocation()
	local zone = GetZoneText and GetZoneText() or ""
	local sub = GetMinimapZoneText and GetMinimapZoneText() or ""
	local town = ns.TownName(sub, zone)
	local continent, contID, contName, mapID = ns.PlayerContinent()
	local y = continent and ns.PlayerContinentY(contID) or nil
	if continent then local _; _, y = ns.ResolveLocation(town, continent, y) end
	return town, continent, y, { zone = ns.Trim(zone), subzone = ns.Trim(sub), mapID = mapID, continentName = contName }
end

----------------------------------------------------------------
-- PING / PONG
----------------------------------------------------------------
local function Send(text, target)
	if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return nil end
	local ok, result = pcall(C_ChatInfo.SendAddonMessage, ns.PREFIX, text, "WHISPER", target)
	if not ok then return nil end
	return result
end

function ns.PingAlts()
	ns.lastPing = Now()
	for _, a in ipairs(ns.AltList()) do
		if not a.same and not ns.IsSelf(a.name) then
			local result = Send("PING", a.name)
			if result == TARGET_OFFLINE then ns.online[ns.NormName(a.name)] = nil end
		end
	end
	if ns.UpdateBadge then ns.UpdateBadge() end
end

-- PONG|class|level|town|continent code|y|zone|subzone|mapID|continent name. Fields 5 and 6 came in
-- 0.3.1, 7 to 10 in 0.3.4, all optional: an older PONG still parses. The continent code is empty
-- when the map gave no known continent. The last four are raw, for the saved file.
function ns.PongText()
	local _, classFile = UnitClass("player")
	local town, continent, y, raw = ns.MyLocation()
	return string.format("PONG|%s|%d|%s|%s|%s|%s|%s|%s|%s", classFile or "", UnitLevel and UnitLevel("player") or 0,
		Clean(town), CONT_CODE[continent or ""] or "", y and string.format("%.4f", y) or "",
		Clean(raw.zone or ""), Clean(raw.subzone or ""), raw.mapID and tostring(raw.mapID) or "", Clean(raw.continentName or ""))
end

local function Split(text)
	local out, pos = {}, 1
	while true do
		local i = text:find("|", pos, true)
		if not i then out[#out + 1] = text:sub(pos); return out end
		out[#out + 1] = text:sub(pos, i - 1)
		pos = i + 1
	end
end

-- Returns { class, level, town, continent, y } or nil when this is not a PONG.
function ns.ParsePong(text)
	if type(text) ~= "string" then return nil end
	local p = Split(text)
	if p[1] ~= "PONG" or #p < 4 then return nil end
	local town = Clean(p[4])
	local code = p[5] or ""
	local continent, y = CODE_CONT[code], tonumber(p[6] or "")
	if y and (y < 0 or y > 1) then y = nil end
	local rawZone, rawSub = Clean(p[7] or ""), Clean(p[8] or "")
	continent, y = ns.ResolveLocation(town, continent, y, rawZone, rawSub)
	return { class = p[2], level = tonumber(p[3]), town = town, zone = town, continent = continent, y = y,
		raw = { zone = rawZone, subzone = rawSub, mapID = tonumber(p[9] or ""), continentName = Clean(p[10] or ""), code = code } }
end

----------------------------------------------------------------
-- HELLO: alts announce themselves, so nobody has to type a name.
--
-- On login every character whispers HELLO to the main and to each name in its own alt list, then
-- sends the main an unprompted PONG, so its town shows without a ping or a reload. A HELLO from a
-- name that is not already in the list is ignored, so nothing is ever trusted from a stranger.
----------------------------------------------------------------
local HELLO_EVERY = 60 -- seconds; a loading screen between zones does not repeat the announcement

local function OnHello(sender)
	if not ns.IsTrusted(sender) then return end
	-- A trusted sender that just logged in learns where this character is.
	Send(ns.PongText(), sender)
end

-- PLAYER_ENTERING_WORLD: announce, then answer the main without waiting for its first PING.
function ns.OnEnteringWorld()
	if not ns.db then return end
	local me = UnitName("player") or ""
	local main = ns.Trim(ns.db.main or "")
	if not ns.lastHello or Now() - ns.lastHello >= HELLO_EVERY then
		ns.lastHello = Now()
		local told = {}
		local function Tell(name)
			local key = ns.NormName(name)
			if name == "" or told[key] or ns.SameCharacter(me, nil, name) then return end
			told[key] = true
			Send("HELLO", name)
		end
		Tell(main)
		for _, a in ipairs(ns.AltList()) do
			if not a.same and type(a.name) == "string" then Tell(a.name) end
		end
	end
	if main ~= "" and not ns.SameCharacter(me, nil, main) then Send(ns.PongText(), main) end
end

local function OnAddon(_, prefix, text, _, sender)
	if prefix ~= ns.PREFIX then return end
	if ns.IsSecret(text) or ns.IsSecret(sender) then return end
	if type(text) ~= "string" or type(sender) ~= "string" then return end
	if ns.IsSelf(sender) then return end
	if text == "HELLO" then OnHello(sender); return end
	if not ns.IsTrusted(sender) then return end
	if text == "PING" then
		Send(ns.PongText(), sender)
	elseif text:sub(1, 4) == "PONG" then
		local pong = ns.ParsePong(text)
		if not pong then return end
		pong.at = Now()
		ns.online[ns.NormName(sender)] = pong
		if ns.db and pong.town ~= "" then
			ns.db.seen = ns.db.seen or {}
			-- zone, subzone, mapID, contName and contCode are exactly what the alt reported, so the saved
			-- file shows what each alt said.
			local raw = pong.raw or {}
			ns.db.seen[ns.NormName(sender)] = { town = pong.town, continent = pong.continent, y = pong.y, at = time(),
				zone = raw.zone, subzone = raw.subzone, mapID = raw.mapID, contName = raw.continentName, contCode = raw.code }
		end
		if ns.RefreshWheel then ns.RefreshWheel() end
		if ns.UpdateBadge then ns.UpdateBadge() end
	end
end

----------------------------------------------------------------
-- Where each alt is: live from the last PONG, else the remembered place (db.seen).
----------------------------------------------------------------
function ns.AltLocation(entry)
	local info = ns.AltInfo(entry)
	if info and info.town and info.town ~= "" then
		return { town = info.town, continent = info.continent, y = info.y, online = true, class = info.class }
	end
	local s = ns.db and ns.db.seen and ns.db.seen[ns.NormName(entry.name)]
	if s and s.town and s.town ~= "" then
		local cont, y = s.continent or CONT_OTHER, s.y
		if cont == CONT_OTHER then cont, y = ns.ResolveLocation(s.town, cont, y, s.zone, s.subzone) end
		return { town = s.town, continent = cont, y = y, online = info ~= nil, class = info and info.class }
	end
end

local function NorthFirst(a, b)
	if a.y ~= b.y then
		if a.y == nil then return false end
		if b.y == nil then return true end
		return a.y < b.y
	end
	return a.key < b.key
end

-- { left = sections, right = sections }, a section = { continent, label, cards }, a card = { town,
-- continent, y, count, online, rows }, a row = { entry, online, y, class }. Kalimdor is the left
-- column and Eastern Kingdoms the right. An alt not
-- seen yet, or whose continent is unknown, is never put under a continent: those cards go to
-- model.unknown, a strip below both columns. Cards and rows run north first.
function ns.AltPanelModel()
	local byKey, all = {}, {}
	for _, a in ipairs(ns.AltList()) do
		if not a.same then
			local loc = ns.AltLocation(a)
			local town = loc and loc.town or "Not seen yet"
			local cont = loc and loc.continent or CONT_OTHER
			local key = cont .. "\0" .. town
			local card = byKey[key]
			if not card then
				card = { town = town, continent = cont, rows = {}, key = town }
				byKey[key] = card
				all[#all + 1] = card
			end
			card.rows[#card.rows + 1] = { entry = a, online = loc and loc.online or false, y = loc and loc.y or nil,
				class = loc and loc.class, key = a.name:lower() }
		end
	end
	for _, card in ipairs(all) do
		table.sort(card.rows, NorthFirst)
		card.count, card.online = #card.rows, 0
		for _, r in ipairs(card.rows) do
			if r.online then card.online = card.online + 1 end
			if r.y and (not card.y or r.y < card.y) then card.y = r.y end
		end
	end
	table.sort(all, NorthFirst)
	local model = { left = {}, right = {}, unknown = { label = "Unknown", cards = {} } }
	local counts = { left = 0, right = 0 }
	local function Section(side, cont)
		local sec = { continent = cont, label = ns.CONT_LABEL[cont], cards = {} }
		model[side][#model[side] + 1] = sec
		return sec
	end
	local kal, east = Section("left", CONT_KALIMDOR), Section("right", CONT_EASTERN)
	for _, card in ipairs(all) do
		if card.continent == CONT_KALIMDOR then kal.cards[#kal.cards + 1] = card; counts.left = counts.left + 1
		elseif card.continent == CONT_EASTERN then east.cards[#east.cards + 1] = card; counts.right = counts.right + 1 end
	end
	for _, card in ipairs(all) do
		if card.continent ~= CONT_KALIMDOR and card.continent ~= CONT_EASTERN then
			model.unknown.cards[#model.unknown.cards + 1] = card
		end
	end
	return model
end

----------------------------------------------------------------
-- Invite (main side)
----------------------------------------------------------------
ns.inviteStatus = nil -- { name, state = "inviting" | "joined" | "failed" }

function ns.InviteAlt(entry)
	if entry.same then
		ns.Print(entry.name .. " is on this account and cannot be online at the same time.")
		return false
	end
	if not ns.IsOnline(entry) then
		ns.Print(entry.name .. " is offline.")
		return false
	end
	if C_PartyInfo and C_PartyInfo.CanInvite then
		local ok, allowed = pcall(C_PartyInfo.CanInvite)
		if ok and not allowed then ns.Print("you cannot invite right now."); return false end
	end
	C_PartyInfo.InviteUnit(entry.name)
	ns.inviteStatus = { name = entry.name, state = "inviting" }
	ns.Log("invited " .. entry.name)
	if ns.RefreshWheel then ns.RefreshWheel() end
	return true
end

-- Free seats in the group: 5 in a party, 40 in a raid, counting the player.
function ns.FreeGroupSlots()
	local n = (GetNumGroupMembers and GetNumGroupMembers()) or 0
	if n < 1 then n = 1 end
	local cap = (IsInRaid and IsInRaid()) and 40 or 5
	return math.max(0, cap - n)
end

-- Invites every online alt in a town card, in the card's order (north first). Stops when the group
-- is full. Returns how many invites went out.
function ns.InviteTown(card)
	if not card then return 0 end
	local list = {}
	for _, r in ipairs(card.rows) do
		if r.online and not r.entry.same then list[#list + 1] = r.entry end
	end
	if #list == 0 then return 0 end
	if C_PartyInfo and C_PartyInfo.CanInvite then
		local ok, allowed = pcall(C_PartyInfo.CanInvite)
		if ok and not allowed then ns.Print("you cannot invite right now."); return 0 end
	end
	local free, sent = ns.FreeGroupSlots(), 0
	for _, entry in ipairs(list) do
		if sent >= free then
			ns.Print("the group is full, " .. (#list - sent) .. " not invited.")
			break
		end
		if ns.InviteAlt(entry) then sent = sent + 1 end
	end
	return sent
end

-- Right click: open the whisper box; the player presses Enter. Nothing is sent by the addon.
function ns.WhisperAlt(entry)
	if ChatFrameUtil and ChatFrameUtil.SendTell then ChatFrameUtil.SendTell(entry.name) end
end

local function OnRoster()
	local st = ns.inviteStatus
	if not st or st.state ~= "inviting" then return end
	for i = 1, 4 do
		local unit = "party" .. i
		if UnitExists and UnitExists(unit) and ns.NamesMatch(UnitName(unit) or "", st.name) then
			st.state = "joined"
			if ns.RefreshWheel then ns.RefreshWheel() end
			return
		end
	end
end

----------------------------------------------------------------
-- Auto accept (alt side)
----------------------------------------------------------------
local function AcceptNow(name)
	AcceptGroup()
	if StaticPopup_Hide then StaticPopup_Hide("PARTY_INVITE") end
	ns.Log("accepted party invite from " .. name)
	ns.Print("accepted the party invite from " .. name .. ".")
end

-- Payload: name, isTank, isHealer, isDamage, isNativeRealm, isCrossShard, allowMultipleRoles,
-- inviterGUID, questSessionActive. The GUID is resolved with GetPlayerInfoByGUID (name 6th result,
-- realmName 7th, empty on the player's own realm) and preferred over the event name.
local function OnInvite(_, name, _, _, _, _, _, _, guid, questSessionActive)
	if not ns.profile or not ns.profile.autoAccept then return end
	if ns.IsSecret(name) or type(name) ~= "string" then return end
	if questSessionActive then return end
	local realm
	if type(guid) == "string" and not ns.IsSecret(guid) and GetPlayerInfoByGUID then
		local ok, _, _, _, _, _, gname, grealm = pcall(GetPlayerInfoByGUID, guid)
		if ok and type(gname) == "string" and gname ~= "" then
			name, realm = gname, grealm or ""
		end
	end
	if not ns.IsTrusted(name, realm) then return end
	-- One frame later, so the stock invite popup exists and StaticPopup_Hide can close it.
	if C_Timer and C_Timer.After then
		C_Timer.After(0, function() AcceptNow(name) end)
	else
		AcceptNow(name)
	end
end

function ns.InitAlts()
	if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
		C_ChatInfo.RegisterAddonMessagePrefix(ns.PREFIX)
	end
	if C_Timer and C_Timer.NewTicker then
		C_Timer.NewTicker(PING_EVERY, function()
			if ns.panelOpen then ns.PingAlts() end
		end)
	end
end

ns.On("PLAYER_ENTERING_WORLD", function() ns.OnEnteringWorld() end)
ns.On("CHAT_MSG_ADDON", OnAddon)
ns.On("PARTY_INVITE_REQUEST", OnInvite)
ns.On("GROUP_ROSTER_UPDATE", OnRoster)
