--!strict
--@title: AdminActions
--[[@description:
	Server authority for the admin "chaos" panel. One remote, one gate:
	the client fires AdminActionRequest(payload) and we re-check
	AdminAuth.isAdmin before doing ANYTHING — the panel is a dumb sender,
	all trust lives here.

	Two families of action:
	  * ABILITY forcing — routed to AbilityService.forceActivate, which
	    reuses the real activation surfaces so a forced Jump/Mini/Giant is
	    authentic (see that module).
	  * DIRECT effects — speed/slow/freeze/launch/teleport/swap/shuffle/
	    scramble, applied straight through the shared Effects channel
	    (server-stamped attributes that replicate, consumed on each victim's
	    own integrator tick — the same path traps and abilities use).

	The teleport-family (bring/go/swap/shuffle/scramble) leans on
	Effects.teleport, the driver-authoritative hard place-swap FreakyFriday
	uses: it zeroes momentum and the victim's OWN client applies it, so the
	move actually sticks instead of being a cosmetic CFrame the integrator
	overwrites.

	payload shape (all validated, never trusted):
	  {
	    action   = "ability"|"combo"|"speed"|"slow"|"freeze"|"launch"
	             | "scramble"|"reset"|"bringToMe"|"goTo"|"swap"|"shuffle",
	    target   = <UserId number> | "all",   -- ignored by "shuffle"
	    intensity= 1|2|3,                      -- Mild / Wild / Insane
	    abilityId= <string>,                   -- action=="ability"
	    seq      = { <string>, ... },          -- action=="combo"
	  }
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local AdminAuth = require(ServerScriptService.Services.AdminAuth)
local AbilityService = require(ServerScriptService.Services.AbilityService)
local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)
local Effects = require(ReplicatedStorage.Shared.Abilities.Util.Effects)
local Karts = require(ReplicatedStorage.Shared.Abilities.Util.Karts)

local AdminActions = {}

-- Intensity-indexed tuning ([1]=Mild, [2]=Wild, [3]=Insane). The CLIENT only
-- sends an intensity level; the actual magnitudes live here so they can't be
-- spoofed into something absurd, and so all balancing is one table.
local T = {
	speed = { mag = { 22, 46, 82 }, dur = { 5, 9, 14 } },
	slow = { factor = { 0.5, 0.28, 0.1 }, dur = { 4, 7, 11 } },
	freeze = { dur = { 2.5, 4.5, 7 } },
	launch = {
		out = { 35, 60, 90 },
		up = { 75, 115, 155 },
		spin = { math.rad(220), math.rad(420), math.rad(760) },
		spinDur = { 1.3, 1.9, 2.6 },
	},
	scramble = { pulses = { 3, 6, 10 }, interval = 0.34, base = 26, growth = 16, up = 7 },
}
local COMBO_STAGGER = 0.2
local TP_LIFT = Vector3.new(0, 3, 0) -- nudge teleport targets off the floor so they don't clip in

local function ensureRemote(name: string): RemoteEvent
	local folder = ReplicatedStorage:FindFirstChild("Events")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "Events"
		folder.Parent = ReplicatedStorage
	end
	local r = folder:FindFirstChild(name)
	if r and r:IsA("RemoteEvent") then return r end
	local fresh = Instance.new("RemoteEvent")
	fresh.Name = name
	fresh.Parent = folder
	return fresh
end

-- Admin omnipotence: strip any active immunity so hostile effects always land
-- (Effects.slow/fling/etc. silently no-op on an immune kart). Cosmetic-only
-- consequence: a popped Shield won't play its break VFX — acceptable for a
-- chaos tool that's meant to always work.
local function bypassImmunity(kart: Model)
	kart:SetAttribute("ShieldActive", nil)
	Effects.clearImmunity(kart)
end

-- The kart's flat (XZ) visual forward. Karts author their mesh so forward is
-- -RightVector (same derivation the Magnetizer Pull uses); fall back to +Z.
local function flatForward(body: BasePart): Vector3
	local fwd = -body.CFrame.RightVector
	local flat = Vector3.new(fwd.X, 0, fwd.Z)
	return if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(0, 0, 1)
end

-- God-mode roster: userIds whose karts we keep immune. We re-stamp on a loop
-- because immunity is a timed window (and a fresh kart after respawn loses it).
local godUsers: { [number]: boolean } = {}
local GOD_REFRESH = 3 -- seconds; immunity stamped a bit longer so it never lapses

-- ── per-kart direct effects ───────────────────────────────────────────────

-- amount (optional) is an explicit top-speed bonus in studs/sec from the panel's
-- number box; when absent we fall back to the intensity-tier magnitude.
local function doSpeed(kart: Model, i: number, amount: number?)
	local mag = if amount then math.clamp(amount, 0, 400) else T.speed.mag[i]
	Effects.boost(kart, mag, T.speed.dur[i])
end

local function doSlow(kart: Model, i: number)
	bypassImmunity(kart)
	Effects.slow(kart, T.slow.factor[i], T.slow.dur[i])
end

local function doFreeze(kart: Model, i: number)
	bypassImmunity(kart)
	local dur = T.freeze.dur[i]
	-- slow*0 pins forward velocity to zero every tick; stun suppresses input —
	-- together a hard freeze that still self-clears on the deadline.
	Effects.slow(kart, 0, dur)
	Effects.stun(kart, dur)
end

-- amount (optional) is an explicit upward launch velocity from the number box;
-- the outward shove scales with it so a bigger number throws them harder + higher.
local function doLaunch(kart: Model, i: number, amount: number?)
	bypassImmunity(kart)
	local up = if amount then math.clamp(amount, 20, 400) else T.launch.up[i]
	local out = if amount then up * 0.6 else T.launch.out[i]
	local ang = math.random() * math.pi * 2
	local dir = Vector3.new(math.cos(ang), 0, math.sin(ang))
	Effects.fling(kart, dir, out, up)
	Effects.tumble(kart, T.launch.spin[i], T.launch.spinDur[i])
end

-- TP spam: bounce the target around, each pulse flung FURTHER than the last
-- ("more and more"). Re-reads the body each pulse since it just moved.
local function doScramble(kart: Model, i: number)
	local pulses = T.scramble.pulses[i]
	for p = 0, pulses - 1 do
		task.delay(p * T.scramble.interval, function()
			if not kart.Parent then return end
			local body = Karts.getBody(kart)
			if not body then return end
			local ang = math.random() * math.pi * 2
			local dist = T.scramble.base + T.scramble.growth * p
			local off = Vector3.new(math.cos(ang) * dist, T.scramble.up, math.sin(ang) * dist)
			Effects.teleport(kart, body.Position + off)
		end)
	end
end

-- ── teleport-family (needs the admin's own kart as a reference point) ──────

local function doBringToMe(adminKart: Model, kart: Model)
	local adminBody = Karts.getBody(adminKart)
	local body = Karts.getBody(kart)
	if not (adminBody and body) then return end
	local pos = adminBody.Position + flatForward(adminBody) * 14 + TP_LIFT
	Effects.teleport(kart, pos)
end

local function doGoTo(adminKart: Model, targetKart: Model)
	local adminBody = Karts.getBody(adminKart)
	local body = Karts.getBody(targetKart)
	if not (adminBody and body) then return end
	local pos = body.Position + flatForward(body) * 14 + TP_LIFT
	Effects.teleport(adminKart, pos)
end

local function doSwap(adminKart: Model, targetKart: Model)
	local adminBody = Karts.getBody(adminKart)
	local body = Karts.getBody(targetKart)
	if not (adminBody and body) then return end
	local aPos, tPos = adminBody.Position, body.Position
	Effects.teleport(adminKart, tPos + TP_LIFT)
	Effects.teleport(targetKart, aPos + TP_LIFT)
end

-- Switch-places chaos: randomly permute every kart's position. Fisher-Yates on
-- the snapshot of positions, then each kart lands on someone else's old spot.
local function doShuffle()
	local karts: { Model } = {}
	local positions: { Vector3 } = {}
	for _, p in Players:GetPlayers() do
		local kart = Karts.findByOwner(p.UserId)
		local body = Karts.getBody(kart)
		if kart and body then
			table.insert(karts, kart)
			table.insert(positions, body.Position)
		end
	end
	if #karts < 2 then return end
	for n = #positions, 2, -1 do
		local m = math.random(n)
		positions[n], positions[m] = positions[m], positions[n]
	end
	for idx, kart in karts do
		Effects.teleport(kart, positions[idx] + TP_LIFT)
	end
end

-- ── dispatch ──────────────────────────────────────────────────────────────

local function resolveTargets(target: any): { number }
	if target == "all" then
		local ids: { number } = {}
		for _, p in Players:GetPlayers() do
			table.insert(ids, p.UserId)
		end
		return ids
	elseif type(target) == "number" then
		return { target }
	end
	return {}
end

-- Actions that are buffs / neutral: when fired at EVERYONE they SHOULD include
-- the admin too (so "Speed Hack → EVERYONE" speeds you up in a solo test, which
-- is the #1 thing that looked broken). Hostile actions still skip the caller on
-- EVERYONE so a "Freeze all" doesn't brick the admin — but explicitly selecting
-- your own name always applies to you (handy for solo testing).
local SELF_OK_ON_ALL: { [string]: boolean } = {
	speed = true,
	reset = true,
	god = true,
}

local function isOffensiveAbility(abilityId: string): boolean
	local shape = AbilityConfigs.shapeOf(abilityId)
	return shape == "nearest" or shape == "aoe"
end

-- Route an ability force-cast by its target SHAPE so "apply ability to victim"
-- lands on the victim:
--   * offensive (nearest/aoe): cast FROM the admin with the victim as the
--     explicit forced target (Karts.resolveOffensive hits them directly).
--   * self/trap: the victim becomes the caster (buff lands on them / trap drops
--     on/behind them) — unchanged from before.
-- Returns whether the cast actually landed (false = no-target/refused).
local function castAbilityOn(adminId: number, victimUid: number, abilityId: string): boolean
	-- No spawned kart for the victim → nothing can land (forceActivate skips
	-- CanActivate for an explicit forced victim, so guard it here so the panel
	-- reports an honest miss instead of a false green "hit").
	if not Karts.findByOwner(victimUid) then
		return false
	end
	if isOffensiveAbility(abilityId) then
		return (AbilityService.forceActivate(adminId, abilityId, { forcedVictimId = victimUid }))
	end
	return (AbilityService.forceActivate(victimUid, abilityId))
end

-- dispatch returns a short human summary which the server relays back to the
-- admin (AdminActionResult). An optional 2nd return = "did it land" (false =>
-- the panel renders the status red instead of green).
local function dispatch(player: Player, payload: any): (string, boolean?)
	if type(payload) ~= "table" then return "bad payload" end
	local action = payload.action
	if type(action) ~= "string" then return "bad action" end
	local i = 1
	if type(payload.intensity) == "number" then
		i = math.clamp(math.floor(payload.intensity), 1, 3)
	end
	local amount: number? = if type(payload.amount) == "number" then payload.amount else nil
	local adminKart = Karts.findByOwner(player.UserId)

	if action == "announce" then
		local text = payload.text
		if type(text) ~= "string" or #text == 0 then return "empty message" end
		text = string.sub(text, 1, 200)
		ensureRemote("AdminAnnounce"):FireAllClients(player.DisplayName, text)
		return "📢 announced to everyone"
	elseif action == "ability" then
		local abilityId = payload.abilityId
		if type(abilityId) ~= "string" or not AbilityConfigs.exists(abilityId) then
			return "unknown ability", false
		end
		-- Offensive on EVERYONE: don't catch the admin in their own cast.
		local skipSelfOff = payload.target == "all" and isOffensiveAbility(abilityId)
		local hit, miss = 0, 0
		for _, uid in resolveTargets(payload.target) do
			if not (skipSelfOff and uid == player.UserId) then
				if castAbilityOn(player.UserId, uid, abilityId) then
					hit += 1
				else
					miss += 1
				end
			end
		end
		if hit == 0 then
			return string.format("⚡ %s → no target", abilityId), false
		elseif miss > 0 then
			return string.format("⚡ %s → %d hit / %d no-target", abilityId, hit, miss), true
		end
		return string.format("⚡ %s → %d", abilityId, hit), true
	elseif action == "combo" then
		if type(payload.seq) ~= "table" then return "bad combo", false end
		local targets = resolveTargets(payload.target)
		for step, abilityId in ipairs(payload.seq) do
			if type(abilityId) == "string" and AbilityConfigs.exists(abilityId) then
				local skipSelfOff = payload.target == "all" and isOffensiveAbility(abilityId)
				task.delay((step - 1) * COMBO_STAGGER, function()
					for _, uid in targets do
						if not (skipSelfOff and uid == player.UserId) then
							castAbilityOn(player.UserId, uid, abilityId)
						end
					end
				end)
			end
		end
		return string.format("🌀 combo → %d", #targets)
	elseif action == "shuffle" then
		doShuffle()
		return "🎲 shuffled everyone"
	elseif action == "swap" then
		if adminKart and type(payload.target) == "number" then
			local tk = Karts.findByOwner(payload.target)
			if tk and tk ~= adminKart then
				doSwap(adminKart, tk)
				return "🔀 swapped places"
			end
		end
		return "swap needs a player target + your kart"
	elseif action == "goTo" then
		if adminKart and type(payload.target) == "number" then
			local tk = Karts.findByOwner(payload.target)
			if tk and tk ~= adminKart then
				doGoTo(adminKart, tk)
				return "🏃 teleported to them"
			end
		end
		return "go-to needs a player target + your kart"
	end

	-- per-target actions
	local skipSelf = payload.target == "all" and not SELF_OK_ON_ALL[action]
	local applied = 0
	for _, uid in resolveTargets(payload.target) do
		if skipSelf and uid == player.UserId then continue end
		local kart = Karts.findByOwner(uid)
		if kart then
			if action == "bringToMe" then
				if adminKart and kart ~= adminKart then doBringToMe(adminKart, kart); applied += 1 end
			elseif action == "speed" then
				doSpeed(kart, i, amount); applied += 1
			elseif action == "slow" then
				doSlow(kart, i); applied += 1
			elseif action == "freeze" then
				doFreeze(kart, i); applied += 1
			elseif action == "launch" then
				doLaunch(kart, i, amount); applied += 1
			elseif action == "scramble" then
				doScramble(kart, i); applied += 1
			elseif action == "reset" then
				Effects.clear(kart)
				godUsers[uid] = nil
				Effects.clearImmunity(kart)
				applied += 1
			elseif action == "god" then
				if payload.on == false then
					godUsers[uid] = nil
					Effects.clearImmunity(kart)
				else
					godUsers[uid] = true
					Effects.grantImmunity(kart, GOD_REFRESH + 1)
				end
				applied += 1
			end
		end
	end
	if action == "god" then
		return string.format("🛡 God %s → %d", (if payload.on == false then "OFF" else "ON"), applied)
	end
	return string.format("applied to %d kart(s)", applied)
end

function AdminActions:Init() end

function AdminActions:Start()
	local remote = ensureRemote("AdminActionRequest")
	local result = ensureRemote("AdminActionResult")
	ensureRemote("AdminAnnounce")

	remote.OnServerEvent:Connect(function(player, payload)
		if not AdminAuth.isAdmin(player) then return end
		local ok, summary, landed = pcall(dispatch, player, payload)
		if ok then
			-- landed defaults to true (nil) for actions that don't report it;
			-- a branch returning false (e.g. an ability that hit no target)
			-- renders the admin's status line red instead of green.
			result:FireClient(player, tostring(summary), landed ~= false)
		else
			warn(string.format("[AdminActions] dispatch errored: %s", tostring(summary)))
			result:FireClient(player, "errored — see server log", false)
		end
	end)

	-- God-mode keep-alive: immunity is a timed window and a respawned kart loses
	-- it, so re-stamp every GOD_REFRESH seconds for everyone still flagged.
	task.spawn(function()
		while true do
			task.wait(GOD_REFRESH)
			for uid in godUsers do
				local kart = Karts.findByOwner(uid)
				if kart then
					Effects.grantImmunity(kart, GOD_REFRESH + 1)
				end
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(p)
		godUsers[p.UserId] = nil
	end)
end

return AdminActions
