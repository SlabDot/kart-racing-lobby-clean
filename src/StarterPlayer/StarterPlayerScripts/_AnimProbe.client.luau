--!nonstrict
--@title: _AnimProbe
--[[@description:
	Boot-time animation report, for the failure that only shows on a published server: an asset that is
	pending moderation, or owned by an account other than the place's creator, still LoadAnimation()s
	and Play()s without erroring — it just never resolves a Length, so the rig sits in its default pose
	and nothing is logged. It loads fine in Studio for the uploader, which is why this has to be read
	from a live server, on the account that is actually broken.

	Off unless the workspace attribute `Kart_AnimProbe` is true. Set it on the live server, rejoin, and
	read one block per client covering every Animation in ReplicatedStorage (F9 -> Client).
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Log = require(ReplicatedStorage.Scripts.Log)

local TIMEOUT = 12 -- generous: a cold asset fetch on a slow client is not a failure
local TAG = "[AnimProbe]"

local player = Players.LocalPlayer

-- There is no API for "is this asset still in review", but there IS one for who owns it — so the two
-- causes separate by elimination. Roblox authorises playback against the PLACE's owner: a clip owned by
-- anyone else can never play for anyone, while a correctly-owned clip that still won't load is waiting
-- on moderation. Only asked for the ones that actually failed.
local function verdict(id: string): string
	local n = tonumber(string.match(id, "%d+"))
	if not n then
		return "malformed AnimationId"
	end
	local ok, info = pcall(function()
		return MarketplaceService:GetProductInfo(n, Enum.InfoType.Asset)
	end)
	if not (ok and info and info.Creator) then
		return `owner lookup failed ({tostring(info)}) — asset may be deleted or private`
	end
	local c = info.Creator
	local placeType = if game.CreatorType == Enum.CreatorType.Group then "Group" else "User"
	if tostring(c.CreatorType) == placeType and c.CreatorTargetId == game.CreatorId then
		return `PENDING MODERATION — owner is correct ({placeType} {game.CreatorId})`
	end
	return `WRONG OWNER — {c.CreatorType} {c.CreatorTargetId} "{c.Name}", place is owned by {placeType} {game.CreatorId}`
end

local function pathOf(a: Instance): string
	local parent = a.Parent
	local grand = parent and parent.Parent
	local prefix = if grand and grand ~= ReplicatedStorage then `{grand.Name}.` else ""
	return `{prefix}{parent and parent.Name or "?"}.{a.Name}`
end

task.spawn(function()
	-- Opt-in on its OWN workspace attribute (Kart_AnimProbe), not on LogVerbose: this loads every
	-- Animation in ReplicatedStorage on the join frame and then asks the web for the owner of each one
	-- that failed, which is a couple of hundred requests competing with the loading screen's own
	-- PreloadAsync. LogVerbose is left on for days at a time; this must be armed deliberately.
	if workspace:GetAttribute("Kart_AnimProbe") ~= true then
		return
	end
	local anims: { Animation } = {}
	for _, d in ReplicatedStorage:GetDescendants() do
		if d:IsA("Animation") and d.AnimationId ~= "" then
			table.insert(anims, d)
		end
	end
	if #anims == 0 then
		warn(`{TAG} no Animation instances found under ReplicatedStorage`)
		return
	end

	local holder = Instance.new("AnimationController")
	local animator = Instance.new("Animator")
	animator.Parent = holder
	holder.Parent = script

	-- Every clip is asked for at once so the whole set resolves in one fetch window rather than
	-- TIMEOUT seconds each.
	local tracks: { { label: string, id: string, track: AnimationTrack? } } = {}
	for _, a in anims do
		local ok, t = pcall(function()
			return animator:LoadAnimation(a)
		end)
		table.insert(tracks, { label = pathOf(a), id = a.AnimationId, track = if ok then t else nil })
	end

	local deadline = os.clock() + TIMEOUT
	repeat
		local pending = 0
		for _, e in tracks do
			if e.track and e.track.Length <= 0 then
				pending += 1
			end
		end
		if pending == 0 then
			break
		end
		task.wait(0.25)
	until os.clock() >= deadline

	local bad, good = {}, 0
	for _, e in tracks do
		if e.track and e.track.Length > 0 then
			good += 1
		else
			table.insert(bad, e)
		end
	end

	Log.print(`{TAG} ===== {player.Name} ({player.UserId}) — {good}/{#tracks} animations playable =====`)
	if #bad == 0 then
		Log.print(`{TAG} all clear: every animation resolved on this client`)
	else
		warn(`{TAG} {#bad} UNPLAYABLE on this client:`)
		table.sort(bad, function(x, y)
			return x.label < y.label
		end)
		for _, e in bad do
			warn(`{TAG}   {e.label}  {e.id}  ->  {verdict(e.id)}`)
		end
	end
	Log.print(`{TAG} ===== end =====`)

	holder:Destroy()
end)
