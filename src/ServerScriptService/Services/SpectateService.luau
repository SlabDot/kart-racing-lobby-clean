--@title: SpectateService
--[[@description:
	Server half of spectate. A kart-less client asks to watch a kart owner; we set the spectator's
	ViewMatchId to that kart's match layer so BOTH client visibility (LayerVisibilityController) and
	server-side ability/VFX scoping follow the watched match. "stop" restores their own layer. Racers
	(players who own a kart) are refused — their camera/view is owned by the kart controller.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local MatchLayer = require(Shared.MatchLayer)
local MatchScene = require(Shared.MatchScene)

local SpectateService = {}

local function onRequest(player: Player, action: any, targetUserId: any)
	if action == "watch" then
		if MatchScene.findByOwner(player.UserId) then
			return -- racers keep their own view
		end
		if typeof(targetUserId) ~= "number" then
			return
		end
		local kart = MatchScene.findByOwner(targetUserId)
		if not kart then
			return
		end
		player:SetAttribute(MatchLayer.VIEW_ATTR, MatchLayer.kartLayer(kart))
	elseif action == "stop" then
		-- Back to our own layer (nil ⇒ "" lobby free-roam).
		player:SetAttribute(MatchLayer.VIEW_ATTR, player:GetAttribute(MatchLayer.KART_ATTR))
	end
end

function SpectateService:Init()
	Network.getRemoteEvent("Spectate")
end

function SpectateService:Start()
	Network.OnServerEvent("Spectate"):Connect(onRequest)
	-- A spectator who loses their watched target (match ended / left) is reset to their own layer
	-- on stop; nothing to clean up server-side beyond that.
end

return SpectateService
