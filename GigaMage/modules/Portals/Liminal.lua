----------------------------------------------------------------
-- Liminal Passage (spell 434752, the player calls it Liminal Transport): a party right click entry
-- aims a secure button at a member, and a successful cast whispers the member it was aimed at.
-- A menu entry runs as add-on code and the menu has no secure action, so it cannot target or use
-- the scroll itself; it only sets the button's attributes, out of combat.
----------------------------------------------------------------
local _, ns = ...

local SPELL_ID = 434752
local SCROLL_ITEM = 213548
local SCROLL_NAME = "Scroll of Liminal Passage"
local DEFAULT_TEXT = "Stay put, I'm teleporting to you."
local MENU_TAG = "MENU_UNIT_PARTY"

local BUTTON_NAME = "GigaMageLiminalButton"
local button
local armed            -- { name = "Full Name" } the member the button points at
local pending          -- { guid, name } a Liminal cast that has been sent and not yet resolved
local lastWhispered    -- castGUID, so one cast never whispers twice
local syncQueued = false

local function P() return ns.profile or {} end

function ns.LiminalEnabled() return P().liminalEnabled ~= false end

function ns.LiminalText()
	local t = ns.Trim(P().liminalText)
	if t == "" then return DEFAULT_TEXT end
	return t
end

function ns.SetLiminalText(text)
	text = ns.Trim(text)
	if text == "" then text = DEFAULT_TEXT end
	P().liminalText = text:sub(1, 250)
end

----------------------------------------------------------------
-- Party members. Only a real group member counts: the spell is a party teleport.
----------------------------------------------------------------
local function UnitFullName(unit)
	local name, realm = UnitName(unit)
	if not name or ns.IsSecret(name) then return nil end
	if type(realm) == "string" and not ns.IsSecret(realm) and realm ~= "" then name = name .. "-" .. realm end
	return name
end

local function PartyUnit(name)
	if type(name) ~= "string" or ns.IsSecret(name) or ns.Trim(name) == "" then return nil end
	for i = 1, 4 do
		local unit = "party" .. i
		if UnitExists and UnitExists(unit) then
			local full = UnitFullName(unit)
			if full and ns.NamesMatch(full, name) then return unit, full end
		end
	end
	return nil
end

local function IsPartyMemberUnit(unit)
	if type(unit) ~= "string" or not unit:match("^party[1-4]$") then return false end
	return UnitExists and UnitExists(unit) and true or false
end

----------------------------------------------------------------
-- Spell identity
----------------------------------------------------------------
local function IsLiminalSpell(spellID)
	if type(spellID) ~= "number" or ns.IsSecret(spellID) then return false end
	if spellID == SPELL_ID then return true end
	local getName = C_Spell and C_Spell.GetSpellName
	if getName then
		local ok, name = pcall(getName, spellID)
		if ok and type(name) == "string" and not ns.IsSecret(name) and name:find("^Liminal") then return true end
	end
	return false
end

----------------------------------------------------------------
-- The secure button. Attributes and visibility change only out of combat; a request in combat is
-- kept and applied when combat ends.
----------------------------------------------------------------
local function ScrollName()
	local name = SCROLL_NAME
	if C_Item and C_Item.GetItemNameByID then
		local ok, n = pcall(C_Item.GetItemNameByID, SCROLL_ITEM)
		if ok and type(n) == "string" and n ~= "" then name = n end
	end
	return name
end

local function MacroSafe(name)
	return (name:gsub("[%c|%[%];]", ""))
end

local function MakeButton()
	if button then return button end
	local b = CreateFrame("Button", BUTTON_NAME, UIParent, "SecureActionButtonTemplate")
	b:SetSize(44, 44)
	b:SetPoint("CENTER", UIParent, "CENTER", 0, -140)
	b:SetFrameStrata("MEDIUM")
	b:RegisterForClicks("AnyUp", "AnyDown")
	local icon = b:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints(b)
	local tex = C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(SPELL_ID)
	if tex then icon:SetTexture(tex) end
	b.icon = icon
	b.label = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	b.label:SetPoint("TOP", b, "BOTTOM", 0, -2)
	b:SetScript("OnEnter", function(self)
		if not GameTooltip then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Liminal Passage")
		GameTooltip:AddLine(armed and ("Teleport to " .. armed.name) or "Right click a party member first", 1, 1, 1)
		GameTooltip:AddLine("Both of you must be resting at an inn or city.", 0.7, 0.7, 0.7)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
	b:Hide()
	button = b
	return b
end

function ns.SyncLiminal()
	if ns.InCombat() then syncQueued = true; return false end
	syncQueued = false
	local b = MakeButton()
	local unit = armed and PartyUnit(armed.name)
	if armed and not unit then armed = nil end
	if armed and ns.LiminalEnabled() then
		-- By name, not slot, so a roster change in combat cannot aim the click at someone else.
		b:SetAttribute("type", "macro")
		b:SetAttribute("macrotext", "/target " .. MacroSafe(armed.name) .. "\n/use " .. ScrollName())
		b.label:SetText(armed.name)
		b:Show()
	else
		b:SetAttribute("type", nil)
		b:SetAttribute("macrotext", nil)
		b:Hide()
	end
	return true
end

function ns.ArmLiminal(unit)
	if not ns.LiminalEnabled() then return false end
	if not IsPartyMemberUnit(unit) then return false end
	local name = UnitFullName(unit)
	if not name then return false end
	if ns.InCombat() then
		ns.Print("can't aim Liminal Passage in combat, try again when it ends")
		return false
	end
	armed = { name = name }
	ns.SyncLiminal()
	ns.Print("Liminal Passage is aimed at " .. name .. ". Click the button on screen, or press a key bound to /click "
		.. BUTTON_NAME)
	return true
end

function ns.LiminalArmed() return armed and armed.name or nil end

----------------------------------------------------------------
-- The right click entry on the party menu
----------------------------------------------------------------
local function AddMenuEntry(_, root, contextData)
	if not ns.LiminalEnabled() then return false end
	local unit = contextData and contextData.unit
	if not IsPartyMemberUnit(unit) then return false end
	local name = UnitFullName(unit) or "party member"
	root:CreateDivider()
	root:CreateButton("Liminal Passage to " .. name, function() ns.ArmLiminal(unit) end)
	return true
end

local function InitMenu()
	if ns.liminalMenuHandle or not (Menu and Menu.ModifyMenu) then return end
	ns.liminalMenuHandle = Menu.ModifyMenu(MENU_TAG, AddMenuEntry)
end

local function InitAll()
	InitMenu()
	ns.SyncLiminal()
end

----------------------------------------------------------------
-- The cast: remember who it was aimed at when it is sent, whisper only when it succeeds.
----------------------------------------------------------------
-- Only at cast start: the name the cast was sent to, and only when it is a party member. If the
-- event carries no usable name, the target at this moment (never at success time).
local function ResolveTarget(sentTarget)
	local _, full = PartyUnit(sentTarget)
	if full then return full end
	if sentTarget == nil and UnitExists and UnitExists("target") then
		local _, f2 = PartyUnit(UnitFullName("target"))
		return f2
	end
	return nil
end

local CancelConfirm

local function OnSent(unit, target, castGUID, spellID)
	if unit == "player" then CancelConfirm() end
	if unit ~= "player" or not IsLiminalSpell(spellID) then return end
	local t = (type(target) == "string" and not ns.IsSecret(target)) and target or nil
	local guid = (type(castGUID) == "string" and not ns.IsSecret(castGUID)) and castGUID or nil
	pending = { guid = guid, name = ResolveTarget(t) }
end

local function OnEnd(unit, castGUID, spellID)
	if unit ~= "player" or not IsLiminalSpell(spellID) then return end
	if pending and (not pending.guid or pending.guid == castGUID) then pending = nil end
end

local function SendWhisper(name)
	local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
	if not send then return false end
	local ok = pcall(send, ns.LiminalText(), "WHISPER", nil, name)
	ns.Log((ok and "whispered " or "could not whisper ") .. name .. " after Liminal Passage")
	return ok
end

-- UNIT_SPELLCAST_SUCCEEDED fires even when the teleport is then refused (the target is not in a
-- rested area), so success only opens a short confirm window. The whisper goes out when the player
-- really moves: UnitPosition("player") jumps or changes map, or a loading screen starts and ends.
-- A UI error, the window running out, or any new cast by the player cancels it.
local CONFIRM_TICKS, TICK_SECONDS, MOVE_YARDS = 8, 0.25, 3
local confirm       -- { name, guid, x, y, map, ticks, loading, id }
local confirmCount = 0

local function PlayerPosition()
	if not UnitPosition then return nil end
	local x, y, _, map = UnitPosition("player")
	if type(x) ~= "number" or type(y) ~= "number" or ns.IsSecret(x) or ns.IsSecret(y) then return nil end
	return x, y, map
end

CancelConfirm = function() confirm = nil end

local function Whisper(c)
	confirm = nil
	if not ns.LiminalEnabled() then return end
	if c.guid and c.guid == lastWhispered then return end
	lastWhispered = c.guid
	SendWhisper(c.name)
end

local function ConfirmTick(id)
	local c = confirm
	if not c or c.id ~= id then return end
	local x, y, map = PlayerPosition()
	if x and c.x and (map ~= c.map or (x - c.x) ^ 2 + (y - c.y) ^ 2 > MOVE_YARDS ^ 2) then return Whisper(c) end
	if not c.loading then
		c.ticks = c.ticks - 1
		if c.ticks <= 0 then confirm = nil; return end
	end
	C_Timer.After(TICK_SECONDS, function() ConfirmTick(id) end)
end

local function StartConfirm(name, guid)
	confirmCount = confirmCount + 1
	local x, y, map = PlayerPosition()
	confirm = { name = name, guid = guid, x = x, y = y, map = map, ticks = CONFIRM_TICKS, id = confirmCount }
	local id = confirmCount
	C_Timer.After(TICK_SECONDS, function() ConfirmTick(id) end)
end

local function OnSucceeded(unit, castGUID, spellID)
	if unit ~= "player" or not IsLiminalSpell(spellID) then return end
	local p = pending
	local guid = (type(castGUID) == "string" and not ns.IsSecret(castGUID)) and castGUID or nil
	-- A success for some other cast leaves the pending one alone.
	if not p or (p.guid and guid and p.guid ~= guid) then return end
	pending = nil
	if not ns.LiminalEnabled() then return end
	local name = p.name
	if not name or (guid and guid == lastWhispered) then return end
	StartConfirm(name, guid)
end

-- /gmage liminal [on|off|text <words>|reset]
function ns.LiminalSlash(arg)
	arg = ns.Trim(arg)
	local word, rest = arg:match("^(%S+)%s*(.*)$")
	word = word and word:lower() or ""
	local p = P()
	if word == "on" or word == "off" then
		p.liminalEnabled = (word == "on")
		ns.Print("Liminal Passage whisper and menu entry are " .. (p.liminalEnabled and "ON" or "OFF"))
		ns.SyncLiminal()
		if ns.RefreshOptions then ns.RefreshOptions() end
	elseif word == "text" then
		ns.SetLiminalText(rest)
		ns.Print("Liminal Passage whisper: " .. ns.LiminalText())
		if ns.RefreshOptions then ns.RefreshOptions() end
	elseif word == "reset" then
		ns.SetLiminalText("")
		ns.Print("Liminal Passage whisper: " .. ns.LiminalText())
		if ns.RefreshOptions then ns.RefreshOptions() end
	else
		ns.Print("Liminal Passage is " .. (ns.LiminalEnabled() and "ON" or "OFF") .. ". Whisper: " .. ns.LiminalText()
			.. ". Use /gmage liminal on, off, text <words>, or reset.")
	end
end

ns.On("UNIT_SPELLCAST_SENT", function(_, unit, target, castGUID, spellID) OnSent(unit, target, castGUID, spellID) end)
ns.On("UNIT_SPELLCAST_SUCCEEDED", function(_, unit, castGUID, spellID) OnSucceeded(unit, castGUID, spellID) end)
for _, ev in ipairs({ "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_FAILED_QUIET", "UNIT_SPELLCAST_INTERRUPTED" }) do
	ns.On(ev, function(_, unit, castGUID, spellID) OnEnd(unit, castGUID, spellID) end)
end
ns.On("UI_ERROR_MESSAGE", CancelConfirm)
ns.On("LOADING_SCREEN_ENABLED", function() if confirm then confirm.loading = true end end)
ns.On("PLAYER_ENTERING_WORLD", function(_, _, isReloadingUi)
	if confirm and confirm.loading and not isReloadingUi then Whisper(confirm) end
end)
ns.On("GROUP_ROSTER_UPDATE", function() if armed then ns.SyncLiminal() end end)
ns.On("PLAYER_REGEN_ENABLED", function() if syncQueued then ns.SyncLiminal() end end)
ns.On("PLAYER_LOGIN", InitAll)
