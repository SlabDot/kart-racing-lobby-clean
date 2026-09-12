--@title: KartWreckController
--[[@description:
	The explosion when a kart wrecks. KartHealthService stamps WreckedAt on the synced clock and every
	viewer of that layer booms at the kart, spectators included. Visual/audio only.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Util = ReplicatedStorage.Scripts.Abilities.Util
local Assets = require(Util.Assets)
local VFX = require(Util.VFX)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Conns = Import("Conns")

local KartWreckController = {}

-- Same authored boom as the bomb and the training barrels until the wreck gets its own.
local ABILITY_ID = "TNTDrop"
local FALLBACK_BOOM_ID = "rbxassetid://138081500"
local BOOM_COLOR = Color3.fromRGB(255, 140, 30)
local PEAK_STUDS = 34
-- A kart that streams in carrying an old stamp must not explode on arrival.
local STALE_SECONDS = 1

local function boom(pos: Vector3)
	local cf = CFrame.new(pos)
	local anchor = Instance.new("Part")
	anchor.Transparency = 1
	anchor.Size = Vector3.one
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CFrame = cf
	anchor.Parent = MatchScene.localVfxParent()
	Debris:AddItem(anchor, 3)
	if not Assets.burstVFX(ABILITY_ID, "Explosion", cf) then
		VFX.burstSphere(pos, BOOM_COLOR, 1, PEAK_STUDS, 0.4)
	end
	Assets.playSoundWithFallback(ABILITY_ID, "Boom", anchor, 0.7, FALLBACK_BOOM_ID, 0.7)
end

local function watch(kart: Model)
	Conns.instance(kart, kart:GetAttributeChangedSignal(Config.WreckedAttr):Connect(function()
		local at = kart:GetAttribute(Config.WreckedAttr)
		if typeof(at) ~= "number" or workspace:GetServerTimeNow() - at > STALE_SECONDS then
			return
		end
		if not MatchLayer.perceives(MatchLayer.kartLayer(kart), MatchLayer.perceivedLayer(Players.LocalPlayer)) then
			return
		end
		local body = MatchScene.bodyOf(kart)
		if body then
			boom(body.Position)
		end
	end))
end

function KartWreckController:Init() end

function KartWreckController:Start()
	MatchScene.observeKarts(watch, function() end)
end

return KartWreckController
