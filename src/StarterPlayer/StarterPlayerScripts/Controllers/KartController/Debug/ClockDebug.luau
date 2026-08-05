--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: ClockDebug
--[[@description:
	Toggled by workspace.Kart_ClockDebug. Shows how stale each remote kart is actually being drawn --
	the number you can't see by eye at speed, because a desynced clock and a healthy render delay look
	identical when you're standing still. Code-built (like DebugViz) so it needs no authored art.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RemoteKartView = Import("RemoteKartView")

local ClockDebug = {}

local ATTR = "Kart_ClockDebug"
local REFRESH = 0.1
-- Studs of positional error each second of lag buys at a boosted kart's pace. Turns "0.34s" into the
-- number that actually matters -- how far from its real position the kart is being drawn.
local REFERENCE_SPEED = 220
local MAX_ROWS = 8

local gui: ScreenGui? = nil
local body: TextLabel? = nil
local title: TextLabel? = nil
local accum = 0

-- Built lazily on first enable rather than at Init: PlayerGui may not exist yet that early, and a
-- debug overlay must never be the thing that blocks boot waiting for it.
local function build()
	if gui then return end
	local pg = Players.LocalPlayer:FindFirstChild("PlayerGui")
	if not pg then return end

	local g = Instance.new("ScreenGui")
	g.Name = "KartClockDebug"
	g.ResetOnSpawn = false -- a respawn must not silently take the readout away mid-diagnosis
	g.IgnoreGuiInset = true
	g.DisplayOrder = 500
	g.Enabled = false

	local frame = Instance.new("Frame")
	frame.Size = UDim2.fromOffset(340, 150)
	frame.Position = UDim2.new(1, -352, 0, 12)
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
	t.Text = "kart clock"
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

	g.Parent = pg
	gui, title, body = g, t, b
end

local function nameFor(userId: number): string
	local p = Players:GetPlayerByUserId(userId)
	return if p then p.Name else ("uid" .. tostring(userId))
end

local function refresh()
	local g, b, t = gui, body, title
	if not (g and b and t) then return end

	local effective = RemoteKartView.renderDelay()
	local buffer = RemoteKartView.bufferDelay()
	local extrap = workspace:GetAttribute("Kart_Extrapolate")
	local stats = RemoteKartView.clockStats()

	local rows: { { name: string, lag: number, depth: number, since: number } } = {}
	for userId, s in stats do
		table.insert(rows, { name = nameFor(userId), lag = s.lag, depth = s.depth, since = s.since })
	end
	-- Sort by prediction horizon, furthest-predicted first: with a full grid the interesting kart is
	-- the one being guessed hardest, which is where an artifact will show up first.
	table.sort(rows, function(a, c) return a.lag < c.lag end)

	local latency = RemoteKartView.latency()
	local extrapPct = (if typeof(extrap) == "number" then extrap else 0) * 100
	t.Text = string.format("trip %s + buf %.0fms  x extrap %.0f%%  =>  on screen %.0f ms behind (%.1f studs)%s",
		if latency then string.format("%.0fms", latency * 1000) else "measuring",
		buffer * 1000,
		extrapPct,
		effective * 1000,
		effective * REFERENCE_SPEED,
		if latency then "" else "  [no Kart_PoseEpoch - trip not compensated]")

	if #rows == 0 then
		b.Text = "no remote karts streaming"
		return
	end

	-- The stat is stored as "behind the newest pose", which under prediction is inherently negative --
	-- and a screen full of minus signs reads as a fault rather than as the feature working. Flip it to
	-- AHEAD: how far past the last real pose this kart is being guessed. Positive is the normal state
	-- with extrapolation on; negative means we're still drawing behind (extrapolation off, or a deep
	-- buffer), which is also fine and now says so in words instead of a sign.
	local lines = { string.format("%-13s %8s %8s %5s %7s", "kart", "ahead", "studs", "buf", "since") }
	local worstAhead, starving = 0, false
	for i, r in rows do
		if i > MAX_ROWS then
			table.insert(lines, string.format("... +%d more", #rows - MAX_ROWS))
			break
		end
		local ahead = -r.lag
		worstAhead = math.max(worstAhead, ahead)
		-- Prediction reads the newest PAIR of snapshots; at 2 or fewer it is one late packet from
		-- having no pair and dropping the prediction for a frame, which shows up as a jump.
		if r.depth <= 2 then starving = true end
		table.insert(lines, string.format("%-13s %6.0fms %7.1f %5d %6.0fms",
			string.sub(r.name, 1, 13), ahead * 1000, ahead * REFERENCE_SPEED, r.depth, r.since * 1000))
	end
	table.insert(lines, string.format("\npredicting up to %.0f ms ahead (%.1f studs @ %d studs/s)",
		worstAhead * 1000, math.abs(worstAhead) * REFERENCE_SPEED, REFERENCE_SPEED))
	if starving then
		table.insert(lines, "BUFFER STARVING (buf <= 2) - raise JITTER_MIN_DELAY or lower Kart_Extrapolate")
	end
	b.Text = table.concat(lines, "\n")
	-- Colour on prediction horizon, the thing that actually degrades: past ~150 ms a kart is being
	-- guessed further than a corner takes to develop. A starving buffer is red regardless.
	t.TextColor3 = if starving or worstAhead > 0.15
		then Color3.fromRGB(255, 110, 110)
		elseif worstAhead > 0.08 then Color3.fromRGB(255, 200, 110)
		else Color3.fromRGB(140, 230, 150)
end

function ClockDebug.start()
	if workspace:GetAttribute(ATTR) == nil then
		workspace:SetAttribute(ATTR, false)
	end
	local function syncEnabled()
		local on = workspace:GetAttribute(ATTR) == true
		if on then
			build() -- retries every enable, so a late PlayerGui isn't a permanent dead readout
		end
		if gui then
			gui.Enabled = on
		end
	end
	syncEnabled()
	workspace:GetAttributeChangedSignal(ATTR):Connect(syncEnabled)

	RunService.RenderStepped:Connect(function(dt)
		if not (gui and gui.Enabled) then return end
		accum += dt
		if accum < REFRESH then return end
		accum = 0
		refresh()
	end)
end

return ClockDebug
