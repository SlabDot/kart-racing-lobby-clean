--!strict
--@title: TankCannonController
--[[@description:
	The Tank kart's cannon, client half (server: TankCannonService): the fire key, and the shot every
	client renders off TankCannonShot. The rocket goes out through RocketLauncher.fireGunnerShot --
	the same path the Rocket ability's multicast takes -- so the blast stays victim-authoritative.

	The driver aims with the camera, so the aim yaw rides along with the shot: it is the one
	client-supplied value here, clamped server-side to the turret's own arc.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Karts = require(Shared.Abilities.Util.Karts)
local RocketLauncher = require(Shared.Abilities.Util.RocketLauncher)
local Assets = require(Shared.Abilities.Util.Assets)
local MatchScene = require(Shared.MatchScene)
local SoundKit = require(Shared.SoundKit)
local TankCannonConfig = require(ReplicatedStorage.Config.TankCannonConfig)

local SHOT_SOUND = "Tank Shoot"

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local TurretAnimator = Import("TurretAnimator")
local ChassisTilt = Import("ChassisTilt")
local VfxGate = Import("VfxGate")

-- Turn a detonation rig into a muzzle flash. The rig is a Part, so Model:ScaleTo doesn't reach it --
-- the work is rebuilding each ParticleEmitter's Size sequence (authored in absolute studs) and
-- dropping the surplus emitters, which is what stops it reading as an explosion on the barrel.
local function shrinkVfx(root: Instance?)
	if not root then return end
	local scale = TankCannonConfig.FlashScale
	local emitScale = TankCannonConfig.FlashEmitScale

	local emitters: { ParticleEmitter } = {}
	if root:IsA("ParticleEmitter") then
		table.insert(emitters, root)
	end
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			table.insert(emitters, d)
		end
	end

	for i, pe in emitters do
		if i > TankCannonConfig.FlashMaxEmitters then
			pe:Destroy()
			continue
		end
		local keys = {}
		for _, k in pe.Size.Keypoints do
			table.insert(keys, NumberSequenceKeypoint.new(k.Time, math.max(k.Value * scale, 0.01), k.Envelope * scale))
		end
		pe.Size = NumberSequence.new(keys)
		local count = pe:GetAttribute("EmitCount")
		if typeof(count) == "number" then
			pe:SetAttribute("EmitCount", math.max(1, math.floor(count * emitScale)))
		end
		pe.Rate = pe.Rate * emitScale
	end
end

local TankCannonController = {}

local player = Players.LocalPlayer
local readyAt = 0
-- Last shot per shooter, for the burst-decay kick. Keyed by userId (not model) so it survives a
-- respawn mid-burst; entries are tiny and bounded by player count.
local lastShotAt: { [number]: number } = {}

local function ownCannonKart(): Model?
	local kart = Karts.findByOwner(player.UserId)
	return if kart and kart.Name == TankCannonConfig.Model then kart else nil
end

local function fire()
	local kart = ownCannonKart()
	if not kart then
		return
	end
	local now = os.clock()
	if now < readyAt then
		return
	end
	-- Optimistic: the server runs the same clock a grace shorter and is the one that decides.
	readyAt = now + TankCannonConfig.Cooldown
	Network:FireServer(TankCannonConfig.FireRemote, TurretAnimator.aimYaw(kart) or 0)
end

local function onShot(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local shooterId = tonumber(payload.driverId)
	if not shooterId then
		return
	end
	local kart = Karts.findByOwner(shooterId)
	if not kart then
		return
	end
	local body = kart:FindFirstChild("Body")
	if not (body and body:IsA("BasePart")) then
		return
	end

	-- Pose the turret to the aim that was actually fired BEFORE reading the muzzle, so a remote
	-- viewer's barrel matches the shell. Own kart is already there.
	local aimYaw = tonumber(payload.aimYaw) or 0
	if shooterId ~= player.UserId then
		TurretAnimator.setAim(kart, aimYaw)
	end

	-- Heading computed rather than read off the joint: setAim only queues the pose, and the joint's
	-- part CFrames don't move until the engine steps. Body-local, so it tracks the hull on a slope.
	local dir = -(body.CFrame * CFrame.Angles(0, aimYaw, 0)).RightVector
	RocketLauncher.fireGunnerShot(shooterId, kart, kart, TankCannonConfig.Shell, dir)

	-- A full-strength kick ten times a second saturates both springs and reads as broken rather than
	-- powerful, so the weight decays across a burst and recovers between considered shots.
	local now = os.clock()
	local gap = now - (lastShotAt[shooterId] or -math.huge)
	lastShotAt[shooterId] = now
	local kick = math.clamp(gap / TankCannonConfig.FullKickGapSec, TankCannonConfig.MinKickScale, 1)

	TurretAnimator.recoil(kart, TankCannonConfig.RecoilAmount * kick)
	-- Kart forward is -RightVector, so the hull is shoved back along +RightVector.
	ChassisTilt.jolt(kart, body.CFrame.RightVector, TankCannonConfig.ChassisJolt * kick)

	-- Muzzle flash + smoke at the barrel. Gated like every other kart effect, or a shot in one arena
	-- draws in another; the shell itself is already layer-scoped by the server broadcast.
	if not VfxGate.suppressed(kart) then
		-- FlashAttach, not MuzzleAttach: the shell spawns well ahead of the gun so its 8-stud body
		-- clears the turret, and firing the flash from there detaches it from the barrel.
		local flashAt = kart:FindFirstChild(TankCannonConfig.FlashAttach, true)
			or kart:FindFirstChild(TankCannonConfig.MuzzleAttach, true)
		if flashAt and flashAt:IsA("Attachment") then
			local at = CFrame.lookAt(flashAt.WorldPosition, flashAt.WorldPosition + dir)
			local parent = MatchScene.localVfxParent()
			local flash = Assets.spawnVFX("Rocket", "RocketExplosion", parent, at, TankCannonConfig.FlashSeconds)
			shrinkVfx(flash, TankCannonConfig.FlashScale, TankCannonConfig.FlashEmitScale)
		end
	end
	if not SoundKit.play(SHOT_SOUND, body, 0.85) then
		Assets.playSound("Rocket", "Launch", body, 0.85)
	end
end

function TankCannonController:Start()
	UserInputService.InputBegan:Connect(function(input, processed)
		if not processed and input.KeyCode == TankCannonConfig.Key then
			fire()
		end
	end)

	-- Held fire: InputBegan fires once per press, and the whole point of a 0.1s cooldown is holding
	-- the key down. `fire` is cooldown-gated, so polling it costs a clock read per frame.
	game:GetService("RunService").RenderStepped:Connect(function()
		if UserInputService:IsKeyDown(TankCannonConfig.Key) and ownCannonKart() then
			fire()
		end
	end)

	task.spawn(function()
		Network.OnClientEvent(TankCannonConfig.ShotRemote):Connect(onShot)
	end)

	Players.PlayerRemoving:Connect(function(p)
		lastShotAt[p.UserId] = nil
	end)
end

return TankCannonController
