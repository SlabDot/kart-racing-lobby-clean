--!strict
--@title: NetSettings
--@description: The on/off switches for kart networking, set as workspace attributes in Studio. Values
-- are cached, so flipping one takes effect right away without reading it on every packet.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LiveAttr = require(ReplicatedStorage.Scripts.Kart.Util.LiveAttr)

local DEFAULT_POSE_HZ = 30 -- keep this below 60: at the same rate as drivers, poses randomly go missing

local NetSettings = {}

function NetSettings.antiCheatEnabled(): boolean
	return LiveAttr.bool("Kart_AntiCheat", true)
end

function NetSettings.antiCheatLogging(): boolean
	return LiveAttr.bool("Kart_AntiCheatLog", false)
end

function NetSettings.poseHz(): number
	local hz = LiveAttr.num("Kart_PoseHz", DEFAULT_POSE_HZ)
	return if hz > 0 then hz else DEFAULT_POSE_HZ
end

function NetSettings.broadcastsPose(isMatch: boolean): boolean
	local slice = if isMatch then "Kart_PoseMatch" else "Kart_PoseFreeRoam"
	return LiveAttr.bool("Kart_PoseBroadcast", true) and LiveAttr.bool(slice, true)
end

function NetSettings.replicatesAttributes(): boolean
	return LiveAttr.bool("Kart_ReplicateAttrs", true)
end

function NetSettings.replicatesSpeed(): boolean
	return LiveAttr.bool("Kart_ReplicateSpeed", false)
end

function NetSettings.serverWritesBody(): boolean
	return LiveAttr.bool("Kart_ServerWriteBody", false)
end

function NetSettings.logsCollisions(): boolean
	return LiveAttr.bool("Kart_CollisionLog", false)
end

return NetSettings
