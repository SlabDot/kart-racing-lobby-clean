--!strict
--@title: KartTiltController
--[[@description:
	Tips a shoved kart up onto two wheels for every viewer. KartHealthService stamps TiltAt / TiltDir /
	TiltAmount on the kart that got pushed; ChassisTilt draws the lean. Local and cosmetic.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Conns = Import("Conns")
local ChassisTilt = Import("ChassisTilt")
local CameraShake = Import("CameraShake")
local nudgeOk, ContactNudge = pcall(Import, "ContactNudge")

local KartTiltController = {}

-- A kart that streams in carrying an old stamp must not rock on arrival.
local STALE_SECONDS = 0.5
local OWN_SHAKE = 0.35

local localPlayer = Players.LocalPlayer

local function onTilt(kart: Model)
	local at = kart:GetAttribute(Config.TiltAttr)
	if typeof(at) ~= "number" or workspace:GetServerTimeNow() - at > STALE_SECONDS then
		return
	end
	if not Config.enabled() or kart:GetAttribute(Config.ActiveAttr) ~= true then
		return
	end
	if not MatchLayer.perceives(MatchLayer.kartLayer(kart), MatchLayer.perceivedLayer(localPlayer)) then
		return
	end
	local dir = kart:GetAttribute(Config.TiltDirAttr)
	local amount = kart:GetAttribute(Config.TiltAmountAttr)
	if typeof(dir) ~= "Vector3" or typeof(amount) ~= "number" then
		return
	end
	-- We already drew this shove the tick we made it; the server's stamp is the same one arriving late.
	local recentlyTipped = if nudgeOk and type(ContactNudge) == "table" then ContactNudge.recentlyTipped else nil
	if type(recentlyTipped) == "function" and recentlyTipped(kart) then
		return
	end
	ChassisTilt.tip(kart, dir, amount)
	if kart:GetAttribute("OwnerUserId") == localPlayer.UserId then
		CameraShake.impulse(OWN_SHAKE * amount, dir)
	end
end

local function watch(kart: Model)
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.TiltAttr):Connect(function()
		onTilt(kart)
	end))
end

function KartTiltController:Init() end

function KartTiltController:Start()
	MatchScene.observeKarts(watch, function() end)
end

return KartTiltController
