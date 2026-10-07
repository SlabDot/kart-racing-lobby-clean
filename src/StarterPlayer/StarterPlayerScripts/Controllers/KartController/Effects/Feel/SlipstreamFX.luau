--!strict
--@title: SlipstreamFX
--[[ The slipstream you are sitting in: wind streaks and an air rush that grow with the tow, turn cyan and
	pitch up once the slingshot is charged, and burst with a boost pop when it fires. Own kart only,
	driven per tick like RubFX. ]]

local KartController = script:FindFirstAncestor("KartController")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local SoundKit = Import("Scripts/SoundKit")
local VfxGate = require(KartController.Effects.VfxGate)

local SlipstreamFX = {}

export type Handle = {
	set: (tow: number, ready: boolean, slingshotAt: number?, cut: boolean?) -> (),
	detach: () -> (),
}

local STREAK_RATE = 90
local SLINGSHOT_BURST = 45
local AIR_SOUND, AIR_ID = "Engine Air Loop", "rbxassetid://103316529820643"
local POP_SOUND, POP_ID = "Default BoostPop", "rbxassetid://84460135523378"
local MAX_VOLUME = 0.4
local POP_VOLUME = 0.6
local PITCH_MIN = 0.9
local PITCH_MAX = 1.2
local READY_PITCH = 0.15
-- Rises with the tow, falls slower, so the rush carries through the slingshot instead of cutting.
local RISE_PER_SEC = 3
local FALL_PER_SEC = 1.2
local WRITE_STEP = 0.02
local TOW_COLOR = ColorSequence.new(Color3.fromRGB(235, 245, 255))
local READY_COLOR = ColorSequence.new(Color3.fromRGB(120, 230, 255))

function SlipstreamFX.attach(kartModel: Model): Handle
	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		return { set = function() end, detach = function() end }
	end

	-- Kart forward is local -X: emit ahead of the nose and blow the streaks back along the body.
	local att = Instance.new("Attachment")
	att.Name = "_slipstream"
	att.Position = Vector3.new(-body.Size.X, body.Size.Y * 0.4, 0)
	att.Parent = body
	local streaks = Instance.new("ParticleEmitter")
	streaks.Name = "_slipstreamStreaks"
	streaks.Orientation = Enum.ParticleOrientation.VelocityParallel
	streaks.EmissionDirection = Enum.NormalId.Right
	streaks.Color = TOW_COLOR
	streaks.LightEmission = 0.6
	streaks.Lifetime = NumberRange.new(0.15, 0.3)
	streaks.Speed = NumberRange.new(90, 130)
	streaks.SpreadAngle = Vector2.new(12, 30)
	streaks.Size = NumberSequence.new(0.12)
	streaks.Squash = NumberSequence.new(-3)
	streaks.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.5),
		NumberSequenceKeypoint.new(1, 1),
	})
	streaks.Rate = 0
	streaks.Parent = att

	local sound: Sound = SoundKit.get(AIR_SOUND) or SoundKit.fromId(AIR_ID)
	sound.Name = "_slipstreamSfx"
	sound.Looped = true
	sound.Volume = 0
	sound.Parent = body
	sound:Play()

	local level = 0
	local written = -1
	local wasReady = false
	local lastSlingshot: number? = nil
	local lastAt = os.clock()

	local function set(tow: number, ready: boolean, slingshotAt: number?, cut: boolean?)
		local now = os.clock()
		local dt = math.max(0, now - lastAt)
		lastAt = now
		local suppressed = VfxGate.suppressed(kartModel)
		if slingshotAt and slingshotAt ~= lastSlingshot then
			lastSlingshot = slingshotAt
			if not suppressed then
				streaks.Color = READY_COLOR
				streaks:Emit(SLINGSHOT_BURST)
				local pop = SoundKit.get(POP_SOUND) or SoundKit.fromId(POP_ID)
				pop.Volume = POP_VOLUME
				pop.Parent = body
				pop:Play()
				SoundKit.reap(pop)
			end
		end
		local showReady = ready and not suppressed
		if showReady ~= wasReady then
			wasReady = showReady
			streaks.Color = if showReady then READY_COLOR else TOW_COLOR
			written = -1
		end
		local target = if suppressed then 0 else math.clamp(tow, 0, 1)
		if cut then
			-- Drawn level with the kart that towed you: the rush ends with the bonus, it does not linger.
			level = target
		elseif target > level then
			level = math.min(target, level + RISE_PER_SEC * dt)
		else
			level = math.max(target, level - FALL_PER_SEC * dt)
		end
		if math.abs(level - written) < WRITE_STEP then
			return
		end
		written = level
		streaks.Rate = STREAK_RATE * level
		sound.Volume = MAX_VOLUME * level
		sound.PlaybackSpeed = PITCH_MIN + (PITCH_MAX - PITCH_MIN) * level + (if showReady then READY_PITCH else 0)
	end

	local function detach()
		att:Destroy()
		sound:Destroy()
	end

	return { set = set, detach = detach }
end

return SlipstreamFX
