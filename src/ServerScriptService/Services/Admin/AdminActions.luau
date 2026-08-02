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
	    kind, id, qty                          -- action=="gift"  (see AdminGifts)
	    roleId   = <string>?,                  -- action=="role"  (nil clears; see RoleService)
	    hidden   = <boolean>?,                 -- action=="roleHide" (nil toggles)
	    op, team = <string>, 1|2,              -- action=="football" (see footballOp)
	    op, forceWinner = <string>, <bool>?,   -- action=="round"    (see roundOp; winner = target)
	    mode     = "day"|"night"|"auto",       -- action=="lighting" (server-wide; ignores target)
	  }
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local AdminAuth = require(script.Parent.AdminAuth)
local Import = require(script:FindFirstAncestor("Services").Import)
local AbilityService = Import("AbilityService")
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local KartFly = require(ReplicatedStorage.Scripts.Abilities.Util.KartFly)
local SlotConfig = require(ReplicatedStorage.Scripts.Abilities.Util.AbilitySlotConfig)
local KartService = require(ServerScriptService.Services.KartService.Main)
local DataService = Import("DataService")
local AdminRocketRain = require(script.Parent.AdminRocketRain)
local AdminMothership = require(script.Parent.AdminMothership)
local AdminVehicleSwap = require(script.Parent.AdminVehicleSwap)
local AdminGifts = require(script.Parent.AdminGifts)
local RoleService = require(script.Parent.RoleService)
local Sabotage = require(script.Parent.AdminVehicleSabotage)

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
local BOMB = {
	radius = { 60, 95, 140 },   -- super-large blast radius (studs)
	out = { 95, 150, 210 },     -- outward knockback -- harder than a normal bomb
	up = { 90, 130, 185 },
	spin = { math.rad(540), math.rad(720), math.rad(900) },
}
-- Lobby day/night override, read by the client LightingController. An ATTRIBUTE rather than a remote so
-- a player joining mid-override still picks it up; nil hands the lobby back to the timed cycle.
local LOBBY_LIGHTING_ATTR = "LobbyLighting"

local BOMB_BEHIND = 20 -- studs the charge drops behind the admin kart
local BOMB_FUSE = 1.0  -- seconds of fuse before it blows
local COMBO_STAGGER = 0.2
-- `seq` is client-supplied and AdminAuth passes every Studio session, so cap the fan-out.
local MAX_COMBO_STEPS = 12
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
-- Takes the MODEL and reads the provider CFrame, never Body.CFrame: the server stopped writing the
-- anchored Body per tick (KartService/Net/Inbound gates it behind Kart_ServerWriteBody, default
-- off), so a Body transform read server-side is frozen at the pose the kart spawned in.
local function flatForward(kart: Model): Vector3
	local cf = Karts.getCFrame(kart)
	local fwd = if cf then -cf.RightVector else Vector3.new(0, 0, 1)
	local flat = Vector3.new(fwd.X, 0, fwd.Z)
	return if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(0, 0, 1)
end

-- God-mode roster: userIds whose karts we keep immune. We re-stamp on a loop
-- because immunity is a timed window (and a fresh kart after respawn loses it).
local godUsers: { [number]: boolean } = {}
local speedUsers: { [number]: number } = {} -- uid -> persistent top-speed bonus (admin speed-max)
local flyUsers: { [number]: number } = {} -- uid -> persistent fly speed (admin fly mode)
local FLY_DEFAULT_SPEED = 90
local GOD_REFRESH = 3 -- seconds; immunity stamped a bit longer so it never lapses
local SABOTAGE_DUR = GOD_REFRESH + 1 -- wheelless immobilise stamp; outlasts one loop tick

-- ── per-kart direct effects ───────────────────────────────────────────────

-- Persistent top-speed bonus: amount (studs/sec) sets the MAX and HOLDS it (registered
-- in speedUsers, re-stamped by the keep-alive loop) until Reset, instead of fading.
local function doSpeed(kart: Model, uid: number, i: number, amount: number?)
	local mag = if amount then math.clamp(amount, 0, 800) else T.speed.mag[i]
	speedUsers[uid] = mag
	Effects.boost(kart, mag, GOD_REFRESH + 1)
end

-- Persistent FLY: register the kart in flyUsers (re-stamped by the keep-alive loop)
-- and stamp the Fly effect window. Disables gravity/ground-snap and lets the OWNER
-- fly with WASD + Space/Shift at `speed` studs/sec (see KartFly). Held until Reset.
local function doFly(kart: Model, uid: number, amount: number?)
	local speed = if amount then math.clamp(amount, 0, KartFly.MAX_SPEED) else FLY_DEFAULT_SPEED
	flyUsers[uid] = speed
	KartFly.start(kart, speed, GOD_REFRESH + 1)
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
			local pos = Karts.getPos(kart)
			if not pos then return end
			local ang = math.random() * math.pi * 2
			local dist = T.scramble.base + T.scramble.growth * p
			local off = Vector3.new(math.cos(ang) * dist, T.scramble.up, math.sin(ang) * dist)
			Effects.teleport(kart, pos + off)
		end)
	end
end

-- ── giant bomb (admin drops a huge AoE charge behind their kart) ─────────

-- Drops a fused bomb a few studs BEHIND the admin; on detonation it flings every
-- OTHER kart inside a big radius outward (stronger near the centre) -- bigger radius
-- and harder knockback than any normal ability bomb. Skips the admin so a "behind me"
-- charge clears chasers without launching the caster.
local function doBomb(adminKart: Model, adminId: number, i: number)
	local adminPos = Karts.getPos(adminKart)
	if not adminPos then return end
	local center = adminPos - flatForward(adminKart) * BOMB_BEHIND + Vector3.new(0, 2, 0)
	local radius, out, up, spin = BOMB.radius[i], BOMB.out[i], BOMB.up[i], BOMB.spin[i]

	local bomb = Instance.new("Part")
	bomb.Shape = Enum.PartType.Ball
	bomb.Size = Vector3.new(7, 7, 7)
	bomb.Color = Color3.fromRGB(22, 22, 26)
	bomb.Material = Enum.Material.Metal
	bomb.Anchored = true
	bomb.CanCollide = false
	bomb.CanQuery = false
	bomb.CanTouch = false
	bomb.CFrame = CFrame.new(center)
	bomb.Parent = workspace
	local glow = Instance.new("PointLight")
	glow.Color = Color3.fromRGB(255, 90, 40)
	glow.Range = 30
	glow.Brightness = 5
	glow.Parent = bomb
	TweenService:Create(bomb, TweenInfo.new(BOMB_FUSE, Enum.EasingStyle.Quad), { Size = Vector3.new(12, 12, 12) }):Play()
	Debris:AddItem(bomb, BOMB_FUSE + 0.15)

	task.delay(BOMB_FUSE, function()
		local boom = Instance.new("Part")
		boom.Shape = Enum.PartType.Ball
		boom.Size = Vector3.new(8, 8, 8)
		boom.Color = Color3.fromRGB(255, 170, 60)
		boom.Material = Enum.Material.Neon
		boom.Transparency = 0.05
		boom.Anchored = true
		boom.CanCollide = false
		boom.CanQuery = false
		boom.CanTouch = false
		boom.CFrame = CFrame.new(center)
		boom.Parent = workspace
		TweenService:Create(boom, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Size = Vector3.new(radius * 2, radius * 2, radius * 2),
			Transparency = 1,
		}):Play()
		Debris:AddItem(boom, 0.5)

		for _, p in Players:GetPlayers() do
			if p.UserId == adminId then continue end
			local kart = Karts.findByOwner(p.UserId)
			local pos = Karts.getPos(kart)
			if kart and pos then
				local flat = Vector3.new(pos.X - center.X, 0, pos.Z - center.Z)
				local dist = flat.Magnitude
				if dist <= radius then
					bypassImmunity(kart)
					local dir = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(1, 0, 0)
					local fall = 0.45 + 0.55 * (1 - dist / radius)
					Effects.fling(kart, dir, out * fall, up * fall)
					Effects.tumble(kart, spin, 2.0)
				end
			end
		end
	end)
end

-- ── teleport-family (needs the admin's own kart as a reference point) ──────

local function doBringToMe(adminKart: Model, kart: Model)
	local adminPos = Karts.getPos(adminKart)
	if not adminPos then return end
	Effects.teleport(kart, adminPos + flatForward(adminKart) * 14 + TP_LIFT)
end

local function doGoTo(adminKart: Model, targetKart: Model)
	local targetPos = Karts.getPos(targetKart)
	if not targetPos then return end
	Effects.teleport(adminKart, targetPos + flatForward(targetKart) * 14 + TP_LIFT)
end

local function doSwap(adminKart: Model, targetKart: Model)
	local aPos, tPos = Karts.getPos(adminKart), Karts.getPos(targetKart)
	if not (aPos and tPos) then return end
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
		local pos = Karts.getPos(kart)
		if kart and pos then
			table.insert(karts, kart)
			table.insert(positions, pos)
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

-- Force the whole server's lobby onto one half of the day/night cycle, or hand it back ("auto").
-- Shared by the panel's lighting cards and the /day /night /lighting chat commands.
function AdminActions.setLobbyLighting(mode: string): (boolean, string)
	if mode ~= "day" and mode ~= "night" and mode ~= "auto" then
		return false, "lighting needs day / night / auto"
	end
	ReplicatedStorage:SetAttribute(LOBBY_LIGHTING_ATTR, if mode == "auto" then nil else mode)
	if mode == "auto" then
		return true, "🌗 lobby lighting → auto (back on the cycle)"
	end
	return true, string.format("%s lobby lighting → %s", (if mode == "day" then "☀️" else "🌙"), mode)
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
	fly = true,
}

local function isOffensiveAbility(abilityId: string): boolean
	local shape = AbilityConfigs.shapeOf(abilityId)
	return shape == "nearest" or shape == "aoe"
end

-- True if the resolved target set contains anyone besides the admin. Gates the
-- "skip the caster on a → EVERYONE offensive cast" rule: in a populated lobby we
-- skip the admin (no self-nuke), but when the admin is the ONLY player (solo
-- test) we must NOT skip them — otherwise an offensive ability fired at EVERYONE
-- resolves to zero targets and silently does nothing (the "anvil doesn't work"
-- bug). Mirrors the SELF_OK_ON_ALL solo affordance the action commands already
-- have. Explicitly selecting your own name always applies regardless (target is
-- a UserId, not "all", so skipSelfOff is false there too).
local function hasOtherTargets(targets: { number }, selfId: number): boolean
	for _, uid in targets do
		if uid ~= selfId then
			return true
		end
	end
	return false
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
		-- Offensive shapes cast FROM the admin, and the projectile/trap prims bail without a caster
		-- body — so an admin on foot lands nothing. Guard it, or the panel reports a false green.
		if not Karts.findByOwner(adminId) then
			return false
		end
		return (AbilityService.forceActivate(adminId, abilityId, { forcedVictimId = victimUid }))
	end
	return (AbilityService.forceActivate(victimUid, abilityId))
end

-- Football pitch ops behind the panel's Football tab. Deliberately a thin relay onto the same
-- FootballService API /football's admin verbs use, so the two surfaces can't drift apart.
local function footballOp(payload: any): (string, boolean?)
	local Football = Import("FootballService")
	local op = if type(payload.op) == "string" then payload.op else ""
	local blocked = Football.readyReason()
	if blocked then
		return "⚽ " .. blocked, false
	end
	if op == "start" then
		local joined, skipped = Football.startMatch()
		return string.format("⚽ kicked off: %d on, %d skipped", joined, skipped), joined > 0
	elseif op == "gather" then
		local joined, skipped = Football.gather()
		return string.format("⚽ gathered %d, skipped %d", joined, skipped), joined > 0
	elseif op == "stop" then
		return string.format("⚽ pitch cleared (%d)", Football.endMatch())
	elseif op == "shuffle" then
		return string.format("⚽ teams shuffled (%d moved)", Football.shuffle())
	elseif op == "reset" then
		Football.resetScore()
		return "⚽ score wiped"
	elseif op == "team" then
		-- Single target only: a side is per-player, so "EVERYONE" is never what was meant.
		if type(payload.target) ~= "number" then return "pick ONE player for a side", false end
		local victim = Players:GetPlayerByUserId(payload.target)
		if not victim then return "that player left", false end
		local ok, why = Football.setTeam(victim, payload.team)
		return string.format("⚽ %s — %s", victim.DisplayName, why), ok
	end
	return "unknown football op", false
end

-- Round-flow ops behind the panel's ROUND section, and the door /skip /endrace /fastwin /endmatch
-- come through too — one implementation, so the two surfaces can't drift.
--
-- They drive whichever round system is actually running the caller's race: the in-lobby arena match
-- they are racing or spectating, the single live one if they are in none, else the match-place round
-- loop. Each just raises a flag the round loop reads at its next poll (see Match's `dev` table).
function AdminActions.roundOp(player: Player, op: string, winnerId: number?): (string, boolean?)
	local MatchManager = Import("MatchManager")
	local match = MatchManager:MatchOf(player)
	if not match then
		local live = MatchManager:All()
		match = if #live == 1 then live[1] else nil
	end

	if op == "endmatch" then
		if not match then
			return string.format("no in-lobby match to end (%d running)", #MatchManager:All()), false
		end
		match.dev.abort = true
		return string.format("🛑 %s torn down — no payout, no win screen", match.id), true
	end

	local dev, where
	if match then
		dev, where = match.dev, string.format("%s (%s)", match.id, tostring(match.phase))
	else
		local RoundService = Import("RoundService")
		if not RoundService.isRunning then
			return "no race running here — start one with /matchmaking", false
		end
		dev, where = RoundService.dev, "the round loop"
	end

	local winner = winnerId and Players:GetPlayerByUserId(winnerId)
	local named = if winner then (" · " .. winner.DisplayName) else ""
	if op == "skip" then
		dev.skip = true
		return string.format("⏭ %s — phase cut short", where), true
	elseif op == "endrace" then
		dev.winnerId = winnerId
		dev.endRace = true
		return string.format("🏁 %s ends now%s", where, if winner then named .. " takes 1st" else ""), true
	elseif op == "fastwin" then
		dev.winnerId = winnerId
		dev.rush = true
		return string.format("⏩ %s → win screen%s", where, if winner then named .. " wins" else ""), true
	end
	return "unknown round op", false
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
	elseif action == "lighting" then
		-- Server-wide, so it ignores target/intensity entirely.
		local ok, summary = AdminActions.setLobbyLighting(tostring(payload.mode))
		return summary, ok
	elseif action == "gift" then
		return AdminGifts.request(payload, resolveTargets(payload.target))
	elseif action == "football" then
		return footballOp(payload)
	elseif action == "round" then
		-- EVERYONE can't win a race, so it just means "no forced winner".
		local winnerId = if type(payload.target) == "number" and payload.forceWinner then payload.target else nil
		return AdminActions.roundOp(player, tostring(payload.op), winnerId)
	elseif action == "role" then
		-- Single target only: a role persists, so "EVERYONE" is never what someone meant to click.
		if type(payload.target) ~= "number" then return "pick one player for a role", false end
		local victim = Players:GetPlayerByUserId(payload.target)
		if not victim then return "that player left", false end
		local roleId = if type(payload.roleId) == "string" and #payload.roleId > 0 then payload.roleId else nil
		local ok, why = RoleService.assign(player, victim, roleId)
		return (if ok then "🏷 " else "") .. why, ok
	elseif action == "roleHide" then
		if type(payload.target) ~= "number" then return "pick one player to hide", false end
		local victim = Players:GetPlayerByUserId(payload.target)
		if not victim then return "that player left", false end
		local ok, why
		if type(payload.hidden) == "boolean" then
			ok, why = RoleService.setHidden(player, victim, payload.hidden)
		else
			ok, why = RoleService.toggleHidden(player, victim)
		end
		return (if ok then "🙈 " else "") .. why, ok
	elseif action == "size" then
		local scale = if amount then math.clamp(amount, 0.15, 6) else 2
		local sizeRemote = ensureRemote("AdminSize")
		local n = 0
		for _, uid in resolveTargets(payload.target) do
			sizeRemote:FireAllClients(uid, scale)
			n += 1
		end
		return string.format("📐 size x%.2f → %d", scale, n)
	elseif action == "cooldown" then
		-- Per-player ability-cooldown reduction; amount is the % reduced (100 = instant,
		-- 0 = normal, negative = longer). Buffs the admin too on EVERYONE.
		local scale = math.clamp(1 - (amount or 100) / 100, 0, 5)
		local n = 0
		for _, uid in resolveTargets(payload.target) do
			local p = Players:GetPlayerByUserId(uid)
			if p then
				AbilityService.setCooldownScale(p, scale)
				n += 1
			end
		end
		return string.format("⏱ cooldown -%d%% → %d player(s)", math.floor(amount or 100), n)
	elseif action == "slots" then
		-- ">3 abilities": widen each target's EquippedAbilities array to N slots.
		-- N comes from the number box (payload.amount), clamped to the supported
		-- key range. Filler slots are taken from the player's owned pool (else a
		-- safe default), and any filler id is granted into OwnedAbilities so the
		-- new slots pass tryActivate's owned/equipped gates and actually fire.
		local n = SlotConfig.clampCount(amount)
		local applied = 0
		for _, uid in resolveTargets(payload.target) do
			local p = Players:GetPlayerByUserId(uid)
			if p and DataService:GetProfile(p) then
				local existing = DataService:Get(p, "EquippedAbilities")
				local owned = DataService:Get(p, "OwnedAbilities")
				if type(owned) ~= "table" then owned = {} end
				-- Filler pool must skip parked (Disabled) ids or the widened slots
				-- would render abilities tryActivate refuses.
				do
					local usable = {}
					for _, id in owned do
						if type(id) == "string" and not AbilityConfigs.isDisabled(id) then
							table.insert(usable, id)
						end
					end
					owned = usable
				end
				local single = DataService:Get(p, "EquippedAbility")
				local fallback = if type(single) == "string" and #single > 0
					then single
					else (if type(existing) == "table" and type(existing[1]) == "string" then existing[1] else "Jump")
				local newLoadout = {}
				for slot = 1, n do
					local cur = if type(existing) == "table" then existing[slot] else nil
					if type(cur) == "string" and #cur > 0 then
						newLoadout[slot] = cur
					else
						-- fill from the owned pool, wrapping; default to the fallback.
						local pick = owned[((slot - 1) % math.max(#owned, 1)) + 1]
						newLoadout[slot] = if type(pick) == "string" and #pick > 0 then pick else fallback
					end
				end
				-- Grant ownership of every filler so the extra slots aren't "not-owned".
				local ownedCopy = table.clone(owned)
				local changedOwned = false
				for _, id in newLoadout do
					if not table.find(ownedCopy, id) then
						table.insert(ownedCopy, id)
						changedOwned = true
					end
				end
				if changedOwned then
					DataService:Set(p, "OwnedAbilities", ownedCopy)
				end
				DataService:Set(p, "EquippedAbilities", newLoadout)
				DataService:Set(p, "EquippedAbility", newLoadout[1])
				applied += 1
			end
		end
		return string.format("🎰 slots → %d on %d player(s)", n, applied)
	elseif action == "ability" then
		local abilityId = payload.abilityId
		if type(abilityId) ~= "string" or not AbilityConfigs.exists(abilityId) then
			return "unknown ability", false
		end
		-- Offensive on EVERYONE: don't catch the admin in their own cast — UNLESS
		-- they're the only player (solo test), where skipping self leaves zero
		-- targets and the cast silently no-ops. Then include self so it lands.
		local targets = resolveTargets(payload.target)
		local skipSelfOff = payload.target == "all"
			and isOffensiveAbility(abilityId)
			and hasOtherTargets(targets, player.UserId)
		local hit, miss = 0, 0
		for _, uid in targets do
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
		local comboHasOthers = hasOtherTargets(targets, player.UserId)
		local steps, skipped = 0, 0
		for step, abilityId in ipairs(payload.seq) do
			if step > MAX_COMBO_STEPS then break end
			if type(abilityId) ~= "string" or not AbilityConfigs.exists(abilityId) then
				skipped += 1
				continue
			end
			steps += 1
			local skipSelfOff = payload.target == "all" and isOffensiveAbility(abilityId)
				and comboHasOthers
			-- Staggered off `steps`, not `step`, so a skipped id doesn't leave a silent gap.
			task.delay((steps - 1) * COMBO_STAGGER, function()
				for _, uid in targets do
					if not (skipSelfOff and uid == player.UserId) then
						castAbilityOn(player.UserId, uid, abilityId)
					end
				end
			end)
		end
		if steps == 0 then
			return "🌀 combo → no valid steps", false
		end
		return string.format("🌀 combo → %d step(s) × %d target(s)%s", steps, #targets,
			if skipped > 0 then string.format(" (%d skipped)", skipped) else ""), #targets > 0
	elseif action == "bomb" then
		if adminKart then
			doBomb(adminKart, player.UserId, i)
			return "💣 giant bomb dropped behind you"
		end
		return "bomb needs your kart in the match"
	elseif action == "rocketRain" then
		-- Rain telegraphed rockets onto each target over ~5s; each detonates with a
		-- doBomb-style AoE fling. Skip the admin on EVERYONE so a server-wide rain
		-- doesn't nuke the caster, but a kart explicitly named (target = UserId) still
		-- gets rained on. The AoE itself spares `skipUid` from every blast.
		local skipUid = if payload.target == "all" then player.UserId else -1
		local n = 0
		for _, uid in resolveTargets(payload.target) do
			if payload.target == "all" and uid == player.UserId then continue end
			local kart = Karts.findByOwner(uid)
			local pos = Karts.getPos(kart)
			if kart and pos then
				AdminRocketRain.rainOn(pos, i, skipUid)
				n += 1
			end
		end
		if n == 0 then
			return "🚀 rocket rain → no target", false
		end
		return string.format("🚀 rocket rain → %d", n), true
	elseif action == "mothership" then
		-- Giant UFO drops from the sky over the map and beams up EVERYONE. Fallback centre = the
		-- admin's own kart so it still arrives in view when nobody else is spawned.
		AdminMothership.summon(Karts.getPos(adminKart))
		return "🛸 mothership inbound. Everyone's going up"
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
	elseif action == "changeCar" then
		local kartId = payload.kartId
		if type(kartId) ~= "string" or #kartId == 0 then
			return "change-car needs a kartId", false
		end
		local applied, miss = 0, 0
		for _, uid in resolveTargets(payload.target) do
			local p = Players:GetPlayerByUserId(uid)
			if p then
				local ok = AdminVehicleSwap.giveVehicle(p, kartId)
				if ok then applied += 1 else miss += 1 end
			else
				miss += 1
			end
		end
		if applied == 0 then
			return string.format("🚗 %s → no target", kartId), false
		end
		return string.format("🚗 %s → %d car(s) swapped", kartId, applied), true
	elseif action == "removeWheels" then
		local applied = 0
		for _, uid in resolveTargets(payload.target) do
			local kart = Karts.findByOwner(uid)
			if kart then
				Sabotage.removeWheels(uid, kart, bypassImmunity, SABOTAGE_DUR)
				applied += 1
			end
		end
		return string.format("🛞 wheels removed → %d", applied), applied > 0
	elseif action == "addWheels" then
		local applied = 0
		for _, uid in resolveTargets(payload.target) do
			Sabotage.addWheels(uid, Karts.findByOwner(uid))
			applied += 1
		end
		return string.format("🛞 wheels restored → %d", applied)
	elseif action == "deleteCar" then
		local applied = 0
		for _, uid in resolveTargets(payload.target) do
			if Sabotage.deleteCar(uid, KartService, KartService.SetDriveEnabled) then
				applied += 1
			end
		end
		return string.format("🚗 car deleted → %d", applied), applied > 0
	elseif action == "restoreCar" then
		local applied = 0
		for _, uid in resolveTargets(payload.target) do
			Sabotage.restoreCar(uid, KartService, KartService.SetDriveEnabled)
			applied += 1
		end
		return string.format("🚗 car restored → %d", applied)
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
			elseif action == "fly" then
				doFly(kart, uid, amount); applied += 1
			elseif action == "speed" then
				doSpeed(kart, uid, i, amount); applied += 1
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
				speedUsers[uid] = nil
				flyUsers[uid] = nil
				KartFly.stop(kart)
				AdminVehicleSwap.restore(uid)
				ensureRemote("AdminSize"):FireAllClients(uid, 1)
				Effects.clearImmunity(kart)
				Sabotage.clear(uid, kart, KartService, KartService.SetDriveEnabled)
				-- Shrink an admin-widened loadout back to the default 3 slots.
				local p = Players:GetPlayerByUserId(uid)
				-- Cooldown% is otherwise only cleared on PlayerRemoving, so without this a
				-- server-wide "Cooldown -100%" sticks for the rest of the session with no undo.
				if p then
					AbilityService.setCooldownScale(p, 1)
				end
				if p and DataService:GetProfile(p) then
					local cur = DataService:Get(p, "EquippedAbilities")
					if type(cur) == "table" and #cur > SlotConfig.DEFAULT_SLOTS then
						local trimmed = {}
						for slot = 1, SlotConfig.DEFAULT_SLOTS do
							trimmed[slot] = cur[slot]
						end
						DataService:Set(p, "EquippedAbilities", trimmed)
						DataService:Set(p, "EquippedAbility", trimmed[1])
					end
				end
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
	ensureRemote("AdminSize")
	AdminVehicleSwap.configure({ KartService = KartService, DataService = DataService })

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
			result:FireClient(player, "errored, see server log", false)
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
			for uid, mag in speedUsers do
				local kart = Karts.findByOwner(uid)
				if kart then
					Effects.boost(kart, mag, GOD_REFRESH + 1)
				end
			end
			for uid, speed in flyUsers do
				local kart = Karts.findByOwner(uid)
				if kart then
					KartFly.start(kart, speed, GOD_REFRESH + 1)
				end
			end
			for uid in Sabotage.wheelless do
				local kart = Karts.findByOwner(uid)
				if kart then
					Sabotage.stampImmobile(kart, bypassImmunity, SABOTAGE_DUR)
				end
			end
			-- Re-despawn anyone whose car was admin-deleted but a death-respawn handed
			-- a fresh kart back, so the deletion stays in effect until restoreCar.
			Sabotage.restampCarless(KartService)
		end
	end)

	Players.PlayerRemoving:Connect(function(p)
		godUsers[p.UserId] = nil
		speedUsers[p.UserId] = nil
		flyUsers[p.UserId] = nil
		AdminVehicleSwap.forget(p.UserId)
		Sabotage.clear(p.UserId, Karts.findByOwner(p.UserId), KartService, KartService.SetDriveEnabled)
	end)
end

return AdminActions
