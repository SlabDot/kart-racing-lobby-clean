--[[
	ProfileStore (client) — local mirror of the server-side PlayerProfile.

	Listens for ProfileSync from the server, caches the latest snapshot,
	exposes:
	  • Get()         — non-yielding read of the latest snapshot (nil
	                    before the first ProfileSync arrives)
	  • Changed       — event fired (snapshot) on every push
	  • WaitForReady() — yields until the first snapshot arrives

	HUD widgets / shops / etc. subscribe to Changed; nobody else should
	talk to the ProfileSync remote directly.
--]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Remotes = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))

local ProfileStore = {}

local latest = nil

local ChangedEvent = Instance.new("BindableEvent")
ProfileStore.Changed = ChangedEvent.Event

local ReadyEvent = Instance.new("BindableEvent")

function ProfileStore.Get()
	return latest
end

function ProfileStore.WaitForReady(timeout)
	if latest then return latest end
	local conn
	local done = false
	conn = ReadyEvent.Event:Connect(function() done = true end)
	local deadline = timeout and os.clock() + timeout or math.huge
	while not done and os.clock() < deadline do task.wait(0.05) end
	if conn then conn:Disconnect() end
	return latest
end

-- Hook the remote at module load. Roblox doesn't deliver remotes until
-- the script has connected, so this needs to run early.
Remotes.Get("ProfileSync").OnClientEvent:Connect(function(snapshot)
	if type(snapshot) ~= "table" then return end
	local wasNil = latest == nil
	latest = snapshot
	if wasNil then ReadyEvent:Fire() end
	ChangedEvent:Fire(snapshot)
end)

return ProfileStore
