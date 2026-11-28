----------------------------------------------------------------
-- Trade advert: the ring's Ad button.
--
-- SendChatMessage is HasRestrictions (ChatInfoDocumentation.lua), so the addon never posts. The Ad
-- button on the ring is a SecureActionButtonTemplate button with type "macro" and a macrotext of
-- "/<channel number> <current line>". A click is a hardware click on a secure button, which is
-- allowed, and the template runs the text through C_Macro.RunMacroText
-- (Blizzard_FrameXML/SecureTemplates.lua, SECURE_ACTIONS.macro, line 450). No macro is created.
--
-- When the post shows up in CHAT_MSG_CHANNEL under the player's own name, the addon moves to the
-- next line and rewrites the button's macrotext. Attributes of a secure button cannot change in
-- combat, so the rewrite is queued and applied on PLAYER_REGEN_ENABLED. The Ad button glows once
-- adInterval seconds have passed since the last post.
----------------------------------------------------------------
local _, ns = ...

local AD_MIN_INTERVAL = 300
local AD_DEFAULT_INTERVAL = 600
local AD_TEXT_MAX = 255
ns.AD_MIN_INTERVAL = AD_MIN_INTERVAL

local adSyncQueued = false -- a button rewrite was wanted during combat
local adGlowButton         -- the ring button currently carrying our glow

local function Cut(s, n)
	if #s <= n then return s end
	s = s:sub(1, n)
	local i = #s
	while i > 0 and s:byte(i) >= 0x80 and s:byte(i) < 0xC0 do i = i - 1 end
	if i > 0 and s:byte(i) >= 0xC0 then i = i - 1 end
	s = s:sub(1, i)
	if #(s:match("|*$")) % 2 == 1 then s = s:sub(1, #s - 1) end
	return s
end

-- The usable lines. A line that starts with "/" is dropped: in a macro text it would run as a
-- command instead of being said in the channel.
function ns.AdLines()
	local out = {}
	local lines = ns.profile and ns.profile.adLines
	if type(lines) ~= "table" then return out end
	for _, l in ipairs(lines) do
		if type(l) == "string" then
			-- Every control byte becomes a space, so a line is always exactly one line of text. A newline
			-- would otherwise start a second macro line that the secure button runs as a command.
			l = ns.Trim((l:gsub("[%z\1-\31\127]", " "):gsub(" +", " ")))
			local c = l:sub(1, 1)
			if l ~= "" and c ~= "/" and c ~= "#" then out[#out + 1] = l end
		end
	end
	return out
end

local function AdIndex(n)
	local i = math.floor(tonumber(ns.profile.adIndex) or 1)
	if i < 1 or i > n then i = 1 end
	return i
end

-- The line the button should carry now, cut so "/<n> " plus the line fits the text limit.
function ns.AdCurrentLine()
	local lines = ns.AdLines()
	if #lines == 0 then return nil end
	-- 255 minus "/<channel> " (the real channel number when joined, else two digits).
	return Cut(lines[AdIndex(#lines)], AD_TEXT_MAX - #("/" .. (ns.AdChannelNumber() or 99) .. " "))
end

-- The chat channel number, looked up by name every time. Channel numbers differ per character and
-- Trade is "Trade - City" in a capital, so the name is matched by prefix as a fallback.
function ns.AdChannelNumber()
	local want = ns.Trim(tostring(ns.profile.adChannel or "Trade"))
	if want == "" then return nil end
	if GetChannelName then
		local ok, id = pcall(GetChannelName, want)
		if ok and type(id) == "number" and id > 0 then return id end
	end
	if GetChannelName then
		local lw = want:lower()
		local max = (Constants and Constants.ChatFrameConstants and Constants.ChatFrameConstants.MaxChatChannels) or 20
		for i = 1, max do
			local ok, id, name = pcall(GetChannelName, i)
			if ok and type(id) == "number" and id > 0 and type(name) == "string" and name:lower():sub(1, #lw) == lw then
				return id
			end
		end
	end
	return nil
end

-- What the button runs: "/<channel number> <line>", or nil (advert off, no usable line, or the
-- channel is not joined here).
function ns.AdMacroText()
	local p = ns.profile
	if not p or not p.adEnabled then return nil end
	local line = ns.AdCurrentLine()
	if not line then return nil, "no lines" end
	local chan = ns.AdChannelNumber()
	if not chan then return nil, "no channel" end
	return "/" .. chan .. " " .. line
end

-- Click registration: the ring registers every secure button for "AnyUp" and "AnyDown". The
-- template itself picks the one edge that acts: SecureActionButton_ShouldUseOnKeyDown
-- (SecureTemplates.lua:792) reads the useOnKeyDown attribute, else the ActionButtonUseKeyDown
-- cvar, and SecureActionButton_OnClick ignores the other edge. So one click posts once. We set no
-- useOnKeyDown attribute on purpose, so the player's own key-down setting is followed.

-- Sets the attributes on the ad button. Out of combat only; the caller checks.
function ns.ApplyAdButton(btn)
	local text = ns.AdMacroText()
	btn:SetAttribute("type", "macro")
	if btn:GetAttribute("macrotext") ~= text then btn:SetAttribute("macrotext", text) end
	btn.actionKind, btn.actionId, btn.levelItem = nil, nil, nil
	-- Runs after the secure click. With no text the click did nothing, so say why.
	btn.adPostClick = true
	btn:SetScript("PostClick", function(self)
		if not self:GetAttribute("macrotext") then
			local _, why = ns.AdMacroText()
			if not (ns.profile and ns.profile.adEnabled) then ns.Print("the trade ad is off.")
			elseif why == "no lines" then ns.Print("the trade ad has no lines.")
			else ns.Print("not in the " .. tostring(ns.profile and ns.profile.adChannel) .. " channel here.") end
		end
	end)
end

-- Brings the ring's Ad button in line with the current line and channel. In combat the attributes
-- stay as they are and the change is queued for PLAYER_REGEN_ENABLED. Returns true when the button
-- carries the current text.
function ns.SyncAdButton()
	local btn = ns.RingButton and ns.RingButton("ad")
	if not btn then return false, "no button" end
	if ns.InCombat() then
		if btn:GetAttribute("macrotext") ~= (ns.AdMacroText()) or btn:GetAttribute("type") ~= "macro" then adSyncQueued = true end
		return false, "combat"
	end
	adSyncQueued = false
	local text = ns.AdMacroText()
	if btn:GetAttribute("type") ~= "macro" or btn:GetAttribute("macrotext") ~= text then
		ns.ApplyAdButton(btn)
		ns.Log("ad button text: " .. tostring(text))
	end
	return true
end

local function RingAdButton()
	return ns.RingButton and ns.RingButton("ad")
end

-- Forever shows proc glows through ActionButtonSpellAlertManager (Blizzard_ActionBar).
local function ShowGlow(btn)
	local mgr = ActionButtonSpellAlertManager
	if type(mgr) == "table" and mgr.ShowAlert then return pcall(mgr.ShowAlert, mgr, btn) end
	return false
end

local function HideGlow(btn)
	local mgr = ActionButtonSpellAlertManager
	if type(mgr) == "table" and mgr.HideAlert then return pcall(mgr.HideAlert, mgr, btn) end
	return false
end

function ns.HideAdGlow()
	if adGlowButton then HideGlow(adGlowButton); adGlowButton = nil end
end

-- True once adInterval has passed since the last post. Pressing early is never blocked, it just
-- does not glow.
function ns.AdDue()
	local p = ns.profile
	if not (p and p.adEnabled) then return false end
	local interval = math.max(AD_MIN_INTERVAL, tonumber(p.adInterval) or AD_DEFAULT_INTERVAL)
	return (time() - (tonumber(p.lastAdAt) or 0)) >= interval
end

-- Called from a slow ticker and after changes. No frame work in combat.
function ns.UpdateAdGlow()
	if not ns.AdDue() then ns.HideAdGlow(); return end
	if ns.InCombat() then return end
	local btn = RingAdButton()
	if not btn then ns.HideAdGlow(); return end
	if adGlowButton and adGlowButton ~= btn then HideGlow(adGlowButton) end
	if ShowGlow(btn) then adGlowButton = btn end
end

-- CHAT_MSG_CHANNEL: the player's own line, equal to the line the button carries.
function ns.OnAdChat(text, sender)
	local p = ns.profile
	if not p or not p.adEnabled then return end
	if ns.IsSecret(text) or ns.IsSecret(sender) then return end
	if type(text) ~= "string" or type(sender) ~= "string" or sender == "" or not ns.IsSelf(sender) then return end
	local line = ns.AdCurrentLine()
	if not line or ns.Trim(text) ~= line then return end
	local n = #ns.AdLines()
	p.adIndex = (AdIndex(n) % n) + 1
	p.lastAdAt = time()
	ns.Log("ad posted: " .. line)
	ns.HideAdGlow()
	ns.SyncAdButton()
	if ns.RefreshOptions then ns.RefreshOptions() end
end

function ns.OnRegenEnabled()
	if adSyncQueued then ns.SyncAdButton() end
	ns.UpdateAdGlow()
end

function ns.SetAdEnabled(b)
	local p = ns.profile
	p.adEnabled = b and true or false
	ns.Print("trade advert is now " .. (p.adEnabled and "ON" or "OFF"))
	ns.SyncAdButton()
	if p.adEnabled then
		ns.UpdateAdGlow()
	else
		ns.HideAdGlow()
	end
	if ns.RefreshWheel then ns.RefreshWheel() end
	if ns.RefreshOptions then ns.RefreshOptions() end
end

function ns.SetAdInterval(v)
	v = tonumber(v)
	if not v then return end
	ns.profile.adInterval = math.max(AD_MIN_INTERVAL, math.floor(v))
	ns.UpdateAdGlow()
end

function ns.SetAdChannel(name)
	name = ns.Trim(name)
	if name == "" then return end
	ns.profile.adChannel = name
	ns.SyncAdButton()
end

-- list is a plain array of strings; empty and slash lines are ignored by AdLines.
function ns.SetAdLines(list)
	ns.profile.adLines = list
	ns.profile.adIndex = 1
	ns.SyncAdButton()
	ns.UpdateAdGlow()
end

function ns.InitAd()
	if not ns.adTicker and C_Timer and C_Timer.NewTicker then
		-- The channel can be joined after login and its number can change, so the button text is
		-- re-checked here; it only touches the button when the text differs.
		ns.adTicker = C_Timer.NewTicker(5, function()
			ns.SyncAdButton()
			ns.UpdateAdGlow()
			if ns.RefreshWheel then ns.RefreshWheel() end
		end)
	end
end

ns.On("CHAT_MSG_CHANNEL", function(_, text, sender) ns.OnAdChat(text, sender) end)
