----------------------------------------------------------------
-- Settings panel (a canvas category) and the Addon Compartment entry.
-- Four switches on the main view; the alt list, ad lines and channel, interval and minimums sit
-- under a collapsed Advanced toggle. Typing is only for names, numbers and ad lines.
----------------------------------------------------------------
local _, ns = ...

local panel, category
local controls = {}
local altRows = {}      -- pooled rows of the alt list: one per alt plus the Add alt row
local AD_LINE_ROWS = 5

----------------------------------------------------------------
-- Layout. Every position comes from this helper: groups are boxes in two columns, a group hands
-- out rows top to bottom, and each widget gets a fixed rectangle (x, y down from the parent's top
-- left, width, height). Labels have a fixed width, one line and no wrapping, so a long string is
-- cut with "..." instead of running into its neighbour.
----------------------------------------------------------------
local L = { pad = 16, top = 44, colW = 290, gap = 12, inner = 10, titleH = 24, row = 26,
	labelW = 112, editH = 20, check = 24, adRow = 24, altStep = 26, altViewRows = 7, scrollW = 10 }
local PANEL_BG, PANEL_EDGE = { 0.05, 0.09, 0.16, 1.00 }, { 0.62, 0.83, 1.00, 0.5 }
local GROUP_BG, GROUP_EDGE = { 0.08, 0.13, 0.22, 0.85 }, { 0.62, 0.83, 1.00, 0.28 }
local EDIT_BG, EDIT_EDGE = { 0.02, 0.05, 0.10, 0.95 }, { 0.62, 0.83, 1.00, 0.45 }
local TEXT = { 0.92, 0.96, 1.00 }

local placed = {}       -- { frame, space } for every widget the layout placed
local groups = {}       -- title -> group { x, y, w, h, frame }
local advanced = { open = false, widgets = {} }
local altView           -- { scroll, child, bar, w, h }
local altPos = 0

local curGroup        -- the group being built: its labels and controls are parented to its frame
local function Owner(parent)
	if parent == panel and curGroup then return curGroup.frame end
	return parent
end

local function ColX(col) return L.pad + (col - 1) * (L.colW + L.gap) end

local function Place(f, x, y, w, h, space)
	f:SetPoint("TOPLEFT", f.placeParent or panel, "TOPLEFT", x, -y)
	f:SetSize(w, h)
	placed[#placed + 1] = { frame = f, space = space or "panel" }
	return f
end

-- Solid fill plus a one pixel border, all drawn as textures so no atlas or template art has to
-- exist on the client.
local function Skin(f, bg, edge)
	local fill = f:CreateTexture(nil, "BACKGROUND")
	fill:SetAllPoints(f)
	fill:SetColorTexture(bg[1], bg[2], bg[3], bg[4])
	f.bg = fill
	f.edges = {}
	local function line(p1, p2, w, h)
		local t = f:CreateTexture(nil, "BORDER")
		t:SetPoint(p1, f, p1, 0, 0)
		t:SetPoint(p2, f, p2, 0, 0)
		if w then t:SetWidth(w) end
		if h then t:SetHeight(h) end
		t:SetColorTexture(edge[1], edge[2], edge[3], edge[4])
		f.edges[#f.edges + 1] = t
	end
	line("TOPLEFT", "TOPRIGHT", nil, 1)
	line("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
	line("TOPLEFT", "BOTTOMLEFT", 1, nil)
	line("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
end

local function MakeLabel(parent, text, x, y, w, template, space)
	local fs = Owner(parent):CreateFontString(nil, "ARTWORK", template or "GameFontHighlight")
	fs.placeParent = parent
	fs:SetJustifyH("LEFT")
	fs:SetWordWrap(false)
	fs:SetMaxLines(1)
	fs:SetText(text)
	Place(fs, x, y, w, 16, space)
	return fs
end

-- A group is a box with a title; Row hands out the next row's top edge.
local function NewGroup(col, y, title)
	local g = { x = ColX(col), y = y, w = L.colW, cur = y + L.titleH, title = title }
	g.ix, g.iw = g.x + L.inner, L.colW - 2 * L.inner
	curGroup = nil
	g.frame = CreateFrame("Frame", nil, panel)
	g.frame:SetPoint("TOPLEFT", panel, "TOPLEFT", g.x, -g.y)
	curGroup = g
	Skin(g.frame, GROUP_BG, GROUP_EDGE)
	MakeLabel(panel, title, g.ix, y + 5, g.iw, "GameFontNormal")
	function g:Row(h) local ry = self.cur; self.cur = self.cur + (h or L.row); return ry end
	function g:Close()
		self.h = self.cur - self.y + L.inner - 4
		self.frame:SetSize(self.w, self.h)
		groups[title] = self
		curGroup = nil
		return self.y + self.h
	end
	return g
end

-- The edit box gets a font object of our own choosing. A box without one draws no text at all.
local function ApplyFont(eb)
	local fo = _G.ChatFontNormal or _G.GameFontHighlight or _G.GameFontHighlightSmall
	if fo then eb:SetFontObject(fo) else eb:SetFont(_G.STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 12, "") end
	eb:SetTextColor(TEXT[1], TEXT[2], TEXT[3], 1)
end

local function MakeCheck(parent, text, x, y, w, get, set, space)
	local cb = CreateFrame("CheckButton", nil, Owner(parent), "UICheckButtonTemplate")
	cb.placeParent = parent
	Place(cb, x, y, L.check, L.check, space)
	cb.label = MakeLabel(parent, text, x + L.check + 4, y + 4, w - L.check - 4, "GameFontHighlight", space)
	cb:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
	cb.Refresh = function(self) self:SetChecked(get() and true or false) end
	controls[#controls + 1] = cb
	return cb
end

-- commit(text) runs when focus is lost; Escape reverts.
-- No InputBoxTemplate: the box gets its own font and its own border, so it cannot come up blank or bare.
local function MakeEdit(parent, x, y, width, get, commit, space)
	local eb = CreateFrame("EditBox", nil, Owner(parent))
	eb.placeParent = parent
	Place(eb, x, y, width, L.editH, space)
	Skin(eb, EDIT_BG, EDIT_EDGE)
	ApplyFont(eb)
	eb:SetTextInsets(5, 5, 0, 0)
	eb:SetAutoFocus(false)
	eb:SetMaxLetters(250)
	eb:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	eb:SetScript("OnEscapePressed", function(self)
		self.reverting = true
		self:SetText(get())
		self:ClearFocus()
	end)
	eb:SetScript("OnEditFocusLost", function(self)
		if self.reverting then self.reverting = nil; return end
		commit(self:GetText())
	end)
	eb.Refresh = function(self)
		self:SetText(get())
		self:SetCursorPosition(0)
	end
	eb:SetScript("OnShow", function(self) if ns.profile then self:Refresh() end end)
	controls[#controls + 1] = eb
	return eb
end

local function MakeButton(parent, text, x, y, width, onClick, space)
	local b = CreateFrame("Button", nil, Owner(parent), "UIPanelButtonTemplate")
	b.placeParent = parent
	Place(b, x, y, width, 22, space)
	b:SetText(text)
	b:SetScript("OnClick", onClick)
	return b
end

local function P() return ns.profile end

----------------------------------------------------------------
-- Alt list editing
----------------------------------------------------------------
function ns.SetAltName(index, text)
	local alts = ns.AltList()
	text = ns.Trim(text)
	if index > #alts then
		if text ~= "" then ns.AddAlt(text, false) end
	elseif text == "" then
		ns.RemoveAlt(index)
	else
		for i, a in ipairs(alts) do
			if i ~= index and ns.NamesMatch(a.name, text) then return end
		end
		alts[index].name = text
	end
	ns.RefreshOptions()
	if ns.RefreshWheel then ns.RefreshWheel() end
	if ns.Rebuild then ns.RequestRebuild() end
end

----------------------------------------------------------------
-- Alt list scrolling: the rows live in a scroll child; the list scrolls when the rows would run
-- past the group's fixed height.
----------------------------------------------------------------
local function AltContentHeight()
	return (#ns.AltList() + 1) * L.altStep
end

local function AltMaxScroll()
	if not altView then return 0 end
	return math.max(0, AltContentHeight() - altView.h)
end

function ns.SetAltScroll(pos)
	if not altView then return end
	altPos = math.min(math.max(pos or 0, 0), AltMaxScroll())
	altView.scroll:SetVerticalScroll(altPos)
	if altView.bar then altView.bar.setting = true; altView.bar:SetValue(altPos); altView.bar.setting = nil end
end

local function UpdateAltScroll()
	if not altView then return end
	altView.child:SetSize(altView.w, math.max(AltContentHeight(), altView.h))
	local max = AltMaxScroll()
	if altView.bar then
		altView.bar:SetMinMaxValues(0, max)
		altView.bar:SetShown(max > 0)
	end
	ns.SetAltScroll(altPos)
end

function ns.AltScrollState()
	return { rows = #ns.AltList() + 1, viewRows = L.altViewRows, max = AltMaxScroll(), pos = altPos,
		scrolls = AltMaxScroll() > 0 }
end

----------------------------------------------------------------
-- Advanced: everything that is not one of the four switches, collapsed by default. The three
-- boxes (Trade ad, Minimums, Alts) are hidden as a whole; their children go with them.
----------------------------------------------------------------
local advGroups = {}

local function ApplyAdvanced()
	for _, g in ipairs(advGroups) do g.frame:SetShown(advanced.open) end
	if advanced.toggle then advanced.toggle.caption:SetText(advanced.open and "Advanced -" or "Advanced +") end
end

function ns.ToggleAdvanced(open)
	if open == nil then open = not advanced.open end
	advanced.open = open and true or false
	ApplyAdvanced()
end

function ns.AdvancedOpen() return advanced.open end

----------------------------------------------------------------
-- Panel. The main view is four switches and an Advanced toggle; nothing needs setting up.
----------------------------------------------------------------
local function BuildPanel()
	panel = CreateFrame("Frame")
	panel.name = "GigaMage"
	Skin(panel, PANEL_BG, PANEL_EDGE)

	MakeLabel(panel, "GigaMage", L.pad, 14, 120, "GameFontNormalLarge")
	local getMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
	local ok, version = pcall(getMeta, ns.name, "Version")
	if ok and version then MakeLabel(panel, "v" .. version, L.pad + 128, 19, 60, "GameFontDisableSmall") end

	-- The four switches.
	curGroup = nil
	local y = L.top
	local function Switch(text, get, set)
		local c = MakeCheck(panel, text, L.pad, y, L.colW, get, set)
		y = y + L.row
		return c
	end
	Switch("Show launcher", function() return not P().hidden end,
		function(v) P().hidden = not v; if ns.UpdateLauncherVisibility then ns.UpdateLauncherVisibility() end end)
	Switch("Lock position", function() return P().locked end, function(v) P().locked = v end)
	Switch("Accept invites from my alts", function() return P().autoAccept end, function(v) P().autoAccept = v end)
	Switch("Trade ad on", function() return P().adEnabled end, function(v) ns.SetAdEnabled(v) end)

	local toggle = CreateFrame("Button", nil, panel)
	toggle.placeParent = panel
	Place(toggle, L.pad, y + 4, 100, 20)
	toggle.caption = toggle:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	toggle.caption:SetPoint("LEFT", toggle, "LEFT", 0, 0)
	toggle.caption:SetText("Advanced +")
	toggle:SetScript("OnClick", function() ns.ToggleAdvanced() end)
	advanced.toggle = toggle
	local ay = y + 4 + 20 + 8

	-- Advanced, left column: Trade ad, Minimums
	local g = NewGroup(1, ay, "Trade ad")
	local row = g:Row()
	MakeLabel(panel, "Channel", g.ix, row + 3, L.labelW, "GameFontHighlight")
	MakeEdit(panel, g.ix + L.labelW + 4, row, 90, function() return tostring(P().adChannel) end, function(text)
		ns.SetAdChannel(text)
		ns.RefreshOptions()
	end)
	row = g:Row()
	MakeLabel(panel, "Every (sec)", g.ix, row + 3, L.labelW, "GameFontHighlight")
	MakeEdit(panel, g.ix + L.labelW + 4, row, 54, function() return tostring(P().adInterval) end, function(text)
		ns.SetAdInterval(text)
		ns.RefreshOptions()
	end)
	g:Row(4)
	for i = 1, AD_LINE_ROWS do
		MakeEdit(panel, g.ix, g:Row(L.adRow), g.iw,
			function() return (P().adLines or {})[i] or "" end,
			function(text)
				local lines = {}
				for j = 1, math.max(AD_LINE_ROWS, #(P().adLines or {})) do
					lines[j] = (j == i) and text or ((P().adLines or {})[j] or "")
				end
				ns.SetAdLines(lines)
				ns.RefreshOptions()
			end)
	end
	advGroups[#advGroups + 1] = g
	local bottom = g:Close()

	g = NewGroup(1, bottom + 10, "Minimums")
	local fields = {
		{ "Teleport runes", "minTeleport" },
		{ "Portal runes", "minPortals" },
		{ "Light Feathers", "minFeathers" },
	}
	for _, f in ipairs(fields) do
		local fy = g:Row()
		MakeLabel(panel, f[1], g.ix, fy + 3, L.labelW, "GameFontHighlight")
		MakeEdit(panel, g.ix + L.labelW + 4, fy, 54, function() return tostring(P()[f[2]]) end, function(text)
			local n = tonumber(text)
			if n and n >= 0 then P()[f[2]] = math.floor(n) end
			ns.RefreshOptions()
			if ns.UpdateBadge then ns.UpdateBadge() end
		end)
	end
	advGroups[#advGroups + 1] = g
	local minBottom = g:Close()

	g = NewGroup(1, minBottom + 10, "Liminal Passage")
	MakeCheck(panel, "Menu entry and whisper", g.ix, g:Row(), g.iw,
		function() return ns.LiminalEnabled() end,
		function(v) P().liminalEnabled = v; ns.SyncLiminal() end)
	MakeEdit(panel, g.ix, g:Row(L.adRow), g.iw, function() return ns.LiminalText() end, function(text)
		ns.SetLiminalText(text)
		ns.RefreshOptions()
	end)
	advGroups[#advGroups + 1] = g
	g:Close()

	-- Right column: the alt list (main, then one row per alt plus an Add alt row, scrolling)
	g = NewGroup(2, ay, "Alts")
	local y0 = g:Row()
	MakeLabel(panel, "Main", g.ix, y0 + 3, 40, "GameFontHighlight")
	MakeEdit(panel, g.ix + 44, y0, g.iw - 44, function() return ns.db.main or "" end, function(text)
		text = ns.Trim(text)
		if text ~= "" then ns.db.main = text end
		ns.RefreshOptions()
	end)
	g:Row(4)
	local viewH = L.altViewRows * L.altStep
	local viewW = g.iw - L.scrollW - 4
	local sf = CreateFrame("ScrollFrame", nil, Owner(panel))
	sf.placeParent = panel
	Place(sf, g.ix, g:Row(viewH), viewW, viewH)
	local child = CreateFrame("Frame", nil, sf)
	child:SetSize(viewW, viewH)
	sf:SetScrollChild(child)
	local bar = CreateFrame("Slider", nil, Owner(panel))
	bar.placeParent = panel
	Place(bar, g.ix + g.iw - L.scrollW, y0 + L.row + 4, L.scrollW, viewH)
	bar:SetOrientation("VERTICAL")
	bar:SetMinMaxValues(0, 0)
	bar:SetValueStep(1)
	local thumb = bar:CreateTexture(nil, "OVERLAY")
	thumb:SetColorTexture(PANEL_EDGE[1], PANEL_EDGE[2], PANEL_EDGE[3], 0.8)
	thumb:SetSize(L.scrollW, 24)
	bar:SetThumbTexture(thumb)
	bar:SetScript("OnValueChanged", function(self, v)
		if not self.setting then ns.SetAltScroll(v) end
	end)
	bar:Hide()
	altView = { scroll = sf, child = child, bar = bar, w = viewW, h = viewH }
	sf:EnableMouseWheel(true)
	sf:SetScript("OnMouseWheel", function(_, delta) ns.SetAltScroll(altPos - delta * L.altStep) end)
	controls[#controls + 1] = { Refresh = function() ns.RefreshAltRows() end }
	local altBottom = g:Close()

	advGroups[#advGroups + 1] = g
	ApplyAdvanced()

	panel:SetScript("OnShow", function() ns.RefreshOptions() end)
	-- The Settings canvas calls these on the panel; refresh on every one so a value loaded after the
	-- panel was built still reaches the boxes.
	panel.OnCommit, panel.OnDefault = function() end, function() end
	panel.OnRefresh = function() ns.RefreshOptions() end

	category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
	Settings.RegisterAddOnCategory(category)
end


-- One row per alt plus an Add alt row; rows are made as the list grows and hidden as it shrinks.
local function NewAltRow(i)
	local child = altView.child
	local y = (i - 1) * L.altStep
	local row = {}
	row.edit = MakeEdit(child, 0, y, 124, function()
		local a = ns.AltList()[i]
		return a and a.name or ""
	end, function(text) ns.SetAltName(i, text) end, "alts")
	row.same = MakeCheck(child, "same acct", 130, y - 2, 86,
		function() local a = ns.AltList()[i]; return a and a.same end,
		function(v) local a = ns.AltList()[i]; if a then a.same = v; ns.RefreshWheel() end end, "alts")
	row.remove = MakeButton(child, "x", altView.w - 22, y - 1, 22, function()
		ns.RemoveAlt(i)
		ns.RefreshOptions()
		if ns.RefreshWheel then ns.RefreshWheel() end
		if ns.Rebuild then ns.RequestRebuild() end
	end, "alts")
	row.addLabel = MakeLabel(child, "Add alt", 130, y + 3, 80, "GameFontDisableSmall", "alts")
	altRows[i] = row
	return row
end

function ns.RefreshAltRows()
	if not panel or not altView then return end
	local n = #ns.AltList()
	for i = 1, n + 1 do
		local row = altRows[i] or NewAltRow(i)
		local adding = i > n
		row.edit:Show()
		row.edit:Refresh()
		if adding then
			row.same:Hide(); row.same.label:Hide(); row.remove:Hide(); row.addLabel:Show()
		else
			row.same:Show(); row.same.label:Show(); row.remove:Show(); row.addLabel:Hide()
			row.same:Refresh()
		end
	end
	for i = n + 2, #altRows do
		local row = altRows[i]
		row.edit:Hide(); row.same:Hide(); row.same.label:Hide(); row.remove:Hide(); row.addLabel:Hide()
	end
	UpdateAltScroll()
end

function ns.RefreshOptions()
	if not panel or not ns.profile then return end
	for _, c in ipairs(controls) do c:Refresh() end
end

function ns.OpenOptions()
	if category then Settings.OpenToCategory(category:GetID()) end
end

function ns.InitOptions()
	BuildPanel()
	ns.RefreshOptions()
	-- Data can land after login (the ad lines are seeded in InitAd, the alt seed runs once more on
	-- upgrade), so refresh once more on the next frame as well.
	if C_Timer and C_Timer.After then C_Timer.After(0, function() ns.RefreshOptions() end) end
end

-- For the fixtures: the panel, and every rectangle the layout placed.
function ns.OptionsPanel() return panel end
function ns.OptionsLayout() return { panel = panel, placed = placed, groups = groups, controls = controls } end

----------------------------------------------------------------
-- Addon compartment: a click opens or closes the same ring as the launcher.
----------------------------------------------------------------
function GigaMage_OnAddonCompartmentClick(_, mouseButton)
	if not ns.profile then return end
	if mouseButton == "RightButton" or not ns.ToggleRing() then ns.OpenOptions() end
end

function GigaMage_OnAddonCompartmentEnter(_, owner)
	if ns.profile and ns.LauncherTooltip then ns.LauncherTooltip(owner) end
end

function GigaMage_OnAddonCompartmentLeave()
	GameTooltip:Hide()
end

-- How many alt rows are showing (alts plus the Add alt row).
function ns.AltRowsShown()
	local n = 0
	for _, r in ipairs(altRows) do if r.edit:IsShown() then n = n + 1 end end
	return n
end
