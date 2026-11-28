----------------------------------------------------------------
-- The floating ring: a round launcher in the middle, round buttons orbiting it.
--
-- Pattern (the same idea FishFry's floating bar uses, written for this addon):
--   * The anchor is a 42x42 button: a dark inner shade, the class art as a square icon inset
--     6 px, and a 48x48 square border texture on top that is tinted by role, all in the mage arcane
--     palette (soft frost blue for the brand and ready, cyan tinted for low, rose tinted for out,
--     desaturated blue for unavailable). The launcher icon floats on a soft blue backing glow.
--     Hover recolours the shade and brightens the ring. Left click opens or closes the ring, shift+left locks or unlocks the position, right
--     click opens the settings, a left drag moves it.
--   * Open, the outer buttons sit on a circle around the anchor, the first at 12 o'clock and the
--     rest clockwise. The radius grows when there are many so no two ever overlap. Opening and
--     closing is a short spiral. Opening also grows a blue portal disc with two counter-turning
--     swirls behind the ring (plain textures on a plain frame, so they may animate in any state).
--   * Spell and item actions are SecureActionButtonTemplate buttons: Water, Food, Study on the
--     ring, and every teleport, portal and usable scroll inside a radial flyout that opens around
--     the anchor. Teleports, Portals, Scrolls and Alts are group buttons that open those flyouts.
--     Ad is a secure "macro" button whose macrotext is the next trade line (Ad.lua).
--   * A full screen catcher behind a flyout closes it on an outside click; Escape closes it too.
--
-- Combat: the secure buttons are created, re-pointed, animated and shown or hidden only out of
-- combat, by ns.BuildRing (Core runs it out of combat) and the animator. In combat the ring only
-- shows or hides its plain container frame, with no animation, and the layout is deferred to
-- PLAYER_REGEN_ENABLED through ns.rebuildPending. Secure buttons carry no OnMouseDown or OnMouseUp
-- scripts; they use RegisterForClicks("AnyUp", "AnyDown") and the template's own attributes.
--
-- Forever API notes (forever branch of Gethe/wow-ui-source): SetScale, SetAlpha, SetFrameStrata,
-- SetFrameLevel, SetClampedToScreen, SetMovable, StartMoving, StopMovingOrSizing, RegisterForDrag,
-- GetEffectiveScale, SetPoint, GetPoint, ClearAllPoints, SetSize, SetColorTexture, SetTexCoord,
-- SetTexture, RegisterForClicks, SetAttribute, GetPhysicalScreenSize, IsShiftKeyDown and
-- C_Timer.After are in the generated API documentation. SetVertexColor, PickupMacro,
-- GameTooltip:SetOwner / AddLine / SetSpellByID / SetItemByID and UISpecialFrames are not in the
-- generated docs but are used by the Blizzard sources on that branch (or are engine globals).
----------------------------------------------------------------
local _, ns = ...

local BTN = 42             -- button face
local ICON_INSET = 6
local RING_SIZE = 48       -- the ring texture is drawn a little larger than the face
local DEFAULT_RADIUS = 58
local SPACING = 3
local OPEN_TIME, CLOSE_TIME, STAGGER = 0.62, 0.42, 0.14
local OPEN_START_RADIUS = 0.16  -- share of the radius the buttons start from
local OPEN_START_SCALE = 0.48
local OPEN_WOBBLE, CLOSE_WOBBLE = 0.23, 0.20   -- radians of sideways sway mid flight
local DISC_FULL_AT = 0.44      -- the portal disc reaches full size
local DISC_ALPHA_FULL_AT = 0.38
local DISC_START_SCALE, DISC_START_ALPHA = 0.28, 0.12
local SWIRL_TURN_A, SWIRL_TURN_B = 2.4, -3.1   -- radians per second, opposite ways
local SPIN = 1.1           -- radians the spiral turns before settling
local HOLD = 0.15          -- seconds a drag keeps swallowing the click that ends it

local RING_TEXTURE = "Interface\\AddOns\\GigaMage\\Media\\border"
local GLOW_TEXTURE = "Interface\\AddOns\\GigaMage\\Media\\backing_glow"
local DISC_TEXTURE = "Interface\\AddOns\\GigaMage\\Media\\portal_disc"
local SWIRL_TEXTURE = "Interface\\AddOns\\GigaMage\\Media\\portal_swirl"
local SWIRL2_TEXTURE = "Interface\\AddOns\\GigaMage\\Media\\portal_swirl2"
local GLOW_SIZE = 44           -- the backing glow behind the launcher icon (the icon is 30)
local ALT_ICON = "Interface\\Icons\\INV_Misc_Note_01"
local AD_ICON = 134400     -- the "?" the macro window uses

-- Mage frost blue palette. No yellow, orange or copper anywhere: every role keeps blue at or above red.
local BLUE = { 0.62, 0.83, 1.00 }
local BLUE_HOVER = { 0.80, 0.92, 1.00 }
local CYAN = { 0.45, 0.95, 1.00 }
local ROSE = { 0.95, 0.40, 0.55 }
local RUNE_BLEND = 0.40        -- how far a low or out rune pulls the blue toward cyan or rose
local function Blend(a, b, k) return { a[1] + (b[1] - a[1]) * k, a[2] + (b[2] - a[2]) * k, a[3] + (b[3] - a[3]) * k } end
local RING_COLORS = {
	brand = BLUE,
	ready = BLUE,
	missing = Blend(BLUE, ROSE, RUNE_BLEND),
	warning = Blend(BLUE, CYAN, RUNE_BLEND),
	grey = { 0.58, 0.67, 0.80 },   -- desaturated blue
}
ns.RING_COLORS = RING_COLORS
ns.PALETTE = { blue = BLUE, hover = BLUE_HOVER, cyan = CYAN, rose = ROSE, blend = RUNE_BLEND,
	borderAlpha = 0.6, hoverAlpha = 0.9, greyAlpha = 0.4, shade = { 0.05, 0.09, 0.16 }, shadeAlpha = 0.6,
	text = { 0.90, 0.96, 1.00 } }
local SHADE = ns.PALETTE.shade
local SHADE_HOVER = { 0.09, 0.15, 0.26 }
local TEXT = ns.PALETTE.text
ns.ANIM = { open = OPEN_TIME, close = CLOSE_TIME, stagger = STAGGER, startRadius = OPEN_START_RADIUS,
	startScale = OPEN_START_SCALE, discFullAt = DISC_FULL_AT, discStartScale = DISC_START_SCALE }

local launcher, ringFrame, catcher, animFrame, discFrame
local secureRing, plainRing = {}, {}
local ringEntries = {}      -- { btn, x, y, angle, radius } for the ring as last built
local flyouts = {}          -- kind -> { frame, buttons, entries, n }
local allButtons = {}
local activeFlyout
local justDragged, dragging = false, false
local anim
local escNames = {}
local visibilityPending = false
ns.expanded = false
ns.ringItems = {}
ns.badgeState = "idle"

----------------------------------------------------------------
-- Geometry. First button at 12 o'clock, then clockwise. The radius never drops under the default
-- and grows so neighbouring faces keep about SPACING between them: chord = 2 r sin(pi / n).
----------------------------------------------------------------
function ns.RingRadius(n)
	if n < 3 then return DEFAULT_RADIUS end
	return math.max(DEFAULT_RADIUS, (BTN + SPACING) / (2 * math.sin(math.pi / n)))
end

function ns.RingPositions(n)
	local out = {}
	local r = ns.RingRadius(n)
	for i = 1, n do
		local angle = math.pi / 2 - (i - 1) * 2 * math.pi / n
		out[i] = { x = math.cos(angle) * r, y = math.sin(angle) * r, angle = angle, radius = r }
	end
	return out
end

-- One physical pixel in this frame's units.
local function Pixel(frame)
	local ph
	if GetPhysicalScreenSize then
		local _, h = GetPhysicalScreenSize()
		ph = h
	end
	local es = frame.GetEffectiveScale and frame:GetEffectiveScale()
	if type(ph) == "number" and ph > 0 and type(es) == "number" and es > 0 then return 768 / ph / es end
	return 1
end

----------------------------------------------------------------
-- State: what colour a button's ring shows.
----------------------------------------------------------------
local function ReagentByKey(key)
	for _, r in ipairs(ns.ReagentStatus()) do
		if r.key == key then return r end
	end
end

-- Nothing in the bags is red (the spell cannot be cast), under the minimum is yellow, else green.
function ns.ReagentRingState(r)
	if not r then return "grey" end
	if r.have <= 0 then return "missing" end
	if r.low then return "warning" end
	return "ready"
end

-- The anchor shows the worst reagent: red, then yellow, else the brand orange.
function ns.AnchorRole()
	local role = "brand"
	for _, r in ipairs(ns.ReagentStatus()) do
		local s = ns.ReagentRingState(r)
		if s == "missing" then return "missing" end
		if s == "warning" then role = "warning" end
	end
	return role
end

local function OnlineCount()
	local n = 0
	for _, a in ipairs(ns.AltList()) do
		if not a.same and ns.IsOnline(a) then n = n + 1 end
	end
	return n
end

-- role and the number shown on the small badge (nil for none) for a ring item.
function ns.ItemState(item)
	if item.id == "alts" then
		local n = OnlineCount()
		return (n > 0 and "ready" or "grey"), n
	elseif item.id == "ad" then
		if not (ns.profile and ns.profile.adEnabled) then return "grey" end
		if ns.AdDue() then return "warning" end
		return "brand"
	elseif item.reagent then
		local r = ReagentByKey(item.reagent)
		return ns.ReagentRingState(r), r and r.have
	elseif item.flyout and item.noBadge then
		return (#(item.actions or {}) > 0 and "ready" or "grey")
	elseif item.flyout then
		local n = 0
		for _, a in ipairs(item.actions or {}) do n = n + (a.count or 1) end
		return (n > 0 and "ready" or "grey"), n
	end
	return "ready"
end

----------------------------------------------------------------
-- Round button
----------------------------------------------------------------
local function Style(b)
	local c = RING_COLORS[b.role or "brand"] or RING_COLORS.brand
	local hover = b.hovering
	local grey = b.role == "grey"
	local sh = hover and SHADE_HOVER or SHADE
	b.shade:SetColorTexture(sh[1], sh[2], sh[3], hover and 0.75 or ns.PALETTE.shadeAlpha)
	-- Hover brightens toward the pale blue; a rune tinted role keeps half of its own tint.
	local hc = c
	if hover then hc = (b.role == "brand" or b.role == "ready") and BLUE_HOVER or Blend(c, BLUE_HOVER, 0.5) end
	local alpha = grey and ns.PALETTE.greyAlpha or (hover and ns.PALETTE.hoverAlpha or ns.PALETTE.borderAlpha)
	b.ring:SetVertexColor(hc[1], hc[2], hc[3], alpha)
	for _, l in ipairs(b.lines) do l:SetColorTexture(hc[1], hc[2], hc[3], alpha) end
	if grey then b.icon:SetVertexColor(0.52, 0.58, 0.68, 0.86) else b.icon:SetVertexColor(1, 1, 1, 1) end
end

local function SetRole(b, role)
	b.role = role
	Style(b)
end

local function PulseUpdate(self, dt)
	self.pulseT = (self.pulseT or 0) + (dt or 0)
	self.ring:SetAlpha(0.6 + 0.4 * math.abs(math.sin(self.pulseT * 3)))
end

-- Plain buttons and the secure Ad button: only regions and a script change, nothing protected.
local function SetPulse(b, on)
	if on and not b.pulsing then
		b.pulsing = true
		b:SetScript("OnUpdate", PulseUpdate)
	elseif not on and b.pulsing then
		b.pulsing = false
		b:SetScript("OnUpdate", nil)
		b.ring:SetAlpha(1)
	end
end

local function ApplyPixel(b)
	local px = Pixel(b)
	b.lines[1]:SetHeight(px)
	b.lines[2]:SetHeight(px)
	b.lines[3]:SetWidth(px)
	b.lines[4]:SetWidth(px)
end

local function MakeButton(parent, name, secure)
	local b = CreateFrame("Button", name, parent, secure and "SecureActionButtonTemplate" or nil)
	b:SetSize(BTN, BTN)
	b:SetFrameLevel((parent:GetFrameLevel() or 0) + 5)
	if secure then
		b:RegisterForClicks("AnyUp", "AnyDown")
	else
		b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	end
	b.isSecure = secure and true or false

	b.shade = b:CreateTexture(nil, "BACKGROUND")
	b.shade:SetPoint("TOPLEFT", b, "TOPLEFT", ICON_INSET, -ICON_INSET)
	b.shade:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -ICON_INSET, ICON_INSET)
	b.icon = b:CreateTexture(nil, "ARTWORK")
	b.icon:SetPoint("TOPLEFT", b, "TOPLEFT", ICON_INSET, -ICON_INSET)
	b.icon:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -ICON_INSET, ICON_INSET)
	b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	b.ring = b:CreateTexture(nil, "OVERLAY")
	b.ring:SetTexture(RING_TEXTURE)
	b.ring:SetPoint("CENTER", b, "CENTER", 0, 0)
	b.ring:SetSize(RING_SIZE, RING_SIZE)

	-- Thin square border around the icon, one physical pixel wide.
	local top = b:CreateTexture(nil, "OVERLAY")
	top:SetPoint("TOPLEFT", b, "TOPLEFT", ICON_INSET, -ICON_INSET)
	top:SetPoint("TOPRIGHT", b, "TOPRIGHT", -ICON_INSET, -ICON_INSET)
	local bottom = b:CreateTexture(nil, "OVERLAY")
	bottom:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", ICON_INSET, ICON_INSET)
	bottom:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -ICON_INSET, ICON_INSET)
	local left = b:CreateTexture(nil, "OVERLAY")
	left:SetPoint("TOPLEFT", b, "TOPLEFT", ICON_INSET, -ICON_INSET)
	left:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", ICON_INSET, ICON_INSET)
	local right = b:CreateTexture(nil, "OVERLAY")
	right:SetPoint("TOPRIGHT", b, "TOPRIGHT", -ICON_INSET, -ICON_INSET)
	right:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -ICON_INSET, ICON_INSET)
	b.lines = { top, bottom, left, right }

	local font = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
	b.count = b:CreateFontString(nil, "OVERLAY")
	b.count:SetFont(font, 10, "OUTLINE")
	b.count:SetPoint("TOPRIGHT", b, "TOPRIGHT", -3, -3)
	b.count:SetTextColor(TEXT[1], TEXT[2], TEXT[3], 1)
	b.label = b:CreateFontString(nil, "OVERLAY")
	b.label:SetFont(font, 8, "OUTLINE")
	b.label:SetPoint("BOTTOM", b, "BOTTOM", 0, 7)
	b.label:SetWidth(34)
	b.label:SetTextColor(TEXT[1], TEXT[2], TEXT[3], 1)

	b:SetScript("OnEnter", function(self)
		self.hovering = true
		Style(self)
		if self.tip then self.tip(self) end
	end)
	b:SetScript("OnLeave", function(self)
		self.hovering = false
		Style(self)
		GameTooltip:Hide()
	end)

	allButtons[#allButtons + 1] = b
	ApplyPixel(b)
	b.role = "brand"
	Style(b)
	return b
end

function ns.RefreshPixels()
	if ns.InCombat() then return end
	for _, b in ipairs(allButtons) do ApplyPixel(b) end
end
ns.On("UI_SCALE_CHANGED", ns.RefreshPixels)
ns.On("DISPLAY_SIZE_CHANGED", ns.RefreshPixels)

----------------------------------------------------------------
-- Tooltips
----------------------------------------------------------------
local function ReagentLines()
	for _, r in ipairs(ns.ReagentStatus()) do
		local line = string.format("%s: %d/%d", r.name, r.have, r.min)
		if r.low then line = line .. string.format(", buy %d", r.buy) end
		if r.low then GameTooltip:AddLine(line, ROSE[1], ROSE[2], ROSE[3]) else GameTooltip:AddLine(line, 0.7, 0.85, 1) end
	end
end

local function LauncherTooltip(owner)
	GameTooltip:SetOwner(owner or UIParent, "ANCHOR_LEFT")
	GameTooltip:ClearLines()
	GameTooltip:AddLine("GigaMage", BLUE_HOVER[1], BLUE_HOVER[2], BLUE_HOVER[3])
	ReagentLines()
	GameTooltip:AddLine("Click: open ring. Shift: lock", 0.8, 0.8, 0.8)
	GameTooltip:AddLine((ns.profile and ns.profile.locked) and "Right click: settings. Locked" or "Right click: settings. Drag: move", 0.8, 0.8, 0.8)
	GameTooltip:Show()
end
ns.LauncherTooltip = LauncherTooltip

local function ActionTooltip(btn)
	GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
	if btn.actionKind == "spell" then GameTooltip:SetSpellByID(btn.actionId)
	elseif btn.actionKind == "item" then GameTooltip:SetItemByID(btn.actionId) end
	if btn.levelItem then
		-- Conjured item: the level needed to use it, only when the client knows it.
		local level, name = ns.ItemMinLevel(btn.levelItem)
		if level then GameTooltip:AddLine(string.format("Use at level %d", level), TEXT[1], TEXT[2], TEXT[3]) end
	end
	GameTooltip:Show()
end

local function GroupTooltip(btn)
	local it = btn.item
	if not it then return end
	GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
	GameTooltip:ClearLines()
	GameTooltip:AddLine(it.name or it.id, BLUE_HOVER[1], BLUE_HOVER[2], BLUE_HOVER[3])
	if it.id == "ad" then
		if not ns.profile.adEnabled then
			GameTooltip:AddLine("Off. Enable in settings.", 0.6, 0.6, 0.6)
		elseif ns.AdDue() then
			GameTooltip:AddLine("Advert due. Click to post.", CYAN[1], CYAN[2], CYAN[3])
		else
			GameTooltip:AddLine("Click to post the ad.", 0.8, 0.8, 0.8)
		end
	elseif it.id == "alts" then
		GameTooltip:AddLine(OnlineCount() .. " online. Click to open.", 0.8, 0.8, 0.8)
		local st = ns.inviteStatus
		if st and st.state == "inviting" then GameTooltip:AddLine("Inviting " .. st.name .. "...", 0.8, 0.8, 1)
		elseif st and st.state == "joined" then GameTooltip:AddLine(st.name .. " joined", 0.7, 0.85, 1) end
	else
		GameTooltip:AddLine(#(it.actions or {}) .. " known. Click to open.", 0.8, 0.8, 0.8)
		if it.reagent then
			local r = ReagentByKey(it.reagent)
			if r then
				local line = string.format("%s: %d/%d", r.name, r.have, r.min)
				if r.have <= 0 then GameTooltip:AddLine(line .. ", out", ROSE[1], ROSE[2], ROSE[3])
				elseif r.low then GameTooltip:AddLine(line .. string.format(", buy %d", r.buy), CYAN[1], CYAN[2], CYAN[3])
				else GameTooltip:AddLine(line, 0.7, 0.85, 1) end
			end
		end
	end
	GameTooltip:Show()
end

----------------------------------------------------------------
-- Animator: a short spiral. Out of combat only; in combat it stops and the layout waits.
----------------------------------------------------------------
local function Clamp01(x) return math.min(1, math.max(0, x)) end

-- Puts every entry at its resting place. Only called out of combat (or for plain frames).
local function PlaceEntries(entries)
	for _, e in ipairs(entries) do
		local b = e.btn
		b:ClearAllPoints()
		b:SetPoint("CENTER", launcher, "CENTER", e.x, e.y)
		b:SetScale(1)
		b:SetAlpha(1)
	end
end

-- Containers that parent secure buttons (the ring, the secure flyouts) are protected in effect:
-- Show, Hide and SetPoint on them in lockdown raise ADDON_ACTION_BLOCKED. So in combat a container
-- left exactly as it is (fully visible, never faded: a faded secure button would stay clickable
-- and could cast by accident), and the real Show or Hide is remembered here and applied by
-- ns.SettleContainers on PLAYER_REGEN_ENABLED. A container that is really hidden cannot be shown in
-- combat; that returns false and the show waits. (Nothing on the forever branch says plain parents
-- of secure buttons are exempt, so none is treated as exempt.)
local deferred = {}

local function SetContainerShown(frame, shown)
	if ns.InCombat() then
		ns.rebuildPending = true
		if shown and frame:IsShown() then
			deferred[frame] = nil -- cancels a pending close
			return true
		end
		deferred[frame] = shown and true or false
		return false
	end
	deferred[frame] = nil
	frame:SetAlpha(1)
	if shown then frame:Show() else frame:Hide() end
	return true
end

function ns.SettleContainers()
	if ns.InCombat() then return end
	for frame, shown in pairs(deferred) do
		deferred[frame] = nil
		frame:SetAlpha(1)
		if shown then frame:Show() else frame:Hide() end
	end
end

----------------------------------------------------------------
-- Portal disc: a blue disc and two counter-turning swirls behind the ring while it opens. Plain
-- textures on a plain frame that never holds a secure button, so they animate in any state.
----------------------------------------------------------------
local function BuildDisc()
	discFrame = CreateFrame("Frame", "GigaMageDisc", UIParent)
	discFrame:SetSize(1, 1)
	discFrame:SetFrameStrata("MEDIUM")
	discFrame:SetFrameLevel(20) -- under the ring (30) and the launcher (40)
	discFrame:EnableMouse(false)
	discFrame:SetPoint("CENTER", launcher, "CENTER", 0, 0)
	local disc = discFrame:CreateTexture(nil, "BACKGROUND")
	disc:SetTexture(DISC_TEXTURE)
	disc:SetBlendMode("BLEND")
	disc:SetAllPoints(discFrame)
	local swirlA = discFrame:CreateTexture(nil, "ARTWORK")
	swirlA:SetTexture(SWIRL_TEXTURE)
	swirlA:SetBlendMode("ADD")
	swirlA:SetPoint("CENTER", discFrame, "CENTER", 0, 0)
	local swirlB = discFrame:CreateTexture(nil, "ARTWORK")
	swirlB:SetTexture(SWIRL2_TEXTURE)
	swirlB:SetBlendMode("ADD")
	swirlB:SetPoint("CENTER", discFrame, "CENTER", 0, 0)
	discFrame.disc, discFrame.swirlA, discFrame.swirlB = disc, swirlA, swirlB
	discFrame:SetAlpha(0)
	discFrame:Hide()
end

local function HideDisc()
	if not discFrame then return end
	discFrame:SetAlpha(0)
	discFrame:SetScale(1)
	discFrame:Hide()
end

local function SizeDisc(radius)
	local d = 2 * (radius + BTN / 2 + 6)
	discFrame:SetSize(d, d)
	discFrame.swirlA:SetSize(d * 0.92, d * 0.92)
	discFrame.swirlB:SetSize(d * 0.66, d * 0.66)
end

-- t seconds into the opening: grow from DISC_START_SCALE to full by DISC_FULL_AT, then fade out by OPEN_TIME.
local function PoseDisc(t)
	if not discFrame then return end
	local grow = Clamp01(t / DISC_FULL_AT)
	local bloom = Clamp01(t / DISC_ALPHA_FULL_AT)
	local fade = Clamp01((t - DISC_FULL_AT) / (OPEN_TIME - DISC_FULL_AT))
	discFrame:SetScale(1 - (1 - DISC_START_SCALE) * ((1 - grow) ^ 1.18))
	discFrame:SetAlpha((DISC_START_ALPHA + (1 - DISC_START_ALPHA) * (bloom ^ 1.4)) * (1 - fade))
	if discFrame.swirlA.SetRotation then
		discFrame.swirlA:SetRotation(SWIRL_TURN_A * t)
		discFrame.swirlB:SetRotation(SWIRL_TURN_B * t)
	end
end

function ns.DiscFrame() return discFrame end

-- Stops the running animation. Out of combat it settles every button at its resting place; in
-- combat protected frames cannot be moved, so only alpha is restored, the container is faded, and
-- the layout waits for PLAYER_REGEN_ENABLED.
local function FinishAnim()
	local a = anim
	if not a then return end
	anim = nil
	animFrame:SetScript("OnUpdate", nil)
	HideDisc()
	if ns.InCombat() then
		for _, e in ipairs(a.entries) do e.btn:SetAlpha(1) end
		ns.rebuildPending = true
	else
		PlaceEntries(a.entries)
	end
	SetContainerShown(a.frame, a.expanding)
end

local function Pose(a)
	local n = #a.entries
	local phase = a.duration - STAGGER
	for i, e in ipairs(a.entries) do
		local delay = n > 1 and STAGGER * (i - 1) / (n - 1) or 0
		local p = Clamp01((a.t - delay) / phase)
		local radius, angle, scale, alpha
		if a.expanding then
			local ease = 1 - (1 - p) ^ 3
			radius = e.radius * (OPEN_START_RADIUS + (1 - OPEN_START_RADIUS) * ease)
			angle = e.angle + SPIN * (1 - ease) - OPEN_WOBBLE * math.sin(math.pi * p)
			scale = OPEN_START_SCALE + (1 - OPEN_START_SCALE) * ease
			alpha = Clamp01(p * 3)
		else
			local ease = p ^ 1.35
			radius = e.radius * (1 - 0.86 * ease)
			angle = e.angle - SPIN * ease - CLOSE_WOBBLE * math.sin(math.pi * p)
			scale = 1 - 0.52 * ease
			alpha = 1 - Clamp01((p - 0.42) / 0.58)
		end
		local b = e.btn
		b:ClearAllPoints()
		-- A point offset is in the button's own scale, so divide the scale back out.
		b:SetPoint("CENTER", launcher, "CENTER", math.cos(angle) * radius / scale, math.sin(angle) * radius / scale)
		b:SetScale(scale)
		b:SetAlpha(alpha)
	end
	if a.disc then PoseDisc(a.t) end
end

function ns.IsAnimating() return anim ~= nil end

function ns.AnimStep(dt)
	local a = anim
	if not a then return end
	if ns.InCombat() then FinishAnim() return end
	a.t = a.t + (dt or 0)
	if a.t >= a.duration then FinishAnim() return end
	Pose(a)
end

local function StartAnim(frame, entries, expanding)
	FinishAnim()
	if #entries == 0 then
		SetContainerShown(frame, expanding)
		return
	end
	anim = { frame = frame, entries = entries, expanding = expanding, t = 0,
		duration = expanding and OPEN_TIME or CLOSE_TIME }
	-- The disc is decoration, not secure, so it may animate freely. Only for an opening.
	if expanding and discFrame then
		anim.disc = true
		SizeDisc(entries[1].radius)
		discFrame:Show()
	end
	SetContainerShown(frame, true)
	Pose(anim)
	animFrame:SetScript("OnUpdate", function(_, dt) ns.AnimStep(dt) end)
end

----------------------------------------------------------------
-- Ring visibility
----------------------------------------------------------------
local function ShowRing(expanding)
	if ns.InCombat() then
		-- No animation and no layout in combat: the container only fades, the rest waits.
		FinishAnim()
		return SetContainerShown(ringFrame, expanding)
	end
	StartAnim(ringFrame, ringEntries, expanding)
end

function ns.ToggleRing()
	if not launcher then return false end
	if activeFlyout then ns.CloseFlyout(); return true end
	if not ns.expanded and ns.InCombat() and not ringFrame:IsShown() then
		-- A hidden container holding secure buttons cannot be shown in combat.
		ns.Print("the ring cannot open in combat.")
		return true
	end
	if ns.expanded and ns.InCombat() then ns.Print("the ring closes after combat.") end
	ns.expanded = not ns.expanded
	ns.panelOpen = ns.expanded
	if ns.expanded and ns.PingAlts then ns.PingAlts() end
	ShowRing(ns.expanded)
	if ns.expanded then ns.RefreshWheel() end
	return true
end

----------------------------------------------------------------
-- Flyouts
----------------------------------------------------------------
-- Flyouts that stay open after a cast.
local STAY_OPEN = { water = true, food = true }

local function Cap(s) return (s:gsub("^%l", string.upper)) end

local function GetFlyout(kind)
	local f = flyouts[kind]
	if f then return f end
	local name = "GigaMageFlyout" .. Cap(kind)
	local frame = CreateFrame("Frame", name, UIParent)
	frame:SetSize(1, 1)
	frame:SetPoint("CENTER", launcher, "CENTER", 0, 0)
	frame:SetFrameStrata("MEDIUM")
	frame:SetFrameLevel(30)
	frame:Hide()
	frame:SetScript("OnHide", function()
		-- Escape (UISpecialFrames) hides the frame directly; finish the close properly.
		if activeFlyout == kind then ns.CloseFlyout() end
	end)
	-- Escape hides special frames; in combat that would be a blocked Hide, so these names are
	-- taken out of UISpecialFrames while in combat (see PLAYER_REGEN_DISABLED below).
	escNames[#escNames + 1] = name
	if UISpecialFrames and not ns.InCombat() then table.insert(UISpecialFrames, name) end
	f = { frame = frame, buttons = {}, entries = {}, n = 0, kind = kind }
	flyouts[kind] = f
	return f
end

local function ApplySecure(b, a)
	b:SetAttribute("macrotext", nil)
	if b.adPostClick then b:SetScript("PostClick", nil); b.adPostClick = nil end
	b:SetAttribute("type", a.kind)
	if a.kind == "spell" then
		b:SetAttribute("spell", a.id)
		b:SetAttribute("item", nil)
	else
		b:SetAttribute("item", "item:" .. a.id)
		b:SetAttribute("spell", nil)
	end
	b.actionKind, b.actionId = a.kind, a.id
	b.levelItem = a.levelItem
	b.icon:SetTexture(a.icon)
	b.tip = ActionTooltip
end

-- The small number on a flyout button: a scroll stack count, or for a conjure rank the level
-- needed to use what it conjures. Empty when that level is not known (never a guess).
local function BadgeText(b, a)
	if a.levelItem then
		local level = ns.ItemMinLevel(a.levelItem)
		return level and tostring(level) or ""
	end
	return a.count and a.count > 1 and tostring(a.count) or ""
end

local function ClearSecure(b)
	b:Hide()
	b:SetAttribute("type", nil)
	b:SetAttribute("macrotext", nil)
	b:SetAttribute("spell", nil)
	b:SetAttribute("item", nil)
	b.item, b.actionKind, b.actionId = nil, nil, nil
end

-- Out of combat only (BuildRing).
local function BuildSecureFlyout(kind, actions)
	local f = GetFlyout(kind)
	local pos = ns.RingPositions(#actions)
	f.entries = {}
	for i, a in ipairs(actions) do
		local b = f.buttons[i]
		if not b then
			b = MakeButton(f.frame, "GigaMageFlyout" .. Cap(kind) .. i, true)
			-- A click on a spell closes the flyout, on the release only: closing on the press could
			-- take the button away before the release and lose the action. Water and Food stay open
			-- so a mage can conjure again and again; they close on the anchor, Escape or the catcher.
			if not STAY_OPEN[kind] then
				b:SetScript("PostClick", function(_, _, down)
					if not down then ns.CloseFlyout() end
				end)
			end
			f.buttons[i] = b
		end
		ApplySecure(b, a)
		b.count:SetText(BadgeText(b, a))
		b.badgeAction = a
		b.label:SetText("")
		SetRole(b, "ready")
		b:ClearAllPoints()
		b:SetPoint("CENTER", launcher, "CENTER", pos[i].x, pos[i].y)
		b:SetScale(1)
		b:SetAlpha(1)
		b:Show()
		f.entries[i] = { btn = b, x = pos[i].x, y = pos[i].y, angle = pos[i].angle, radius = pos[i].radius }
	end
	for j = #actions + 1, #f.buttons do ClearSecure(f.buttons[j]) end
	f.n = #actions
end

local function ClassColor(class)
	local cc = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
	if cc then return cc.r, cc.g, cc.b end
	return 0.45, 0.6, 0.9
end

function ns.ChipState(entry)
	if entry.same then return "same" end
	if ns.IsOnline(entry) then return "online" end
	return "offline"
end

----------------------------------------------------------------
-- Alt panel. Left column Kalimdor, right column Eastern Kingdoms, one card per town, towns north
-- first. All plain frames: a party invite is not a protected action (C_PartyInfo.InviteUnit in
-- PartyInfoDocumentation.lua carries no HasRestrictions or hardware event flag), so nothing here is
-- secure and the panel updates in combat too.
----------------------------------------------------------------
local PANEL = { cardW = 150, pad = 5, head = 17, row = 20, rowGap = 3, cardGap = 6, labelH = 16, gutter = 34 }
local DIM = { 0.55, 0.62, 0.72 }

local function Tip(owner, text)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	GameTooltip:ClearLines()
	GameTooltip:AddLine(text, BLUE_HOVER[1], BLUE_HOVER[2], BLUE_HOVER[3])
	GameTooltip:Show()
end

local function Box(parent, r, g, b, a)
	local t = parent:CreateTexture(nil, "BACKGROUND")
	t:SetColorTexture(r, g, b, a)
	return t
end

local function NewCard(f, i)
	local c = {}
	c.frame = CreateFrame("Frame", nil, f.frame)
	c.frame:SetFrameLevel((f.frame:GetFrameLevel() or 0) + 1)
	c.bg = Box(c.frame, SHADE[1], SHADE[2], SHADE[3], 0.92)
	c.bg:SetAllPoints(c.frame)
	c.edges = {}
	for k = 1, 4 do c.edges[k] = c.frame:CreateTexture(nil, "BORDER") end
	c.edges[1]:SetPoint("TOPLEFT", c.frame, "TOPLEFT", 0, 0)
	c.edges[1]:SetPoint("TOPRIGHT", c.frame, "TOPRIGHT", 0, 0)
	c.edges[1]:SetHeight(1)
	c.edges[2]:SetPoint("BOTTOMLEFT", c.frame, "BOTTOMLEFT", 0, 0)
	c.edges[2]:SetPoint("BOTTOMRIGHT", c.frame, "BOTTOMRIGHT", 0, 0)
	c.edges[2]:SetHeight(1)
	c.edges[3]:SetPoint("TOPLEFT", c.frame, "TOPLEFT", 0, 0)
	c.edges[3]:SetPoint("BOTTOMLEFT", c.frame, "BOTTOMLEFT", 0, 0)
	c.edges[3]:SetWidth(1)
	c.edges[4]:SetPoint("TOPRIGHT", c.frame, "TOPRIGHT", 0, 0)
	c.edges[4]:SetPoint("BOTTOMRIGHT", c.frame, "BOTTOMRIGHT", 0, 0)
	c.edges[4]:SetWidth(1)

	local font = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
	c.head = CreateFrame("Button", nil, c.frame)
	c.head:SetSize(PANEL.cardW - 2 * PANEL.pad, PANEL.head)
	c.head:SetPoint("TOPLEFT", c.frame, "TOPLEFT", PANEL.pad, -PANEL.pad)
	c.head:RegisterForClicks("LeftButtonUp")
	c.head.title = c.head:CreateFontString(nil, "OVERLAY")
	c.head.title:SetFont(font, 12, "OUTLINE")
	c.head.title:SetPoint("LEFT", c.head, "LEFT", 2, 0)
	c.head.count = c.head:CreateFontString(nil, "OVERLAY")
	c.head.count:SetFont(font, 11, "OUTLINE")
	c.head.count:SetPoint("RIGHT", c.head, "RIGHT", -2, 0)
	c.head:SetScript("OnEnter", function(self)
		self.hovering = true
		local card = self.card
		if card then
			ns.StyleAltCard(card)
			Tip(self, (card.model and card.model.online or 0) > 0 and "Invite all here" or "Nobody online here")
		end
	end)
	c.head:SetScript("OnLeave", function(self)
		self.hovering = false
		if self.card then ns.StyleAltCard(self.card) end
		GameTooltip:Hide()
	end)
	c.head:SetScript("OnClick", function(self)
		local card = self.card
		if card and card.model and card.model.online > 0 then ns.InviteTown(card.model) end
	end)
	c.head.card = c
	c.rows = {}
	f.cards[i] = c
	return c
end

local function NewRow(c, j)
	local font = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
	local r = CreateFrame("Button", nil, c.frame)
	r:SetSize(PANEL.cardW - 2 * PANEL.pad, PANEL.row)
	r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	r.bg = Box(r, 0, 0, 0, 0.35)
	r.bg:SetAllPoints(r)
	r.stripe = r:CreateTexture(nil, "ARTWORK")
	r.stripe:SetPoint("TOPLEFT", r, "TOPLEFT", 0, 0)
	r.stripe:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 0, 0)
	r.stripe:SetWidth(4)
	r.name = r:CreateFontString(nil, "OVERLAY")
	r.name:SetFont(font, 11, "OUTLINE")
	r.name:SetPoint("LEFT", r, "LEFT", 10, 0)
	r:SetScript("OnEnter", function(self)
		self.hovering = true
		ns.StyleAltRow(self)
		if self.entry then Tip(self, self.online and "Click invite, right whisper" or "Offline") end
	end)
	r:SetScript("OnLeave", function(self)
		self.hovering = false
		ns.StyleAltRow(self)
		GameTooltip:Hide()
	end)
	r:SetScript("OnClick", function(self, which)
		if not self.entry or not self.online then return end -- offline rows do nothing
		if which == "RightButton" then ns.WhisperAlt(self.entry) else ns.InviteAlt(self.entry) end
	end)
	c.rows[j] = r
	return r
end

function ns.StyleAltRow(r)
	if r.online then
		local bg = r.hovering and SHADE_HOVER or { 0, 0, 0 }
		r.name:SetTextColor(TEXT[1], TEXT[2], TEXT[3], 1)
		r.bg:SetColorTexture(bg[1], bg[2], bg[3], r.hovering and 0.9 or 0.35)
		r.stripe:SetColorTexture(r.sr or BLUE[1], r.sg or BLUE[2], r.sb or BLUE[3], 1)
	else
		r.name:SetTextColor(DIM[1], DIM[2], DIM[3], 0.8)
		r.bg:SetColorTexture(0, 0, 0, 0.3)
		r.stripe:SetColorTexture(DIM[1], DIM[2], DIM[3], 0.5)
	end
end

function ns.StyleAltCard(c)
	local live = c.model and c.model.online > 0
	local col = live and (c.head.hovering and BLUE_HOVER or BLUE) or RING_COLORS.grey
	local a = live and (c.head.hovering and ns.PALETTE.hoverAlpha or ns.PALETTE.borderAlpha) or ns.PALETTE.greyAlpha
	for _, e in ipairs(c.edges) do e:SetColorTexture(col[1], col[2], col[3], a) end
	local t = live and TEXT or DIM
	c.head.title:SetTextColor(t[1], t[2], t[3], 1)
	c.head.count:SetTextColor(col[1], col[2], col[3], 1)
end

local function Label(f, i)
	local fs = f.labels[i]
	if not fs then
		fs = f.frame:CreateFontString(nil, "OVERLAY")
		fs:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 10, "OUTLINE")
		f.labels[i] = fs
	end
	return fs
end

-- Plain frames only, safe in combat. Rebuilds the cards from ns.AltPanelModel.
local function BuildAltsFlyout()
	local f = GetFlyout("alts")
	f.cards, f.labels = f.cards or {}, f.labels or {}
	local model = ns.AltPanelModel()
	local P = PANEL
	local nCard, nLabel, nAlt = 0, 0, 0
	local heights = { left = 0, right = 0 }
	local placed = {}
	for _, side in ipairs({ "left", "right" }) do
		local y = 0
		for _, sec in ipairs(model[side]) do
			nLabel = nLabel + 1
			placed[#placed + 1] = { kind = "label", side = side, y = y, fs = Label(f, nLabel), text = sec.label }
			y = y + P.labelH
			for _, cm in ipairs(sec.cards) do
				nCard = nCard + 1
				local h = P.pad * 2 + P.head + #cm.rows * (P.row + P.rowGap)
				placed[#placed + 1] = { kind = "card", side = side, y = y, card = f.cards[nCard] or NewCard(f, nCard), model = cm, h = h }
				y = y + h + P.cardGap
			end
		end
		heights[side] = y
	end
	-- Unknown strip: alts not seen yet, or on an unknown continent. Full width, below both columns,
	-- never under a continent.
	local colH = math.max(heights.left, heights.right)
	local unknown = model.unknown and model.unknown.cards or {}
	local stripH = 0
	if #unknown > 0 then
		local W = 2 * (P.gutter + P.cardW)
		local cols = math.min(#unknown, math.max(1, math.floor((W + P.cardGap) / (P.cardW + P.cardGap))))
		local y = colH
		nLabel = nLabel + 1
		placed[#placed + 1] = { kind = "label", side = "strip", y = y, fs = Label(f, nLabel), text = model.unknown.label }
		y = y + P.labelH
		local rowTop, rowMax, col = y, 0, 0
		for _, cm in ipairs(unknown) do
			if col == cols then col = 0; rowTop = rowTop + rowMax + P.cardGap; rowMax = 0 end
			nCard = nCard + 1
			local h = P.pad * 2 + P.head + #cm.rows * (P.row + P.rowGap)
			placed[#placed + 1] = { kind = "card", side = "strip", y = rowTop, h = h, model = cm, card = f.cards[nCard] or NewCard(f, nCard),
				x = -(cols * P.cardW + (cols - 1) * P.cardGap) / 2 + col * (P.cardW + P.cardGap) }
			rowMax = math.max(rowMax, h)
			col = col + 1
		end
		stripH = rowTop + rowMax + P.cardGap - colH
	end
	local top = (colH + stripH) / 2
	for _, p in ipairs(placed) do
		local x = p.side == "left" and -P.gutter or P.gutter
		local anchor = p.side == "left" and "TOPRIGHT" or "TOPLEFT"
		if p.side == "strip" then x, anchor = p.x, "TOPLEFT" end
		if p.kind == "label" then
			p.fs:ClearAllPoints()
			if p.side == "strip" then
				p.fs:SetPoint("BOTTOM", f.frame, "CENTER", 0, top - p.y - P.labelH + 2)
			else
				p.fs:SetPoint(p.side == "left" and "BOTTOMRIGHT" or "BOTTOMLEFT", f.frame, "CENTER", x, top - p.y - P.labelH + 2)
			end
			p.fs:SetText(string.upper(p.text))
			local lc = p.side == "strip" and DIM or BLUE_HOVER
			p.fs:SetTextColor(lc[1], lc[2], lc[3], 1)
			p.fs:Show()
		else
			local c = p.card
			c.model = p.model
			c.frame:ClearAllPoints()
			c.frame:SetPoint(anchor, f.frame, "CENTER", x, top - p.y)
			c.frame:SetSize(P.cardW, p.h)
			c.frame:Show()
			c.height = p.h
			c.head.title:SetText(p.model.town)
			c.head.count:SetText(tostring(p.model.count))
			ns.StyleAltCard(c)
			for j, r in ipairs(p.model.rows) do
				local row = c.rows[j] or NewRow(c, j)
				row.entry, row.online = r.entry, r.online
				row.name:SetText(r.entry.name)
				row.sr, row.sg, row.sb = nil, nil, nil
				if r.online then row.sr, row.sg, row.sb = ClassColor(r.class) end
				row:ClearAllPoints()
				row:SetPoint("TOPLEFT", c.frame, "TOPLEFT", P.pad, -(P.pad + P.head + P.rowGap + (j - 1) * (P.row + P.rowGap)))
				row:Show()
				ns.StyleAltRow(row)
				nAlt = nAlt + 1
			end
			for j = #p.model.rows + 1, #c.rows do c.rows[j].entry = nil; c.rows[j]:Hide() end
		end
	end
	for i = nCard + 1, #f.cards do f.cards[i].model = nil; f.cards[i].frame:Hide() end
	for i = nLabel + 1, #f.labels do f.labels[i]:Hide() end
	f.model = model
	f.n = nAlt
	f.entries = {} -- nothing orbits: the panel is not a ring, so no spiral
	return f
end

local function DropActive()
	local kind = activeFlyout
	if not kind then return end
	activeFlyout = nil
	FinishAnim()
	local f = flyouts[kind]
	if f then SetContainerShown(f.frame, false) end
end

local closePending = false

function ns.CloseFlyout()
	local kind = activeFlyout
	if not kind then return false end
	if ns.InCombat() then
		-- The flyout stays fully visible and unchanged; only the catcher goes, so it cannot
		-- swallow a world click. It closes on PLAYER_REGEN_ENABLED.
		if not closePending then ns.Print("the flyout closes after combat.") end
		closePending = true
		ns.rebuildPending = true
		catcher:Hide()
		return true
	end
	closePending = false
	DropActive()
	catcher:Hide()
	launcher:SetFrameStrata("MEDIUM")
	launcher:SetFrameLevel(40)
	ns.panelOpen = ns.expanded
	if ns.expanded then ShowRing(true) end
	return true
end

function ns.OpenFlyout(kind)
	if not launcher then return false end
	if ns.InCombat() then ns.Print("the flyouts are locked during combat."); return false end
	if activeFlyout == kind then ns.CloseFlyout(); return true end
	local f = (kind == "alts") and BuildAltsFlyout() or flyouts[kind]
	if not f or f.n == 0 then
		if kind == "alts" then ns.Print("no alts yet. Add them in the settings.") end
		return false
	end
	if activeFlyout then DropActive() end
	FinishAnim()
	ringFrame:Hide()
	activeFlyout = kind
	-- Above the catcher, with the anchor on top so it can still close the flyout.
	catcher:SetFrameStrata("HIGH")
	catcher:SetFrameLevel(1)
	f.frame:SetFrameStrata("HIGH")
	f.frame:SetFrameLevel(50)
	launcher:SetFrameStrata("HIGH")
	launcher:SetFrameLevel(60)
	catcher:Show()
	ns.panelOpen = true
	StartAnim(f.frame, f.entries, true)
	if kind == "alts" and ns.PingAlts then ns.PingAlts() end
	ns.RefreshWheel()
	return true
end

function ns.ToggleFlyout(kind)
	if activeFlyout == kind then return ns.CloseFlyout() end
	return ns.OpenFlyout(kind)
end

function ns.ActiveFlyout() return activeFlyout end

----------------------------------------------------------------
-- Refresh. Cheap and safe in combat: only touches regions and plain frames.
----------------------------------------------------------------
function ns.UpdateBadge()
	ns.badgeState = ns.BadgeState()
	ns.anchorRole = ns.AnchorRole()
	if launcher then SetRole(launcher, ns.anchorRole) end
end

-- Re-reads the conjure levels into the flyout badges. Regions only, safe in combat.
function ns.RefreshLevels()
	for _, f in pairs(flyouts) do
		for _, b in ipairs(f.buttons) do
			if b.levelItem and b.badgeAction then b.count:SetText(BadgeText(b, b.badgeAction)) end
		end
	end
end

-- An uncached item arrived: show its level on the buttons that were waiting for it.
ns.On("ITEM_DATA_LOAD_RESULT", function(_, itemID, success)
	if not ns.itemLoadRequested[itemID] then return end
	if success then ns.itemLoadRequested[itemID] = nil end
	ns.RefreshLevels()
end)

function ns.RefreshWheel()
	if not launcher then return end
	ns.UpdateBadge()
	for _, e in ipairs(ringEntries) do
		local b = e.btn
		local it = b.item
		if it then
			local role, count = ns.ItemState(it)
			SetRole(b, role)
			b.count:SetText(count and (count > 0 or it.reagent) and tostring(count) or "")
			if not b.isSecure or it.ad then SetPulse(b, it.id == "ad" and role == "warning") end
		end
	end
	if flyouts.alts then BuildAltsFlyout() end
end

----------------------------------------------------------------
-- The items on the ring
----------------------------------------------------------------
-- Turns the class module's sections into ring items, then appends the class neutral Alts and Ad.
function ns.RingItems(sections)
	local items = {}
	for _, sec in ipairs(sections or {}) do
		if sec.style == "flyout" then
			items[#items + 1] = { id = sec.key, flyout = sec.key, label = sec.short or sec.label, name = sec.label,
				reagent = sec.reagent, actions = sec.actions, icon = sec.actions[1].icon, noBadge = sec.noBadge }
		else
			for _, a in ipairs(sec.actions) do
				items[#items + 1] = { id = a.role or sec.key, secure = true, action = a, name = a.name,
					reagent = sec.reagent, icon = a.icon }
			end
		end
	end
	items[#items + 1] = { id = "alts", flyout = "alts", label = "Alts", name = "Alts", icon = ALT_ICON }
	items[#items + 1] = { id = "ad", secure = true, ad = true, label = "Ad", name = "Trade advert", icon = AD_ICON }
	return items
end

function ns.RingButton(id)
	for _, e in ipairs(ringEntries) do
		if e.btn.item and e.btn.item.id == id then return e.btn end
	end
end

local function NewRingButton(secure, i)
	local parent = ringFrame
	local b
	if secure then
		b = MakeButton(parent, "GigaMageAction" .. i, true)
	else
		b = MakeButton(parent, "GigaMageRing" .. i, false)
		b:SetScript("OnClick", function(self)
			local it = self.item
			if not it then return end
			if it.flyout then ns.ToggleFlyout(it.flyout)
			elseif it.id == "ad" then ns.PickupAdMacro() end
		end)
	end
	return b
end

-- Lays out the ring from the class module. Runs out of combat only; in combat it waits.
-- Returns the items placed, for tests.
function ns.BuildRing()
	if not launcher then return end
	if ns.InCombat() then ns.rebuildPending = true; return end
	ns.rebuildPending = false
	FinishAnim()
	ns.SettleContainers()
	local mod = ns.ClassModule()
	local sections = mod and mod.Actions and mod.Actions() or {}
	local items = ns.RingItems(sections)
	ns.ringItems = items
	local pos = ns.RingPositions(#items)
	local si, pi = 0, 0
	ringEntries = {}
	for i, it in ipairs(items) do
		local b
		if it.secure then
			si = si + 1
			b = secureRing[si]
			if not b then b = NewRingButton(true, si); secureRing[si] = b end
			if it.ad then
				b:SetAttribute("spell", nil)
				b:SetAttribute("item", nil)
				b.icon:SetTexture(it.icon)
				b.tip = GroupTooltip
				ns.ApplyAdButton(b)
			else
				ApplySecure(b, it.action)
			end
		else
			pi = pi + 1
			b = plainRing[pi]
			if not b then b = NewRingButton(false, pi); plainRing[pi] = b end
			b.icon:SetTexture(it.icon)
			b.tip = GroupTooltip
		end
		b.item = it
		b.label:SetText(it.label or "")
		b:ClearAllPoints()
		b:SetPoint("CENTER", launcher, "CENTER", pos[i].x, pos[i].y)
		b:SetScale(1)
		b:SetAlpha(1)
		b:Show()
		ringEntries[i] = { btn = b, x = pos[i].x, y = pos[i].y, angle = pos[i].angle, radius = pos[i].radius }
	end
	for j = si + 1, #secureRing do ClearSecure(secureRing[j]) end
	for j = pi + 1, #plainRing do plainRing[j].item = nil; plainRing[j]:Hide() end

	-- Flyouts: one per flyout item. A flyout whose group vanished is closed and emptied.
	local live = {}
	for _, it in ipairs(items) do
		if it.flyout and it.flyout ~= "alts" then
			live[it.flyout] = true
			BuildSecureFlyout(it.flyout, it.actions)
		end
	end
	for kind, f in pairs(flyouts) do
		if kind ~= "alts" and not live[kind] then
			if activeFlyout == kind then ns.CloseFlyout() end
			for j = 1, #f.buttons do ClearSecure(f.buttons[j]) end
			f.entries, f.n = {}, 0
		end
	end

	if activeFlyout or not ns.expanded then ringFrame:Hide() else ringFrame:Show() end
	ns.RefreshWheel()
	return items
end

----------------------------------------------------------------
-- Anchor: position, lock, drag, click
----------------------------------------------------------------
local function SavePos()
	local point, _, rel, x, y = launcher:GetPoint()
	ns.profile.pos = { point = point, rel = rel, x = x, y = y }
end

local function RestorePos()
	launcher:ClearAllPoints()
	local p = ns.profile.pos
	if p and p.point then
		launcher:SetPoint(p.point, UIParent, p.rel or p.point, p.x or 0, p.y or 0)
	else
		launcher:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -210, -190)
	end
end

local function MarkDragged()
	justDragged = true
	if C_Timer and C_Timer.After then
		C_Timer.After(HOLD, function() justDragged = false end)
	else
		justDragged = false
	end
end
function ns.JustDragged() return justDragged end

function ns.ToggleLock()
	ns.profile.locked = not ns.profile.locked
	ns.Print(ns.profile.locked and "position locked." or "position unlocked.")
	if ns.RefreshOptions then ns.RefreshOptions() end
end

local function BuildFrames()
	ringFrame = CreateFrame("Frame", "GigaMageRing", UIParent)
	ringFrame:SetSize(1, 1)
	ringFrame:SetFrameStrata("MEDIUM")
	ringFrame:SetFrameLevel(30)
	animFrame = CreateFrame("Frame", "GigaMageAnimator", UIParent)

	launcher = MakeButton(UIParent, "GigaMageLauncher", false)
	launcher:SetFrameStrata("MEDIUM")
	launcher:SetFrameLevel(40)
	launcher:SetClampedToScreen(true)
	launcher:SetMovable(true)
	launcher:RegisterForDrag("LeftButton")
	launcher:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	local mod = ns.ClassModule()
	launcher.icon:SetTexture(mod and mod.art or "Interface\\Icons\\INV_Misc_QuestionMark")
	-- Our own class art is a full painting, not a Blizzard icon with a built in frame, so show all of it.
	if mod and mod.art then launcher.icon:SetTexCoord(0, 1, 0, 1) end
	launcher.tip = LauncherTooltip
	ringFrame:SetPoint("CENTER", launcher, "CENTER", 0, 0)
	ringFrame:Hide()
	BuildDisc()

	-- A soft arcane glow behind the icon, a little larger than it, so the portal art floats on it.
	launcher.backing = launcher:CreateTexture(nil, "BACKGROUND", nil, 1)
	launcher.backing:SetTexture(GLOW_TEXTURE)
	launcher.backing:SetBlendMode("BLEND")
	launcher.backing:SetPoint("CENTER", launcher, "CENTER", 0, 0)
	launcher.backing:SetSize(GLOW_SIZE, GLOW_SIZE)

	launcher:SetScript("OnDragStart", function(self)
		if IsShiftKeyDown and IsShiftKeyDown() then return end
		-- Locked or in combat: nothing moves, but the click that ends the drag is still swallowed.
		if ns.profile.locked or ns.InCombat() then MarkDragged(); return end
		dragging = true
		self:StartMoving()
	end)
	launcher:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		if dragging then
			dragging = false
			SavePos()
		end
		MarkDragged()
	end)
	launcher:SetScript("OnClick", function(_, which)
		if justDragged then return end
		if which == "RightButton" then ns.OpenOptions(); return end
		if IsShiftKeyDown and IsShiftKeyDown() then ns.ToggleLock(); return end
		ns.ToggleRing()
	end)
	RestorePos()

	-- Behind the flyouts, in front of the world: any click on it closes the flyout.
	catcher = CreateFrame("Button", "GigaMageCatcher", UIParent)
	catcher:SetAllPoints(UIParent)
	catcher:EnableMouse(true)
	catcher:RegisterForClicks("AnyUp")
	catcher:SetScript("OnClick", function() ns.CloseFlyout() end)
	catcher:Hide()
end

function ns.InitUI()
	if not ns.ClassModule() then return end -- no module for this class: no launcher, alts still answer
	BuildFrames()
	if ns.profile.hidden then launcher:Hide() end
	ns.UpdateLauncherVisibility = function()
		if ns.profile.hidden then
			if ns.InCombat() then
				-- Secure buttons are anchored to the launcher: hide it after combat.
				visibilityPending = true
				ns.rebuildPending = true
				return
			end
			-- Out of combat: close any flyout and the catcher first, then hide.
			ns.CloseFlyout()
			catcher:Hide()
			launcher:SetAlpha(1)
			launcher:Hide()
		else
			launcher:SetAlpha(1)
			launcher:Show()
		end
		visibilityPending = false
	end
end

-- Combat starts: the full screen catcher must never swallow the first world click, and an open
-- flyout fades (alpha only) and is closed properly once combat ends.
local function RemoveEsc()
	if not UISpecialFrames then return end
	for _, name in ipairs(escNames) do
		for i = #UISpecialFrames, 1, -1 do
			if UISpecialFrames[i] == name then table.remove(UISpecialFrames, i) end
		end
	end
end

ns.On("PLAYER_REGEN_DISABLED", function()
	if not launcher then return end
	catcher:Hide()
	RemoveEsc()
	if activeFlyout then ns.CloseFlyout() end -- stays visible, closes after combat
end)

ns.On("PLAYER_REGEN_ENABLED", function()
	if not launcher then return end
	if closePending then ns.CloseFlyout() end
	ns.SettleContainers()
	if UISpecialFrames then
		RemoveEsc()
		for _, name in ipairs(escNames) do table.insert(UISpecialFrames, name) end
	end
	if visibilityPending and ns.UpdateLauncherVisibility then ns.UpdateLauncherVisibility() end
end)

-- The alt panel's widgets (cards, labels, model), for the settings and the tests.
function ns.AltPanel() return flyouts.alts end
