----------------------------------------------------------------
-- GigaMage core: saved variables, helpers, event dispatch, class modules.
--
-- Class split: Core, Reagents, Alts, Ad and the ring UI know nothing about a class. A class module
-- (Mage.lua today, Warlock.lua later) registers itself with ns.RegisterClass and supplies the
-- spells, items, reagents and art. A character whose class has no module still loads: it answers
-- alt pings and auto accepts trusted invites, it just shows no launcher.
--
-- Forever (Midnight 12.x engine, Interface 16001) API notes, checked against the forever branch of
-- Gethe/wow-ui-source:
--   * SendChatMessage is HasRestrictions, so nothing here posts to chat. The ad is a secure ring
--     button of type "macro" whose macrotext is the slash post; the player's click posts it (Ad.lua).
--   * C_ChatInfo.SendAddonMessage / RegisterAddonMessagePrefix, C_PartyInfo.InviteUnit and
--     C_SpellBook / C_Container / C_Item are in the generated API documentation.
--   * SecureActionButtonTemplate runs type "macro" with the "macrotext" attribute through
--     C_Macro.RunMacroText (Blizzard_FrameXML/SecureTemplates.lua, SECURE_ACTIONS.macro, line 450).
----------------------------------------------------------------
local ADDON_NAME, ns = ...

GigaMage = ns -- the one global besides the SavedVariable and the compartment functions
ns.name = ADDON_NAME
ns.PREFIX = "GigaMage" -- addon message prefix
ns.classes = {}
ns.VERSION = "0.6.1"

local SCHEMA = 1

ns.defaults = {
	-- per character
	profile = {
		hidden = false,          -- launcher hidden; the compartment entry still opens the ring
		locked = false,
		pos = nil,               -- { point, relPoint, x, y }
		minTeleport = 10,
		minPortals = 20,
		minFeathers = 20,
		autoAccept = true,
		adEnabled = true,
		adLines = {
			"Mage portals to any capital, plus food and water. I come to you. PST",
			"Need a port, food or water? Any major city, I come to you. PST",
			"Portals to all capitals, conjured food and water, just whisper",
		},
		adInterval = 600,
		adChannel = "Trade",
		adIndex = 1,
		lastAdAt = 0,
		liminalEnabled = true,   -- party menu entry and the whisper after a successful Liminal Passage
		liminalText = "Stay put, I'm teleporting to you.",
	},
}

-- The ad lines 0.4.0 and earlier put into every profile. A profile that still holds exactly these
-- was never edited, so 0.4.1 swaps in the lines that also offer food and water; any other list is the
-- player's own and is left alone.
ns.OLD_AD_LINES = {
	"Mage portals to any capital, I come to you. PST",
	"Need a port? Any major city, I come to you. PST",
	"Portals to all capitals, I come to you, just whisper",
}

local function Copy(v)
	if type(v) ~= "table" then return v end
	local t = {}
	for k, x in pairs(v) do t[k] = Copy(x) end
	return t
end
ns.Copy = Copy

function ns.Print(msg)
	print("|cff66ccffGigaMage:|r " .. tostring(msg))
end

local issecretvalue = issecretvalue
function ns.IsSecret(v)
	if issecretvalue then return issecretvalue(v) and true or false end
	return false
end

function ns.Trim(s)
	local t = tostring(s or ""):gsub("^%s+", "")
	t = t:gsub("%s+$", "")
	return t
end

function ns.InCombat()
	return (InCombatLockdown and InCombatLockdown()) and true or false
end

-- Names. UnitName gives the first name only while alts are listed as "First Last", and chat and
-- addon senders may carry "-Realm". Two names match when the full names are equal, or when one of
-- them is a bare first name equal to the first word of the other.
function ns.NormName(n)
	n = ns.Trim(n)
	n = n:match("^([^%-]+)") or n
	return n:lower()
end

function ns.NamesMatch(a, b)
	a, b = ns.NormName(a), ns.NormName(b)
	if a == "" or b == "" then return false end
	if a == b then return true end
	local fa, fb = a:match("^(%S+)"), b:match("^(%S+)")
	if not a:find(" ", 1, true) and a == fb then return true end
	if not b:find(" ", 1, true) and b == fa then return true end
	return false
end

-- Strict identity, used for trust. Loose matching above is for display and IsSelf only.
-- Splits "Name-Realm" into a lowercase full name and a normalized realm ("" when absent).
local function Normalized(realm)
	return (tostring(realm or ""):gsub("[%s'%-]", ""):lower())
end

function ns.OwnRealm()
	local r = (GetNormalizedRealmName and GetNormalizedRealmName()) or (GetRealmName and GetRealmName()) or ""
	return Normalized(r)
end

function ns.SplitName(name)
	name = ns.Trim(name)
	local base, realm = name:match("^(.-)%-(.+)$")
	if not base then base, realm = name, "" end
	base = ns.Trim(base):gsub("%s+", " "):lower()
	return base, Normalized(realm)
end

-- Same character, exactly: equal full names (case insensitive), and a realm that is absent or is
-- the player's own. A bare first name never equals a full name.
function ns.SameCharacter(name, realm, other)
	local a, ra = ns.SplitName(name)
	local b, rb = ns.SplitName(other)
	if realm ~= nil and realm ~= "" then ra = Normalized(realm) end
	if a == "" or a ~= b then return false end
	local own = ns.OwnRealm()
	if ra ~= "" and ra ~= own then return false end
	if rb ~= "" and rb ~= own then return false end
	return true
end

function ns.IsSelf(name)
	return ns.NamesMatch(name, UnitName("player") or "")
end

----------------------------------------------------------------
-- Saved variables
----------------------------------------------------------------
local function Fill(dst, src)
	for k, v in pairs(src) do
		if dst[k] == nil then dst[k] = Copy(v) end
	end
end

function ns.InitDB()
	GigaMageDB = GigaMageDB or {}
	local db = GigaMageDB
	db.schema = db.schema or SCHEMA
	-- Account level: the alt list. Each entry is { name = "First Last", same = bool }; same marks an
	-- alt on this Battle.net account, which can never be online at the same time.
	db.alts = db.alts or {}
	-- Last place each alt answered from: normalized name -> { town, continent, y, at }.
	db.seen = db.seen or {}
	db.main = db.main or ""
	db.profiles = db.profiles or {}
	local realm = (GetNormalizedRealmName and GetNormalizedRealmName()) or (GetRealmName and GetRealmName()) or "?"
	ns.charKey = (UnitName("player") or "?") .. "-" .. realm
	db.profiles[ns.charKey] = db.profiles[ns.charKey] or {}
	local p = db.profiles[ns.charKey]
	Fill(p, ns.defaults.profile)
	-- 0.4.0: the ad needs no setup and is on by default. Profiles from before stored it as off
	-- because it was a macro to build; turn it on once, after which the player's choice stands.
	if p.adDefaultOn ~= "0.4.0" then
		p.adDefaultOn = "0.4.0"
		p.adEnabled = true
	end
	-- 0.4.1: the default ad lines also offer food and water. Once per profile, and only for the
	-- untouched default; a customised list, or one restored later, is never overwritten.
	if p.adLinesSeed ~= "0.4.1" then
		p.adLinesSeed = "0.4.1"
		local same = type(p.adLines) == "table" and #p.adLines == #ns.OLD_AD_LINES
		if same then
			for i, l in ipairs(ns.OLD_AD_LINES) do
				if p.adLines[i] ~= l then same = false end
			end
		end
		if same then
			p.adLines = Copy(ns.defaults.profile.adLines)
			p.adIndex = 1
		end
	end
	ns.db, ns.profile = db, p
end

----------------------------------------------------------------
-- Class modules
----------------------------------------------------------------
function ns.RegisterClass(classFile, module)
	ns.classes[classFile] = module
end

function ns.ClassModule()
	local _, classFile = UnitClass("player")
	return ns.classes[classFile], classFile
end

----------------------------------------------------------------
-- Rebuild of the secure buttons: never in combat, always coalesced.
----------------------------------------------------------------
ns.rebuildPending = false
local rebuildQueued = false

function ns.Rebuild()
	if ns.InCombat() then ns.rebuildPending = true; return false end
	ns.rebuildPending = false
	if ns.BuildRing then ns.BuildRing() end
	if ns.UpdateBadge then ns.UpdateBadge() end
	return true
end

-- Many BAG_UPDATE / SPELLS_CHANGED events arrive in a burst; wait a moment and build once.
function ns.RequestRebuild()
	if ns.InCombat() then ns.rebuildPending = true; return end
	if rebuildQueued then return end
	if not (C_Timer and C_Timer.After) then ns.Rebuild(); return end
	rebuildQueued = true
	C_Timer.After(0.3, function()
		rebuildQueued = false
		ns.Rebuild()
	end)
end

----------------------------------------------------------------
-- Events
----------------------------------------------------------------
ns.frame = CreateFrame("Frame")
local handlers = {}
function ns.On(event, fn)
	handlers[event] = handlers[event] or {}
	table.insert(handlers[event], fn)
	ns.frame:RegisterEvent(event)
end

function ns.OnEvent(_, event, ...)
	if event == "ADDON_LOADED" then
		if (...) ~= ADDON_NAME then return end
		ns.InitDB()
		return
	end
	local list = handlers[event]
	if not list then return end
	for _, fn in ipairs(list) do fn(event, ...) end
end
ns.frame:RegisterEvent("ADDON_LOADED")
ns.frame:SetScript("OnEvent", ns.OnEvent)

ns.On("PLAYER_LOGIN", function()
	if not ns.profile then ns.InitDB() end
	if ns.InitAlts then ns.InitAlts() end
	if ns.InitUI then ns.InitUI() end
	if ns.InitOptions then ns.InitOptions() end
	if ns.InitAd then ns.InitAd() end
	ns.RequestRebuild()
end)

ns.On("SPELLS_CHANGED", function() ns.RequestRebuild() end)
ns.On("BAG_UPDATE_DELAYED", function()
	if ns.UpdateBadge then ns.UpdateBadge() end
	ns.RequestRebuild()
end)
ns.On("PLAYER_REGEN_ENABLED", function()
	if ns.rebuildPending then ns.Rebuild() end
	if ns.OnRegenEnabled then ns.OnRegenEnabled() end
end)

-- Slash commands: /gigamage and /gmage; /magehelper stays as an alias. (/gm is a built-in game command.)
local function OpenOptions(msg)
	local rest = type(msg) == "string" and msg:lower():match("^%s*liminal%f[%W]") and msg:match("^%s*%a+%s*(.-)%s*$")
	if rest and ns.LiminalSlash then ns.LiminalSlash(rest); return end
	if ns.OpenOptions then ns.OpenOptions() end
end
SLASH_GIGAMAGE1 = "/gigamage"
SLASH_GIGAMAGE2 = "/gmage"
SLASH_GIGAMAGE3 = "/magehelper"
SlashCmdList["GIGAMAGE"] = OpenOptions
