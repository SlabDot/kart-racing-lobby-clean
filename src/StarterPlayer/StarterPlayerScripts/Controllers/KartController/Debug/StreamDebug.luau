--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: StreamDebug
--[[@description:
	Toggled by workspace.Kart_StreamDebug. Answers "what did the server actually send me, and what am I
	paying for it" -- the question no existing readout covers, because everything else measures karts we
	are MEANT to have. A kart is PersistentPerPlayer, so anything resident from a layer we do not
	perceive was replicated to us unpinned, and LayerVisibilityController then draws it invisible: it
	costs parts, memory and (before the bind gate) a whole view, while showing nothing. Outlines the
	strangers so "99 foreign karts" is a thing you can look at rather than a number.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local RemoteKartView = Import("RemoteKartView")
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)

local StreamDebug = {}

local ATTR = "Kart_StreamDebug"
local REFRESH = 0.25
-- Roblox degrades sharply past ~31 live Highlights, and the whole point of this overlay is that the
-- foreign set can be in the hundreds -- outlining all of them would be its own performance bug.
local MAX_OUTLINE = 24
-- Walking every descendant of ~100 karts four times a second is heavier than what it measures, so the
-- part/emitter cost is one kart profiled and multiplied. Reported as an estimate, because it is one.
local PROFILE_EVERY = 2

local gui: ScreenGui? = nil
local body: TextLabel? = nil
local title: TextLabel? = nil
local outlines: Folder? = nil
local isBound: ((Model) -> boolean)? = nil

local accum = 0
local frameMs = 0
local profileAt = 0
local profParts, profEmitters = 0, 0

local function build()
	if gui then return end
	local pg = Players.LocalPlayer:FindFirstChild("PlayerGui")
	if not pg then return end

	local g = Instance.new("ScreenGui")
	g.Name = "KartStreamDebug"
	g.ResetOnSpawn = false
	g.IgnoreGuiInset = true
	g.DisplayOrder = 500
	g.Enabled = false

	local frame = Instance.new("Frame")
	frame.Size = UDim2.fromOffset(430, 300)
	-- Left edge: ClockDebug owns the right, and the two are read together while tuning.
	frame.Position = UDim2.fromOffset(12, 12)
	frame.BackgroundColor3 = Color3.fromRGB(10, 10, 14)
	frame.BackgroundTransparency = 0.25
	frame.BorderSizePixel = 0
	frame.Parent = g
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = frame
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingLeft = UDim.new(0, 8)
	pad.PaddingRight = UDim.new(0, 8)
	pad.Parent = frame
	local list = Instance.new("UIListLayout")
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Padding = UDim.new(0, 2)
	list.Parent = frame

	local t = Instance.new("TextLabel")
	t.Name = "Title"
	t.LayoutOrder = 1
	t.Size = UDim2.new(1, 0, 0, 16)
	t.BackgroundTransparency = 1
	t.Font = Enum.Font.Code
	t.TextSize = 13
	t.TextXAlignment = Enum.TextXAlignment.Left
	t.TextColor3 = Color3.fromRGB(255, 220, 120)
	t.Text = "kart streaming"
	t.Parent = frame

	local b = Instance.new("TextLabel")
	b.Name = "Body"
	b.LayoutOrder = 2
	b.Size = UDim2.new(1, 0, 1, -20)
	b.BackgroundTransparency = 1
	b.Font = Enum.Font.Code
	b.TextSize = 12
	b.TextXAlignment = Enum.TextXAlignment.Left
	b.TextYAlignment = Enum.TextYAlignment.Top
	b.TextColor3 = Color3.fromRGB(225, 235, 245)
	b.Text = ""
	b.Parent = frame

	local f = Instance.new("Folder")
	f.Name = "Outlines"
	f.Parent = g

	g.Parent = pg
	gui, title, body, outlines = g, t, b, f
end

local function perceivedLayer(): string
	local lp = Players.LocalPlayer
	local own = MatchLayer.kartLayer(lp)
	return if own ~= "" then own else MatchLayer.viewLayer(lp)
end

-- The Highlight lives in the overlay's own folder, NOT inside the kart: LayerVisibilityController
-- walks a hidden kart's descendants and disables every Highlight it finds, so an outline parented
-- into the model would be switched off by the very state we are trying to make visible.
local function outline(kart: Model, i: number)
	local f = outlines
	if not f then return end
	local name = "hl" .. tostring(i)
	local hl = f:FindFirstChild(name) :: Highlight?
	if not hl then
		hl = Instance.new("Highlight")
		;(hl :: Highlight).Name = name
		;(hl :: Highlight).FillTransparency = 0.7
		;(hl :: Highlight).FillColor = Color3.fromRGB(255, 70, 70)
		;(hl :: Highlight).OutlineColor = Color3.fromRGB(255, 160, 160)
		;(hl :: Highlight).DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		;(hl :: Highlight).Parent = f
	end
	;(hl :: Highlight).Adornee = kart
	;(hl :: Highlight).Enabled = true
end

local function clearOutlinesFrom(i: number)
	local f = outlines
	if not f then return end
	for _, c in f:GetChildren() do
		local n = tonumber(string.sub(c.Name, 3))
		if c:IsA("Highlight") and n and n >= i then
			c.Enabled = false
			c.Adornee = nil
		end
	end
end

local function profile(kart: Model)
	profParts, profEmitters = 0, 0
	for _, d in kart:GetDescendants() do
		if d:IsA("BasePart") then
			profParts += 1
		elseif d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") then
			profEmitters += 1
		end
	end
end

local function refresh()
	local g, b, t = gui, body, title
	if not (g and b and t) then return end
	local lp = Players.LocalPlayer
	local view = perceivedLayer()
	local cam = workspace.CurrentCamera

	local mine, foreign, foreignBound, boundTotal = 0, 0, 0, 0
	local byLayer: { [string]: number } = {}
	local strangers: { { kart: Model, dist: number } } = {}
	local sample: Model? = nil

	for _, kart in MatchScene.eachKart() do
		local layer = MatchLayer.kartLayer(kart)
		local bound = isBound ~= nil and isBound(kart)
		if bound then
			boundTotal += 1
		end
		local own = kart:GetAttribute("OwnerUserId") == lp.UserId
		if own or layer == view or not (MatchLayer.isMatch(layer) or MatchLayer.isMatch(view)) then
			mine += 1
		else
			foreign += 1
			byLayer[layer] = (byLayer[layer] or 0) + 1
			sample = sample or kart
			if bound then
				foreignBound += 1
			end
			local bodyPart = MatchScene.bodyOf(kart)
			if bodyPart and cam then
				table.insert(strangers, { kart = kart, dist = (bodyPart.Position - cam.CFrame.Position).Magnitude })
			end
		end
	end

	if sample and os.clock() - profileAt > PROFILE_EVERY then
		profileAt = os.clock()
		profile(sample)
	end

	local riders = 0
	local matches = workspace:FindFirstChild("Matches")
	if matches then
		for _, scene in matches:GetChildren() do
			local r = scene:FindFirstChild("Riders")
			if r then
				riders += #r:GetChildren()
			end
		end
	end

	local streams = 0
	for _ in RemoteKartView.clockStats() do
		streams += 1
	end

	-- Nearest first: with a big foreign set the ones worth looking at are the ones on top of you.
	table.sort(strangers, function(x, y) return x.dist < y.dist end)
	local n = 0
	for i, s in strangers do
		if i > MAX_OUTLINE then break end
		n = i
		outline(s.kart, i)
	end
	clearOutlinesFrom(n + 1)

	t.Text = string.format("perceived %q   zone %s   %.1f ms (%.0f fps)",
		view, tostring(lp:GetAttribute("Zone")), frameMs, if frameMs > 0 then 1000 / frameMs else 0)

	local lines = {
		string.format("karts resident   %4d   (perceived %d, FOREIGN %d)", mine + foreign, mine, foreign),
		string.format("views bound      %4d   (foreign still bound %d)", boundTotal, foreignBound),
		string.format("pose streams     %4d", streams),
		string.format("rider rigs       %4d", riders),
	}
	if foreign > 0 then
		table.insert(lines, string.format("\nFOREIGN COST (replicated, drawn invisible)"))
		table.insert(lines, string.format("  ~%d parts, ~%d emitters   [%d karts x %d/%d]",
			foreign * profParts, foreign * profEmitters, foreign, profParts, profEmitters))
		local parts = {}
		for l, c in byLayer do
			table.insert(parts, string.format("%s=%d", l, c))
		end
		table.sort(parts)
		table.insert(lines, "  " .. table.concat(parts, " "))
		table.insert(lines, string.format("\noutlined %d nearest (cap %d)", n, MAX_OUTLINE))
		table.insert(lines, "a kart is PersistentPerPlayer -- foreign means the")
		table.insert(lines, "server sent it unpinned (server: MatchStreaming)")
	else
		table.insert(lines, "\nno foreign karts -- streaming is scoped correctly")
	end
	b.Text = table.concat(lines, "\n")

	t.TextColor3 = if foreignBound > 0
		then Color3.fromRGB(255, 110, 110)
		elseif foreign > 0 then Color3.fromRGB(255, 200, 110)
		else Color3.fromRGB(140, 230, 150)
end

--- `bound` reports whether a kart currently holds a view. Passed in rather than required, because the
--- only module that knows is the one that starts us.
function StreamDebug.start(bound: (Model) -> boolean)
	isBound = bound
	if workspace:GetAttribute(ATTR) == nil then
		workspace:SetAttribute(ATTR, false)
	end
	local function syncEnabled()
		local on = workspace:GetAttribute(ATTR) == true
		if on then
			build()
		end
		if gui then
			gui.Enabled = on
		end
		if not on then
			clearOutlinesFrom(1) -- an outline must never outlive the overlay that explains it
		end
	end
	syncEnabled()
	workspace:GetAttributeChangedSignal(ATTR):Connect(syncEnabled)

	RunService.RenderStepped:Connect(function(dt)
		frameMs = frameMs + (dt * 1000 - frameMs) * 0.1
		if not (gui and gui.Enabled) then return end
		accum += dt
		if accum < REFRESH then return end
		accum = 0
		refresh()
	end)
end

return StreamDebug
