--@title: _NetProbeHUD  (temporary network probe overlay — delete when done)
local Stats = game:GetService("Stats")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")

local player = Players.LocalPlayer
local gui = Instance.new("ScreenGui")
gui.Name = "_NetProbeHUD"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 9999
gui.Parent = player:WaitForChild("PlayerGui")

local label = Instance.new("TextLabel")
label.AnchorPoint = Vector2.new(1, 0)
label.Size = UDim2.fromOffset(420, 340)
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

-- Authoritative totals from the Network stats tree (fallback to the Kbps props).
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
			string.format("RECV %6.1f kbps   SEND %6.1f kbps", recv, send),
			string.format("  data %6.1f   physics %5.1f", data, phys),
			string.format("PING %4.0f ms    FPS %3d", ping, fps),
			"-- remotes (calls/s ~kbps, est) --",
		}
		for i, r in rows do
			if i > 12 then break end
			lines[#lines+1] = string.format("%-20s %4d  ~%6.1f", r.name:sub(1,20), r.calls, r.kbps)
		end
		local other = math.max(0, data - remoteKbpsSum)
		lines[#lines+1] = string.format("%-20s      ~%6.1f", "replication/other", other)
		if #rows == 0 then lines[#lines+1] = "(no remote traffic yet)" end
		label.Text = table.concat(lines, "\n")
	end
end)
