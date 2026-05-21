--!nonstrict
-- Lobby/Spectate: dead-player spectator system. Bundles server-side validation
-- and client-side camera follow in a single module — gated by RunService:IsServer().
--
-- Server:
--   Spectate.start()                                  -- defines remote, wires hooks
--   Spectate.canSpectate = function(observer, target) -- override default permission
--     return target ~= observer
--   end
--   Spectate.spectate(observer, target)
--   Spectate.stop(observer)
--   Spectate.SpectatingChanged:Connect(function(observer, target) end)
--
-- Client:
--   Spectate.start()        -- subscribes to remote, drives CameraFX
--   Spectate.spectate(target)  -- sends a request to the server
--   Spectate.stop()

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Net      = require(Packages.Net)
local Signal   = require(Packages.Signal)

local Spectate = {}
Spectate.SpectatingChanged = Signal.new()

-- Hookable: default = anyone can spectate anyone but themselves.
Spectate.canSpectate = function(observer: Player, target: Player)
	return observer ~= target and target.Parent == Players
end

local IS_SERVER = RunService:IsServer()
local started   = false
local watching  = {}    -- [observer] = target
local clientState = { target = nil, conn = nil }

-- ---------- Server ----------

local function getRemotes()
	return Net.Define("Spectate", {
		Request = "RE",   -- client -> server: ("spectate"|"stop", target?)
		Update  = "RE",   -- server -> client: (target?)
	})
end

local function serverSpectate(observer: Player, target: Player?)
	if target == nil then
		if watching[observer] ~= nil then
			watching[observer] = nil
			Spectate.SpectatingChanged:Fire(observer, nil)
			getRemotes().Update:FireClient(observer, nil)
		end
		return
	end
	if not Spectate.canSpectate(observer, target) then return end
	watching[observer] = target
	Spectate.SpectatingChanged:Fire(observer, target)
	getRemotes().Update:FireClient(observer, target)
end

-- ---------- Client ----------

local function clientFollow(target: Player?)
	if clientState.conn then clientState.conn:Disconnect(); clientState.conn = nil end
	clientState.target = target

	local cam = workspace.CurrentCamera
	if not cam then return end

	if not target then
		cam.CameraType    = Enum.CameraType.Custom
		cam.CameraSubject = Players.LocalPlayer.Character and Players.LocalPlayer.Character:FindFirstChildWhichIsA("Humanoid")
		return
	end

	-- Soft-follow: subject when the target has a humanoid; CFrame lerp otherwise.
	cam.CameraType = Enum.CameraType.Custom
	local hum = target.Character and target.Character:FindFirstChildWhichIsA("Humanoid")
	if hum then
		cam.CameraSubject = hum
	else
		clientState.conn = RunService.RenderStepped:Connect(function()
			if not target.Character then return end
			local root = target.Character:FindFirstChild("HumanoidRootPart")
			if root then
				cam.CFrame = cam.CFrame:Lerp(root.CFrame * CFrame.new(0, 4, 12), 0.18)
			end
		end)
	end
end

-- ---------- Public API ----------

function Spectate.start()
	if started then return end
	started = true

	if IS_SERVER then
		local Remotes = getRemotes()
		Remotes.Request.OnServerEvent:Connect(function(player, verb, target)
			if verb == "spectate" then
				if typeof(target) ~= "Instance" or not target:IsA("Player") then return end
				serverSpectate(player, target)
			elseif verb == "stop" then
				serverSpectate(player, nil)
			end
		end)
		Players.PlayerRemoving:Connect(function(p)
			watching[p] = nil
			for observer, target in pairs(watching) do
				if target == p then serverSpectate(observer, nil) end
			end
		end)
	else
		local Remotes = getRemotes()
		Remotes.Update.OnClientEvent:Connect(function(target)
			clientFollow(target)
			Spectate.SpectatingChanged:Fire(Players.LocalPlayer, target)
		end)
	end
end

function Spectate.spectate(observer, target)
	if IS_SERVER then
		serverSpectate(observer, target)
	else
		-- Client-side call: target is the only arg; observer is dropped.
		local Remotes = getRemotes()
		Remotes.Request:FireServer("spectate", observer)
	end
end

function Spectate.stop(observer)
	if IS_SERVER then
		serverSpectate(observer, nil)
	else
		local Remotes = getRemotes()
		Remotes.Request:FireServer("stop")
	end
end

function Spectate.targetOf(observer)
	if IS_SERVER then return watching[observer] end
	return clientState.target
end

return Spectate
