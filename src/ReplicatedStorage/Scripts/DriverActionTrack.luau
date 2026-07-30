--!strict
--@title: DriverActionTrack
--[[@description:
	Client helper for driver arm-overlay AnimationTracks: play a one-shot clip that loops inside
	its DriverActionConfig.HoldWindow until release() jumps it to the throw. One implementation
	for the in-race DriverAnimator and the garage PreviewKit, so the window semantics can't diverge.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local DriverActionConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("DriverActionConfig"))

local DriverActionTrack = {}

export type Control = {
	release: () -> (),
	stop: (fadeSec: number?) -> (),
}

function DriverActionTrack.load(animator: Animator, animationId: string): AnimationTrack?
	local anim = Instance.new("Animation")
	anim.AnimationId = animationId
	local ok, track = pcall(function()
		return animator:LoadAnimation(anim)
	end)
	anim:Destroy()
	return if ok then track else nil
end

-- Restarts the track from the top. The Looped re-assert matters: the flag can revert when the
-- clip data streams in after LoadAnimation.
function DriverActionTrack.start(track: AnimationTrack, action: string, fadeSec: number?, gripStyle: string?): Control
	local win = DriverActionConfig.holdWindowFor(action, gripStyle :: any)
	local done = false

	track:Stop(0)
	track.Looped = false
	track:Play(fadeSec or 0.1)
	track:AdjustSpeed(1)

	-- Re-armed delay instead of a per-frame poll: sleep until the playhead should reach the window
	-- end, rewind, repeat. TimePosition reads 0 until the clip streams in, so an early fire just
	-- re-arms with the corrected remainder.
	if win then
		local w = win
		local function armRewind()
			local remaining = w.to - track.TimePosition
			if remaining <= 0.05 then
				track.TimePosition = w.from
				remaining = w.to - w.from
			end
			task.delay(math.max(remaining, 0.05), function()
				if not done and track.IsPlaying then
					armRewind()
				end
			end)
		end
		armRewind()
	end

	return {
		release = function()
			if done then
				return
			end
			done = true
			-- throwAt, not `to`: `to` only ends the idle loop, which sits well before the swing.
			local throwAt = if win then (win.throwAt or win.to) else nil
			if throwAt and track.IsPlaying and track.TimePosition < throwAt then
				track.TimePosition = throwAt
			end
		end,
		stop = function(fade: number?)
			done = true
			track:Stop(fade or 0)
		end,
	}
end

-- Garage showpiece variant: hold ONE frame of the idle window instead of looping it. A resting piece
-- is on screen indefinitely, so even the tight loop's rewind would tick forever; a frozen playhead
-- cannot twitch at all. Parks mid-window, where the pose is most settled.
function DriverActionTrack.park(track: AnimationTrack, action: string, fadeSec: number?, gripStyle: string?): Control
	local win = DriverActionConfig.holdWindowFor(action, gripStyle :: any)
	local at = if win then (win.from + win.to) * 0.5 else 0
	local done = false

	track:Stop(0)
	track.Looped = false
	track:Play(fadeSec or 0.1)

	-- TimePosition and Length both read 0 until the clip streams in, so a single seek can be
	-- swallowed and leave the driver parked on the clip's first frame instead of the hold pose.
	-- Re-assert until the track reports a length.
	task.spawn(function()
		local deadline = os.clock() + 3
		while not done and os.clock() < deadline do
			track.TimePosition = at
			track:AdjustSpeed(0)
			if track.Length > 0 then
				return
			end
			task.wait()
		end
	end)

	return {
		release = function()
			if done then
				return
			end
			done = true
			track:AdjustSpeed(1) -- unfreeze, or the swing never plays
			local throwAt = if win then (win.throwAt or win.to) else nil
			if throwAt and track.IsPlaying and track.TimePosition < throwAt then
				track.TimePosition = throwAt
			end
		end,
		stop = function(fade: number?)
			done = true
			track:Stop(fade or 0)
		end,
	}
end

return DriverActionTrack
