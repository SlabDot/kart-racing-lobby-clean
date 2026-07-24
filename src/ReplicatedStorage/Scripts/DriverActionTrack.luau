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
function DriverActionTrack.start(track: AnimationTrack, action: string, fadeSec: number?): Control
	local win = DriverActionConfig.holdWindowFor(action)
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
			if win and track.IsPlaying and track.TimePosition < win.to then
				track.TimePosition = win.to
			end
		end,
		stop = function(fade: number?)
			done = true
			track:Stop(fade or 0)
		end,
	}
end

return DriverActionTrack
