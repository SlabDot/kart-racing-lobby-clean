--!strict
--@title: Abilities.Util.Scale
--[[
	Helpers for "shrink / grow the kart" style abilities (Mini Mode is
	the canonical user). Solves two recurring problems:

	  1. Capturing the model's TRUE original scale even if a previous
	     activation left it mid-shrunk. captureOriginal persists the
	     first-seen value on a model attribute so re-activations don't
	     read 0.55 and think that's full size.

	  2. Letting a newer activation cleanly supersede an in-flight one.
	     Each activation bumps a token; restore tasks check the token
	     before un-shrinking, so only the latest fires.

	Plus a smooth ScaleTo tween so transformations don't snap.
]]

local RunService = game:GetService("RunService")

local Scale = {}

-- Shared keys so EVERY scale ability (MiniMode, GiantMode, future ones) reads
-- the SAME true original and shares ONE supersession token. With per-ability
-- keys, casting GiantMode while MiniMode is mid-transform made Giant capture the
-- shrunk 0.55 as "original" and restore to it — the kart got stuck at the wrong
-- size permanently, and the poisoned attribute corrupted all later casts. One
-- shared key means captureOriginal always returns the real original and a newer
-- cast's token cleanly supersedes the older ability's in-flight restore.
Scale.ORIG_ATTR = "Kart_OrigScale"
Scale.TOKEN_ATTR = "Kart_ScaleToken"

-- Reads the model's true original scale, persisting it on attribute
-- `attr` the first time we see this model. Subsequent calls return the
-- stored value — never the currently-scaled value.
function Scale.captureOriginal(model: Model, attr: string): number
	local stored = model:GetAttribute(attr)
	if typeof(stored) == "number" then return stored end
	local current = model:GetScale()
	model:SetAttribute(attr, current)
	return current
end

-- Bump the activation token on `attr` and return the new value. Restore
-- tasks that captured an earlier token should compare via
-- `tokenStillCurrent` before running.
function Scale.nextToken(model: Model, attr: string): number
	local current = model:GetAttribute(attr)
	local t = (typeof(current) == "number" and current or 0) + 1
	model:SetAttribute(attr, t)
	return t
end

function Scale.tokenStillCurrent(model: Model, attr: string, token: number): boolean
	return model:GetAttribute(attr) == token
end

-- Smoothly lerp Model:ScaleTo from `from` to `to` over `duration`
-- seconds. Yields the calling coroutine. Bails out if the model loses
-- its PrimaryPart (despawn / respawn) mid-tween.
function Scale.tween(model: Model, from: number, to: number, duration: number)
	if not model.PrimaryPart then return end
	local startT = os.clock()
	while true do
		if not model.Parent or not model.PrimaryPart then return end
		local t = (os.clock() - startT) / duration
		if t >= 1 then break end
		model:ScaleTo(from + (to - from) * t)
		RunService.Heartbeat:Wait()
	end
	if model.Parent and model.PrimaryPart then
		model:ScaleTo(to)
	end
end

return Scale
