--@title: _NetProbeHUD  (temporary network probe overlay — delete when done)
--[[@description:
	Splits this client's RECV into remotes (per name), physics, and everything else, then answers the
	question a kbps number cannot: WHICH instances are arriving. Page 2 censuses the match scenes and
	arenas actually present in this client's DataModel, flagged against the layer this client is on --
	content from a layer that is not yours is a replication leak, not bandwidth you asked for.
	F8 flips pages, F7 dumps the census to the output.
]]
local Stats = game:GetService("Stats")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer
local gui = Instance.new("ScreenGui")
gui.Name = "_NetProbeHUD"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 9999
gui.Parent = player:WaitForChild("PlayerGui")

local label = Instance.new("TextLabel")
label.AnchorPoint = Vector2.new(1, 0)
label.Size = UDim2.fromOffset(470, 430)
label.Position = UDim2.new(1, -12, 0, 12)
label.BackgroundColor3 = Color3.new(0, 0, 0)
label.BackgroundTransparency = 0.3
label.TextColor3 = Color3.fromRGB(0, 255, 130)
label.Font = Enum.Font.Code
label.TextSize = 15
label.TextXAlignment = Enum.TextXAlignment.Left
label.TextYAlignment = Enum.TextYAlignment.Top
label.Text = "netprobe: waiting..."
label.Parent = gui

local function sizeOf(v)
	local t = typeof(v)
	if t == "number" then return 8
	elseif t == "boolean" then return 1
	elseif t == "Vector3" then return 12
	elseif t == "CFrame" then return 24
	elseif t == "buffer" then return buffer.len(v)
	elseif t == "string" then return #v
	elseif t == "table" then local n=0 for k,val in v do n+=sizeOf(k)+sizeOf(val) end return n end
	return 8
end

-- Hook EVERY remote in the whole game, and any that appear later.
local counters = {}  -- [remote] = {name=, calls=, bytes=}
local function hook(r)
	if not (r:IsA("RemoteEvent") or r:IsA("UnreliableRemoteEvent")) then return end
	if counters[r] then return end
	local c = { name = r.Name, calls = 0, bytes = 0 }
	counters[r] = c
	r.OnClientEvent:Connect(function(...)
		c.calls += 1
		for i = 1, select("#", ...) do c.bytes += sizeOf(select(i, ...)) end
	end)
end
for _, d in game:GetDescendants() do hook(d) end
game.DescendantAdded:Connect(hook)

-- Instance replication, attributed to the workspace child it landed under. Streamed-in content costs
-- recv with no remote involved, and this is the only client-side handle on it.
local added, removed = {}, {}
local function topName(inst)
	local cur, prev = inst, inst
	while cur and cur ~= workspace do
		prev = cur
		cur = cur.Parent
	end
	return if cur == workspace then prev.Name else "(detached)"
end
workspace.DescendantAdded:Connect(function(inst)
	local k = topName(inst)
	added[k] = (added[k] or 0) + 1
end)
workspace.DescendantRemoving:Connect(function(inst)
	local k = topName(inst)
	removed[k] = (removed[k] or 0) + 1
end)

local function myLayer(): string
	local m = player:GetAttribute("MatchId")
	if typeof(m) == "string" and m ~= "" then return m end
	local v = player:GetAttribute("ViewMatchId")
	if typeof(v) == "string" and v ~= "" then return v end
	return ""
end

local function countParts(root: Instance): (number, number)
	local parts, n = 0, 0
	for _, d in root:GetDescendants() do
		n += 1
		if d:IsA("BasePart") then parts += 1 end
	end
	return n, parts
end

local function census(): { string }
	local mine = myLayer()
	local lines = { string.format("layer=%q  MatchId=%s ViewMatchId=%s", mine,
		tostring(player:GetAttribute("MatchId")), tostring(player:GetAttribute("ViewMatchId"))) }
	local matches = workspace:FindFirstChild("Matches")
	if matches then
		for _, scene in matches:GetChildren() do
			local karts = scene:FindFirstChild("Karts")
			local k = if karts then #karts:GetChildren() else 0
			local n, parts = countParts(scene)
			lines[#lines + 1] = string.format("%s scene %-12s karts=%2d inst=%5d parts=%5d",
				if scene.Name == mine then " " else "!", scene.Name:sub(1, 12), k, n, parts)
		end
	end
	local arenas = workspace:FindFirstChild("Arenas")
	if arenas then
		for _, a in arenas:GetChildren() do
			local n, parts = countParts(a)
			local layer = a:GetAttribute("MatchId")
			lines[#lines + 1] = string.format("%s arena %-12s inst=%5d parts=%5d layer=%s",
				if layer == nil or layer == mine then " " else "!", a.Name:sub(1, 12), n, parts, tostring(layer))
		end
	end
	local cm = workspace:FindFirstChild("CurrentMap")
	if cm then
		local n, parts = countParts(cm)
		lines[#lines + 1] = string.format("  CurrentMap  inst=%5d parts=%5d", n, parts)
	end
	return lines
end

local page = 1
UserInputService.InputBegan:Connect(function(input, gpe)
	if gpe then return end
	if input.KeyCode == Enum.KeyCode.F8 then
		page = if page == 1 then 2 else 1
	elseif input.KeyCode == Enum.KeyCode.F7 then
		print("[netprobe]\n" .. table.concat(census(), "\n"))
	end
end)

local ssi
do
	local net = Stats:FindFirstChild("Network")
	ssi = net and net:FindFirstChild("ServerStatsItem")
end
local function itemVal(name)
	local it = ssi and ssi:FindFirstChild(name)
	if not it then return nil end
	local ok, v = pcall(function() return it:GetValue() end)
	return ok and v or nil
end
local function totalRecvKbps()
	local kbps = itemVal("Receive kBps")            -- kiloBYTES/s
	if kbps then return kbps * 8 end
	return Stats.DataReceiveKbps or 0               -- already kilobits/s
end
local function totalSendKbps()
	local kbps = itemVal("Send kBps")
	if kbps then return kbps * 8 end
	return Stats.DataSendKbps or 0
end

task.spawn(function()
	while true do
		task.wait(1)
		local recv = totalRecvKbps()
		local send = totalSendKbps()
		local phys = (Stats.PhysicsReceiveKbps or 0)
		local data = math.max(0, recv - phys)
		local ping = 0
		pcall(function() ping = player:GetNetworkPing() * 1000 end)
		local fps = math.floor(1 / math.max(RunService.Heartbeat:Wait(), 1e-3) + 0.5)

		local rows, remoteKbpsSum = {}, 0
		for _, c in counters do
			if c.calls > 0 then
				local kbps = c.bytes / 1024 * 8
				remoteKbpsSum += kbps
				table.insert(rows, { name = c.name, calls = c.calls, kbps = kbps })
			end
			c.calls, c.bytes = 0, 0
		end
		table.sort(rows, function(a, b) return a.kbps > b.kbps end)

		local lines = {
			string.format("RECV %6.1f kbps   SEND %6.1f kbps   [F8 p%d]", recv, send, page),
			string.format("  data %6.1f   physics %5.1f", data, phys),
			string.format("PING %4.0f ms    FPS %3d", ping, fps),
		}
		if page == 1 then
			lines[#lines+1] = "-- remotes (calls/s ~kbps, est) --"
			for i, r in rows do
				if i > 10 then break end
				lines[#lines+1] = string.format("%-20s %4d  ~%6.1f", r.name:sub(1,20), r.calls, r.kbps)
			end
			local other = math.max(0, data - remoteKbpsSum)
			lines[#lines+1] = string.format("%-20s      ~%6.1f", "replication/other", other)
			if #rows == 0 then lines[#lines+1] = "(no remote traffic yet)" end
			lines[#lines+1] = "-- instances in/out per s --"
			local repl = {}
			for k, v in added do table.insert(repl, { name = k, add = v, rem = removed[k] or 0 }) end
			for k, v in removed do
				if not added[k] then table.insert(repl, { name = k, add = 0, rem = v }) end
			end
			table.sort(repl, function(a, b) return (a.add + a.rem) > (b.add + b.rem) end)
			for i, r in repl do
				if i > 6 then break end
				lines[#lines+1] = string.format("%-20s +%4d -%4d", r.name:sub(1,20), r.add, r.rem)
			end
		else
			lines[#lines+1] = "-- census ('!' = not my layer) [F7 dumps] --"
			for _, l in census() do lines[#lines+1] = l end
		end
		table.clear(added)
		table.clear(removed)
		label.Text = table.concat(lines, "\n")
	end
end)
