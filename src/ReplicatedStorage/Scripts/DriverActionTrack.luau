--!strict
--@title: DriverActionTrack
--[[@description:
	Client helper for driver arm-overlay AnimationTracks: hold the driver frozen in an action's
	"prop in hand" pose until release() plays the swing. One implementation for the in-race
	DriverAnimator and the garage PreviewKit, so the hold semantics can't diverge.

	Two shapes, picked by whether the kart's grip style has an authored arm-only hold clip
	(DriverActionConfig.HoldClips):
	  with one     — the hold clip poses ONLY the throwing arm, so the driver keeps steering
	                 underneath; release crossfades to the full clip at throwAt.
	  without one  — the full clip freezes on `hold`. Right arm pose, but the upper body freezes too.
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

-- TimePosition and Length both read 0 until the clip streams in, so a single seek can be swallowed
-- and leave the driver parked on the clip's first frame instead of the hold pose. Re-assert until
-- the track reports a length.
local function freezeAt(track: AnimationTrack, at: number, cancelled: () -> boolean)
	task.spawn(function()
		local deadline = os.clock() + 3
		while not cancelled() and os.clock() < deadline do
			track.TimePosition = at
			track:AdjustSpeed(0)
			if track.Length > 0 then
				return
			end
			task.wait()
		end
	end)
end

-- Same streaming caveat as freezeAt, but the clip has to keep running: re-seek only while Length
-- still reads 0, so a swallowed seek can't drop the driver back to the start of the raise.
local function playFrom(track: AnimationTrack, at: number, fade: number)
	track:Play(fade)
	track.TimePosition = at
	track:AdjustSpeed(1)
	task.spawn(function()
		local deadline = os.clock() + 0.5
		while track.Length <= 0 and track.IsPlaying and os.clock() < deadline do
			track.TimePosition = at
			task.wait()
		end
	end)
end

-- `holdTrack` is the arm-only clip; pass nil to freeze `track` itself. Nothing loops in either case —
-- a rewind is a hard cut with no blend, and the arm twitched once per cycle however tight the window.
function DriverActionTrack.start(
	track: AnimationTrack,
	action: string,
	fadeSec: number?,
	gripStyle: string?,
	holdTrack: AnimationTrack?
): Control
	local win = DriverActionConfig.holdWindowFor(action, gripStyle :: any)
	local fade = fadeSec or 0.1
	local done = false
	local function cancelled()
		return done
	end

	track:Stop(0)
	track.Looped = false

	if holdTrack then
		holdTrack:Stop(0)
		holdTrack.Looped = false
		holdTrack.Priority = track.Priority
		holdTrack:Play(fade)
		freezeAt(holdTrack, 0, cancelled)
	else
		track:Play(fade)
		freezeAt(track, if win then win.hold else 0, cancelled)
	end

	return {
		release = function()
			if done then
				return
			end
			done = true
			-- throwAt, not the hold frame: the swing starts well after the pose the driver sits in.
			local throwAt = if win then win.throwAt else 0
			if holdTrack then
				playFrom(track, throwAt, fade)
				holdTrack:Stop(fade)
			else
				track:AdjustSpeed(1) -- unfreeze, or the swing never plays
				if track.IsPlaying and track.TimePosition < throwAt then
					track.TimePosition = throwAt
				end
			end
		end,
		stop = function(f: number?)
			done = true
			track:Stop(f or 0)
			if holdTrack then
				holdTrack:Stop(f or 0)
			end
		end,
	}
end

return DriverActionTrack
