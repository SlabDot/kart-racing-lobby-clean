--@title: _FrameProbe  (temporary per-frame cost probe — delete when done)
--[[@description:
	For "the frame rate swings and the CPU graph says nothing". Every REPORT seconds it prints frame
	timing plus a census of the per-frame drivers this client owns, each with its change since the last
	report. A driver whose count climbs while the screen count does not is the leak; the MicroProfiler
	names the frame it costs (ConnectionHandler.handle) but never which connection.
	Studio only, and OFF: set the `Kart_FrameProbe` attribute on Workspace to true before pressing Play.
	F9 prints one report immediately; F9 twice within a second zeroes the baseline.
]]
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

if not RunService:IsStudio() or Workspace:GetAttribute("Kart_FrameProbe") ~= true then
	return
end

local REPORT = 5

local Controllers = script.Parent:WaitForChild("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local Loop = require(Shared:WaitForChild("Loop"))
local Conns = require(Shared:WaitForChild("Conns"))

local player = Players.LocalPlayer
local frames: { number } = {}
local previous: { [string]: number } = {}

RunService.RenderStepped:Connect(function(dt)
	table.insert(frames, dt)
end)

local function delta(key: string, now: number): string
	local was = previous[key]
	previous[key] = now
	if was == nil or now == was then
		return ""
	end
	return string.format("  %+d", now - was)
end

local function guiCounts(): (number, number)
	local screens, shown = 0, 0
	for _, g in player.PlayerGui:GetDescendants() do
		if g:IsA("LayerCollector") then
			screens += 1
			if g.Enabled then
				shown += #g:GetDescendants()
			end
		end
	end
	return screens, shown
end

local function report()
	local n = #frames
	if n == 0 then
		return
	end
	local sorted = table.clone(frames)
	table.clear(frames)
	table.sort(sorted)
	local sum = 0
	for _, d in sorted do
		sum += d
	end
	local lines = {
		string.format("[FrameProbe] %.0f fps avg   p50 %.1f ms   p99 %.1f ms   worst %.1f ms   (%d frames)",
			n / sum, sorted[math.max(math.floor(n / 2), 1)] * 1000, sorted[math.max(math.floor(n * 0.99), 1)] * 1000,
			sorted[n] * 1000, n),
	}

	local screens, shown = guiCounts()
	lines[#lines + 1] = string.format("  screens %d%s   gui instances on enabled screens %d%s",
		screens, delta("screens", screens), shown, delta("shown", shown))

	local keys, tracked = Conns.census()
	lines[#lines + 1] = string.format("  Conns bags %d%s   tracked connections %d%s",
		keys, delta("bags", keys), tracked, delta("conns", tracked))

	local motion = {}
	for kind, count in UIAnim.census() do
		if count > 0 then
			table.insert(motion, string.format("%s %d%s", kind, count, delta("ui:" .. kind, count)))
		end
	end
	table.sort(motion)
	lines[#lines + 1] = "  UIAnim drivers: " .. (if #motion > 0 then table.concat(motion, "   ") else "none")

	local loops = {}
	for label, d in Loop.census() do
		table.insert(loops, { label = label, alive = d.alive, calls = d.calls, ms = d.ms })
	end
	table.sort(loops, function(a, b)
		return a.ms > b.ms
	end)
	local shownLoops = {}
	for i, d in loops do
		if i > 6 then
			break
		end
		table.insert(shownLoops, string.format("%s x%d%s (%d ticks, %.1f ms)",
			d.label:gsub("^Loop ", ""), d.alive, delta("loop:" .. d.label, d.alive), d.calls, d.ms))
	end
	lines[#lines + 1] = "  Loops by cost: " .. (if #shownLoops > 0 then table.concat(shownLoops, "   ") else "none")

	print(table.concat(lines, "\n"))
end

task.spawn(function()
	while true do
		task.wait(REPORT)
		report()
	end
end)

local lastManual = 0
UserInputService.InputBegan:Connect(function(input, typing)
	if typing or input.KeyCode ~= Enum.KeyCode.F9 then
		return
	end
	if os.clock() - lastManual < 1 then
		table.clear(previous)
		print("[FrameProbe] baseline cleared")
	end
	lastManual = os.clock()
	report()
end)
