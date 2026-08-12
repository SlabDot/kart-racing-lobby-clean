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
-- Recent netcode events shown under the per-kart table. Short: this is a tail, not a log viewer --
-- Kart_NetLog puts the full stream in the output window.
local EVENT_ROWS = 5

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
	frame.Size = UDim2.fromOffset(430, 320)
	frame.Position = UDim2.new(1, -442, 0, 12)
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

	-- Three numbers, matching the three moving parts the netcode now has: what we MEASURED (staleness),
	-- what we chose to draw at (lag), and what is left on screen after prediction is handed back.
	local lag = RemoteKartView.bufferDelay()
	local onScreen = RemoteKartView.renderDelay()
	local stats = RemoteKartView.clockStats()

	local rows: { { name: string, stale: number, extrap: number, depth: number } } = {}
	for userId, s in stats do
		table.insert(rows, { name = nameFor(userId), stale = s.stale, extrap = s.extrap, depth = s.depth })
	end
	-- Furthest-predicted first: with a full grid the interesting kart is the one being guessed
	-- hardest, which is where an artifact shows up first.
	table.sort(rows, function(a, c) return a.extrap > c.extrap end)

	t.Text = string.format("lag %.0fms  =>  on screen %.0f ms behind (%.1f studs @ %d studs/s)",
		lag * 1000, onScreen * 1000, onScreen * REFERENCE_SPEED, REFERENCE_SPEED)

	if #rows == 0 then
		b.Text = "no remote karts streaming"
		return
	end

	-- `stale` is how old that kart's freshest pose is (its connection). `ahead` is how far past it we
	-- are drawing -- zero means pure interpolation, which is the smooth case and the normal one.
	local lines = { string.format("%-13s %8s %8s %8s %5s", "kart", "stale", "ahead", "studs", "buf") }
	local worstAhead, worstStale, starving = 0, 0, false
	for i, r in rows do
		if i > MAX_ROWS then
			table.insert(lines, string.format("... +%d more", #rows - MAX_ROWS))
			break
		end
		worstAhead = math.max(worstAhead, r.extrap)
		worstStale = math.max(worstStale, r.stale)
		-- The coast reads the newest PAIR; at 2 or fewer we are one late packet from having no pair.
		if r.depth <= 2 then starving = true end
		table.insert(lines, string.format("%-13s %6.0fms %6.0fms %8.1f %5d",
			string.sub(r.name, 1, 13), r.stale * 1000, r.extrap * 1000,
			r.extrap * REFERENCE_SPEED, r.depth))
	end
	table.insert(lines, string.format("\nworst: %.0f ms stale, predicted %.0f ms ahead (%.1f studs)",
		worstStale * 1000, worstAhead * 1000, worstAhead * REFERENCE_SPEED))
	if starving then
		table.insert(lines, "BUFFER STARVING (buf <= 2) - raise Buffer Depth in Settings > Karts")
	end

	-- The events are the point of the overlay for anything INTERMITTENT: staleness you can watch, but a
	-- snap happens once in a minute and is gone before you can read a number off the screen.
	local evts, counts = RemoteKartView.netEvents()
	table.insert(lines, string.format("snap %d   catchup %d   outage %d   silence %d   resync %d",
		counts.snap or 0, counts.catchup or 0, counts.outage or 0, counts.silence or 0, counts.resync or 0))
	local now = os.clock()
	for i = #evts, math.max(#evts - EVENT_ROWS + 1, 1), -1 do
		local e = evts[i]
		table.insert(lines, string.format("  %4.1fs ago  %-7s %s %s",
			now - e.at, e.kind, string.sub(nameFor(e.owner), 1, 10), e.detail))
	end
	b.Text = table.concat(lines, "\n")
	-- Ahead is capped at MAX_EXTRAP (0.12) by construction, so sitting AT the cap is the signal worth
	-- colouring: it means the connection is worse than the lead can cover and we are drawing on guesses.
	t.TextColor3 = if starving or worstAhead >= 0.115
		then Color3.fromRGB(255, 110, 110)
		elseif worstAhead > 0.07 then Color3.fromRGB(255, 200, 110)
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
