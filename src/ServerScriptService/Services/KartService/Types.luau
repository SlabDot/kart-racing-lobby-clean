--!strict
--@title: KartInstanceType
--[[
	Type declaration for a per-kart server-side instance record.

	Under the network-ownership sync model the server holds far less per-
	kart state than before — no input buffer, no inactivity latch, no
	per-tick snapshot bookkeeping. Position/yaw on the server may be stale
	since the driver client owns the Body; consumers that need fresh values
	should read inst.rootPart.CFrame directly.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))

export type KartInstance = {
	player: Player?,
	kartId: string,
	kartModel: Model,
	rootPart: BasePart,
	seatPart: Seat?,
	overlapProbe: BasePart,
	octreeNode: any?,
	collisionId: number,
	stats: KartConfigs.Stats,
	state: Types.KartState,
	world: Types.World,
	spawnPart: BasePart?,

	lastInput: Types.Input?,
	unstuckCandidateSince: number?,
	lastUnstuckAt: number?,
}

return {}
