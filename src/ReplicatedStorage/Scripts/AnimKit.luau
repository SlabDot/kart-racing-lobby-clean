--!strict
--@title: AnimKit
--[[@description:
	Ownership for AnimationTracks. A stopped track is still a live child of its Animator, and an
	Animator that outlives what it was animating -- the lobby character, a garage mannequin -- collects
	them until the engine's 64-track cap swallows every animation that player owns.

	`book` holds a set of tracks for one Animator and frees them together; `drop` frees one.
]]

local AnimKit = {}

export type Book = {
	load: (idOrAnim: string | Animation) -> AnimationTrack?,
	release: (fade: number?) -> (),
}

-- Past this many tracks alive on one Animator, something is not releasing. Named while it is still
-- fixable: at 64 the engine refuses every further Play with no clue which module ate the budget.
local WARN_AT = 40

local live: { [Animator]: number? } = {}
local warned: { [Animator]: boolean? } = {}

--- Stop and then free one track. THE ORDER AND THE WAIT ARE THE POINT: a track destroyed while it is
--- playing (or mid-fade) leaves its pose applied to the joints and drops out of
--- GetPlayingAnimationTracks, so nothing downstream can ever clear it.
function AnimKit.drop(track: AnimationTrack?, fade: number?, alsoDestroy: Instance?)
	if not track then
		return
	end
	local t = track :: AnimationTrack
	local f = fade or 0
	t:Stop(f)
	local function finish()
		t:Destroy()
		if alsoDestroy then
			alsoDestroy:Destroy()
		end
	end
	if f > 0 then
		task.delay(f, finish)
	else
		finish()
	end
end

--- Tracks for one Animator, freed together. `load` takes a raw asset id as readily as an Animation,
--- and owns the Animation instance it builds for one. Returns nil rather than throwing: an id that is
--- unpublished or not owned by this place is a content problem, not a caller bug.
function AnimKit.book(animator: Animator?): Book
	local owned: { AnimationTrack } = {}
	-- Parallel to `owned`: the Animation we built for a raw id, or nil for one the caller passed in and
	-- still owns (a shared Animation under ReplicatedStorage is reused by every rig).
	local built: { [number]: Instance } = {}

	local function load(idOrAnim: string | Animation): AnimationTrack?
		if not animator then
			return nil
		end
		local a = animator :: Animator
		local anim: Animation
		local mine = false
		if typeof(idOrAnim) == "Instance" then
			anim = idOrAnim :: Animation
		else
			anim = Instance.new("Animation")
			anim.AnimationId = idOrAnim :: string
			mine = true
		end
		local ok, track = pcall(function()
			return a:LoadAnimation(anim)
		end)
		if not ok or not track then
			if mine then
				anim:Destroy()
			end
			return nil
		end
		table.insert(owned, track)
		if mine then
			built[#owned] = anim
		end
		local n = (live[a] or 0) + 1
		live[a] = n
		if n >= WARN_AT and not warned[a] then
			warned[a] = true
			warn(`[AnimKit] {n} tracks alive on {a:GetFullName()} - something is loading without releasing; the engine refuses everything past 64`)
		end
		return track
	end

	local function release(fade: number?)
		for i, t in owned do
			AnimKit.drop(t, fade, built[i])
		end
		if animator then
			local a = animator :: Animator
			local n = (live[a] or #owned) - #owned
			live[a] = if n > 0 then n else nil
			if n <= 0 then
				warned[a] = nil
			end
		end
		table.clear(owned)
		table.clear(built)
	end

	return { load = load, release = release }
end

--- The Animator under a character/rig model or its Humanoid. Builds one only for a Humanoid that has
--- none: on a model we would be guessing at a rig that never meant to animate.
function AnimKit.animatorOf(source: Instance?): Animator?
	if not source then
		return nil
	end
	if source:IsA("Animator") then
		return source
	end
	local hum = if source:IsA("Humanoid") then source else source:FindFirstChildOfClass("Humanoid")
	if not hum then
		return nil
	end
	local existing = hum:FindFirstChildOfClass("Animator")
	if existing then
		return existing
	end
	local animator = Instance.new("Animator")
	animator.Parent = hum
	return animator
end

return AnimKit
