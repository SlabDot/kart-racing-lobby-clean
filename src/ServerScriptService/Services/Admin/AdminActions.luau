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
	    amount   = <number>?,                  -- explicit magnitude, overrides intensity
	                                           --   (speed / launch / fly / cooldown / slots / size)
	    step     = <number>?,                  -- action=="size": multiply the CURRENT scale instead
	    abilityId= <string>,                   -- action=="ability"
	    seq      = { <string>, ... },          -- action=="combo"
	    kind, id, qty, take                    -- action=="gift"  (take = revoke; see AdminGifts)
	    roleId   = <string>?,                  -- action=="role"  (nil clears; see RoleService)
	    hidden   = <boolean>?,                 -- action=="roleHide" (nil toggles)
	    op, questId, laps, win                 -- action=="quest"  (see questOp; replies AdminQuestState)
	    op, mode, amount, place, minutes       -- action=="volts"    (drop/clear/test/event/rush; server-wide)
	    op, team = <string>, 1|2,              -- action=="football" (see footballOp)
	    op, forceWinner = <string>, <bool>?,   -- action=="round"    (see roundOp; winner = target)
	    mode     = "day"|"night"|"auto",       -- action=="lighting" (server-wide; ignores target)
	    op, userId                             -- action=="spectate" (tutorial/any/stop/player; see below)
	    text, amount                           -- action=="kick"/"ban" (reason, ban days; 0 = forever)
	    text                                   -- action=="unban" (username or UserId; ignores target)
	  }

	"kick", "ban" and "unban" are the exception to the one-gate rule: they also need
	AdminAuth.canModerate; kick/ban may only reach someone strictly below the caller's staff rank.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Debris = game:GetService("Debris")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local AdminAuth = require(script.Parent.AdminAuth)
local Import = require(script:FindFirstAncestor("Services").Import)
local AbilityService = Import("AbilityService")
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local StockShopConfig = require(ReplicatedStorage.Config.StockShopConfig)
local KartStockConfig = require(ReplicatedStorage.Config.KartStockConfig)
local Msg = require(ReplicatedStorage.Config.AdminMessages)
local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local KartEffects = require(ReplicatedStorage.Scripts.Abilities.Util.KartEffects)
local KartFly = require(ReplicatedStorage.Scripts.Abilities.Util.KartFly)
local SlotConfig = require(ReplicatedStorage.Scripts.Abilities.Util.AbilitySlotConfig)
local VoltDropConfig = require(ReplicatedStorage.Config.VoltDropConfig)
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)
local Network = require(ReplicatedStorage.Scripts.Network)
local KartService = require(ServerScriptService.Services.KartService.Main)
local DataService = Import("DataService")
local Broadcast = Import("Broadcast")
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)

-- Topic names shared by the publishers and the per-server handlers in Start.
local ANNOUNCE_TOPIC = "AdminAnnounce"
-- Long enough for a couple of sentences: the row wraps, and the old 200 cut a written-out event
-- notice mid-word. The cap is a sanity bound on a string fanned out to every client, not a style rule.
local ANNOUNCE_MAX_CHARS = 400
local ANNOUNCE_MAX_SECONDS = 120
local KICK_TOPIC = "AdminKick"
-- One panel action, run on every live server. The chat side has had this since `/<cmd> global`; the
-- panel had no equivalent, so every card on it silently meant "the handful of people standing near
-- me" -- which in a hub-plus-match-servers game is a fraction of what the card's label says.
local PANEL_TOPIC = "AdminPanelAction"
local AdminRocketRain = require(script.Parent.AdminRocketRain)
local AdminMothership = require(script.Parent.AdminMothership)
local AdminVehicleSwap = require(script.Parent.AdminVehicleSwap)
local AdminForceLoadout = require(script.Parent.AdminForceLoadout)
local PollTally = require(script.Parent.PollTally)
local AdminLoan = require(script.Parent.AdminLoan)
local AdminGifts = require(script.Parent.AdminGifts)
local RoleService = require(script.Parent.RoleService)
local QuestService = Import("QuestService")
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
	return Network.getRemoteEvent(name)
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
local sizeUsers: { [number]: number } = {} -- uid -> persistent size scale (admin resize)
local sizeKarts: { [number]: Model } = {} -- uid -> the kart the current scale is applied to
local FLY_DEFAULT_SPEED = 90
local SIZE_MIN, SIZE_MAX = 0.15, 6
local SIZE_DEFAULT = 2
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

-- Persistent RESIZE: the visual scale (AdminSize, tweened on every client) and the SIM size
-- (Effect_KartHitbox_*, consumed by the owner's integrator) are two halves of one thing, so
-- they're always set together — a kart that only LOOKS big drives through everyone, and one
-- that's only big in the sim gets bumped by thin air. Hitbox scale also carries the contact
-- mass (KartConfigs.massScaleFor) and the camera pull-back. Held by the keep-alive loop until
-- Reset; scale 1 is the un-set.
local function doSize(kart: Model, uid: number, scale: number)
	if scale == 1 then
		sizeUsers[uid] = nil
		sizeKarts[uid] = nil
		Effects.clear(kart, "KartHitbox")
	else
		sizeUsers[uid] = scale
		sizeKarts[uid] = kart
		KartEffects.forceHitboxScale(kart, scale, GOD_REFRESH + 1)
	end
	ensureRemote("AdminSize"):FireAllClients(uid, scale)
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
local function doShuffle(): number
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
	if #karts < 2 then return #karts end
	for n = #positions, 2, -1 do
		local m = math.random(n)
		positions[n], positions[m] = positions[m], positions[n]
	end
	for idx, kart in karts do
		Effects.teleport(kart, positions[idx] + TP_LIFT)
	end
	return #karts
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

-- Resize one or more karts. `scale` is absolute (nil = SIZE_DEFAULT); `step` multiplies each
-- target's CURRENT scale instead, which is what the panel's Bigger/Smaller cards and /size +/-
-- ride on — relative to each victim, so stepping "everyone" doesn't flatten them all to one size.
-- Shared by the panel action and the /size chat command.
-- Held top-speed bonus, the same one the panel's Speed card fires. Public so /speed reaches it: one
-- implementation, so the two surfaces can't drift. `mag` of 0 (or nil) is the un-set -- it drops the
-- uid out of speedUsers so the keep-alive loop stops re-stamping, and clears the live boost.
function AdminActions.speedOp(uids: { number }, mag: number?): (string, boolean)
	local wanted = if mag then math.clamp(mag, 0, 800) else 0
	local applied, miss = 0, 0
	for _, uid in uids do
		local kart = Karts.findByOwner(uid)
		if not kart then
			miss += 1
			continue
		end
		if wanted <= 0 then
			speedUsers[uid] = nil
			Effects.clear(kart, "Boost")
		else
			doSpeed(kart, uid, 1, wanted)
		end
		applied += 1
	end
	if applied == 0 then
		return "🚀 speed → nobody is on a kart", false
	end
	if wanted <= 0 then
		return string.format("🐢 speed OFF → %d", applied), true
	end
	return string.format("🚀 speed +%d → %d%s", math.floor(wanted), applied,
		if miss > 0 then string.format(" (%d not driving)", miss) else ""), true
end

function AdminActions.sizeOp(uids: { number }, scale: number?, step: any): (string, boolean)
	local mul = if type(step) == "number" then math.clamp(step, 0.1, 10) else nil
	local base = if scale then math.clamp(scale, SIZE_MIN, SIZE_MAX) else SIZE_DEFAULT
	local applied, miss, last = 0, 0, base
	for _, uid in uids do
		local kart = Karts.findByOwner(uid)
		if kart then
			last = if mul then math.clamp((sizeUsers[uid] or 1) * mul, SIZE_MIN, SIZE_MAX) else base
			-- Snap the float back to exactly 1: stepping down then up lands on 0.99999…, which
			-- doSize would keep registered (and re-stamping) as a "size" forever.
			if math.abs(last - 1) < 0.02 then last = 1 end
			doSize(kart, uid, last)
			applied += 1
		else
			miss += 1
		end
	end
	if applied == 0 then
		return "📐 resize → nobody is on a kart", false
	end
	if last == 1 then
		return string.format("📐 back to normal size → %d", applied), true
	end
	return string.format("📐 size x%.2f → %d%s", last, applied,
		if miss > 0 then string.format(" (%d not driving)", miss) else ""), true
end

-- ── dispatch ──────────────────────────────────────────────────────────────

-- Every action the panel can fire resolves its targets here, which is what makes this the one place
-- ranked immunity has to hold: a player inside a ranked race is dropped from the list before any
-- action sees it, whether the admin pointed at them or at "all" (Round/Ranked/RankGuard).
local function resolveTargets(target: any): { number }
	local ids: { number } = {}
	if target == "all" then
		for _, p in Players:GetPlayers() do
			table.insert(ids, p.UserId)
		end
	elseif type(target) == "number" then
		table.insert(ids, target)
	else
		return ids
	end
	local RankGuard = Import("RankGuard")
	local allowed, spared = RankGuard.splitIds(ids)
	local line = RankGuard.line(spared)
	if line then
		warn(string.format("[AdminActions] %s", line))
	end
	return allowed
end

-- The tail of dispatch handles these by looping the resolved targets; anything else reaching
-- it is a typo, not an action (see the guard there).
local PER_KART_ACTIONS: { [string]: boolean } = {
	bringToMe = true,
	fly = true,
	speed = true,
	slow = true,
	freeze = true,
	launch = true,
	scramble = true,
	reset = true,
	god = true,
}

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
-- They drive the arena match actually running the caller's race: the one they are racing or
-- spectating, or the single live one if they are in none. Each just raises a flag the match reads at
-- its next poll (see Match's `dev` table).
-- Sweep the players standing in the LOBBY into ONE free-for-all. `mapName` skips the map vote; `fill`
-- tops the grid up with bots. The door /ffa comes through too -- one implementation, so the panel card
-- and the command can't drift.
--
-- A live match is never touched: its racers keep racing, and the gather is whoever is free -- lobby,
-- queue, garage or the training area. The layer attributes are the test rather than `Zone`, which
-- trails its inputs by a frame (docs/zones-and-transitions.md); spectators and anyone in the tutorial
-- count as busy too.
-- The grid is what caps an FFA, not this number: a map seats #SpawnLocations racers and no more.
-- Sweeping every free player in a full server used to hand the match a roster it could not seat, and
-- the surplus sat in the lobby holding the match layer until the win screen told them they had LOST.
local FFA_MAX = RoundConfig.MaxPlayers

local function isFree(player: Player): boolean
	-- InTutorial goes up BEFORE the first race spawns (TutorialService stamps it so the grid resolves
	-- the forced starter kart), so a first-timer mid-launch carries no layer yet and would otherwise be
	-- swept out of the one race that has to run.
	if player:GetAttribute("InTutorial") == true then
		return false
	end
	return MatchLayer.perceivedLayer(player) == ""
end

function AdminActions.ffaOp(mapName: string?, fill: number?): (string, boolean?)
	local MatchManager = Import("MatchManager")

	local players: { Player } = {}
	local busy = 0
	for _, p in Players:GetPlayers() do
		if isFree(p) then
			table.insert(players, p)
		else
			busy += 1
		end
	end
	if #players == 0 then
		return if busy > 0
			then string.format("nobody free — all %d player(s) are racing or in the tutorial", busy)
			else "nobody here to gather", false
	end
	local left = 0
	while #players > FFA_MAX do
		table.remove(players, math.random(1, #players))
		left += 1
	end
	local wanted = if fill then math.clamp(math.floor(fill), 2, FFA_MAX) else 0
	local bots = math.max(0, wanted - #players)

	-- No `teams`: Begin gives everyone left over their own side, which IS the free-for-all. Naming
	-- them here would only be a second chance to get it wrong.
	local id = MatchManager:Begin({
		players = players,
		bots = bots,
		mapName = mapName,
		solo = #players < 2 and bots == 0,
		keepStreak = true,
	} :: any)
	if not id then
		return "could not start (no map, at capacity, or nobody free)", false
	end
	return string.format("🏁 FFA: %d player(s)%s on %s%s%s", #players,
		if bots > 0 then string.format(" + %d bot(s)", bots) else "",
		mapName or "the winning vote",
		if busy > 0 then string.format(" (%d busy, left alone)", busy) else "",
		if left > 0 then string.format(" (%d over the %d-kart grid, left in the lobby)", left, FFA_MAX) else ""), true
end

function AdminActions.roundOp(player: Player, op: string, winnerId: number?): (string, boolean?)
	local MatchManager = Import("MatchManager")
	local match = MatchManager:MatchOf(player)
	if not match then
		local live = MatchManager:All()
		match = if #live == 1 then live[1] else nil
	end

	-- Gathers the free players, so it is the one round op that does NOT care which match the caller
	-- is standing in — it never touches a running one.
	if op == "ffa" then
		return AdminActions.ffaOp(nil, nil)
	end

	-- RANKED IS IMMUNE. Caught here rather than at the command, because this is where the match is
	-- actually chosen: with one race running, an admin standing in the LOBBY still resolves onto it,
	-- and a skipped phase or a handed-out win is a settled ladder result nobody earned.
	if Import("RankGuard").matchRanked(match) then
		return string.format("%s is a RANKED match — admin commands don't touch the ladder", match.id), false
	end

	if op == "endmatch" then
		if not match then
			return string.format("no in-lobby match to end (%d running)", #MatchManager:All()), false
		end
		match.dev.abort = true
		return string.format("🛑 %s torn down — no payout, no win screen", match.id), true
	end

	if not match then
		return "No race here: start one with /matchmaking", false
	end
	local dev = match.dev
	local where = string.format("%s (%s)", match.id, tostring(match.phase))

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

-- Daily-quest dev manager behind the panel's Quests tab — the same QuestService.Dev* surface the
-- /task chat commands drive. Single target only: quest state persists, so EVERYONE is never meant.
-- Every op ends by pushing the target's fresh snapshot to the admin, so the tab repaints off the
-- server's truth rather than guessing what its own click did.
-- Kick / ban. The only actions whose reach outlives this server, so they re-gate on
-- AdminAuth.canModerate and can never touch someone at or above the caller's staff rank.
-- `amount` is the ban length in DAYS; blank or 0 means permanent.
local function moderateOp(admin: Player, payload: any, ban: boolean): (string, boolean?)
	local verb = if ban then "ban" else "kick"
	if not AdminAuth.canModerate(admin) then
		return string.format("%sing needs Lead Developer or above", verb), false
	end
	local reason = if type(payload.text) == "string" and #payload.text > 0
		then string.sub(payload.text, 1, 200)
		else string.format("%sed by a moderator", verb)
	local days = if type(payload.amount) == "number" then math.max(payload.amount, 0) else 0
	local duration = if days > 0 then math.floor(days * 86400) else -1

	local hit, outranked = 0, 0
	local kickIds: { number } = {}
	for _, uid in resolveTargets(payload.target) do
		if not AdminAuth.outranks(admin, uid) then
			outranked += 1
			continue
		end
		local victim = Players:GetPlayerByUserId(uid)
		if ban then
			local ok, err = pcall(function()
				Players:BanAsync({
					UserIds = { uid },
					Duration = duration,
					DisplayReason = reason,
					PrivateReason = string.format("Admin panel · %s (%d)", admin.Name, admin.UserId),
					ApplyToUniverse = true,
				})
			end)
			if not ok then
				-- BanAsync is unavailable in Studio and on unpublished places. A kick is the closest
				-- thing that still works there, and saying so beats a silent no-op.
				if victim then victim:Kick(reason) end
				return string.format("⚠ ban unavailable here (%s) — kicked instead", tostring(err)), false
			end
			hit += 1
		else
			-- NOT kicked here. BanAsync already reaches the whole universe, but Kick only reaches this
			-- server -- GetPlayerByUserId is nil for someone on another one, so a target who happened to
			-- be in a different match used to come back as "nobody to kick". Collected and broadcast
			-- below instead; the local server runs the same handler, so this one still kicks instantly.
			table.insert(kickIds, uid)
			hit += 1
		end
	end

	if #kickIds > 0 then
		Broadcast.publish(KICK_TOPIC, { userIds = kickIds, reason = reason })
	end

	if hit == 0 then
		return (if outranked > 0
			then string.format("they outrank you — nobody %sed", verb)
			else string.format("nobody to %s", verb)), false
	end
	-- "kick sent", not "kicked": the fan-out is fire-and-forget, so this server cannot know whether a
	-- target on another one was actually holding a session. Ban can claim the deed — BanAsync is
	-- universe-wide and answered before we got here.
	local how = if not ban then "kick sent to all servers →"
		elseif duration < 0 then "banned forever"
		else string.format("banned for %d day(s)", days)
	return string.format("%s %s → %d player(s)%s", (if ban then "🔨" else "👢"), how, hit,
		(if outranked > 0 then string.format(" (%d outranked you)", outranked) else "")), true
end

-- Lift a ban. The target picker can't help here — a banned player is never in the server to be
-- selected — so it takes a typed username or UserId instead and ignores payload.target.
local function unbanOp(admin: Player, payload: any): (string, boolean?)
	if not AdminAuth.canModerate(admin) then
		return "unbanning needs Lead Developer or above", false
	end
	local who = if type(payload.text) == "string" then (string.gsub(payload.text, "%s", "")) else ""
	if #who == 0 then
		return "type a username or UserId to unban", false
	end
	local uid = tonumber(who)
	if not uid then
		local found, res = pcall(function()
			return Players:GetUserIdFromNameAsync(who)
		end)
		if not found or type(res) ~= "number" then
			return string.format("no such player %q (%s)", who, tostring(res)), false
		end
		uid = res
	end

	local ok, err = pcall(function()
		Players:UnbanAsync({ UserIds = { uid }, ApplyToUniverse = true })
	end)
	if not ok then
		-- Same Studio/unpublished-place hole BanAsync has, and there is no local stand-in for a lift.
		return string.format("⚠ unban unavailable here (%s)", tostring(err)), false
	end
	return string.format("🔓 unbanned %s (%d)", who, uid), true
end

local function questOp(admin: Player, payload: any): (string, boolean?)
	if type(payload.target) ~= "number" then
		return "pick one player for quests", false
	end
	local victim = Players:GetPlayerByUserId(payload.target)
	if not victim then
		return "that player left", false
	end

	local op = tostring(payload.op)
	local questId = if type(payload.questId) == "string" then payload.questId else nil
	local summary, ok = "unknown quest op", false

	if op == "status" then
		summary, ok = string.format("📋 %s's dailies", victim.DisplayName), true
	elseif op == "complete" then
		if not questId then
			return "no quest picked", false
		end
		ok = QuestService.DevComplete(victim, questId)
		summary = if ok
			then string.format("✅ %s completed for %s (paid)", questId, victim.DisplayName)
			else string.format("%s is not in %s's set, or is already done", questId, victim.DisplayName)
	elseif op == "progress" then
		if not questId then
			return "no quest picked", false
		end
		local amount = if type(payload.amount) == "number" then payload.amount else 0
		ok = QuestService.DevSetProgress(victim, questId, amount)
		summary = if ok
			then string.format("📈 %s → %d for %s", questId, math.floor(amount), victim.DisplayName)
			else string.format("%s is not in %s's set", questId, victim.DisplayName)
	elseif op == "reset" then
		QuestService.DevReset(victim, false)
		summary, ok = string.format("🧹 cleared %s's progress, same set", victim.DisplayName), true
	elseif op == "roll" then
		QuestService.DevReset(victim, true)
		summary, ok = string.format("🎲 rolled a fresh set for %s", victim.DisplayName), true
	elseif op == "streak" then
		local count = math.max(0, math.floor(if type(payload.amount) == "number" then payload.amount else 1))
		QuestService.DevSetStreak(victim, count)
		summary, ok = string.format("🔥 %s's streak = %d (x%.2f)", victim.DisplayName, count,
			QuestService.streakMultiplier(math.max(1, count))), true
	elseif op == "addrace" then
		-- Through the REAL race feed, so this exercises the same claim/pay path a finished race does.
		local laps = math.max(0, math.floor(if type(payload.laps) == "number" then payload.laps else 3))
		local won = payload.win == true
		QuestService.AddRaceResult(victim, { lap = laps, won = won })
		summary, ok = string.format("🏁 fed %s a race: +1 race, +%d laps%s", victim.DisplayName, laps,
			if won then ", +1 win" else ""), true
	end

	ensureRemote("AdminQuestState"):FireClient(admin, QuestService.Snapshot(victim))
	return summary, ok
end

-- One poll at a time, and it may span every live server. The question goes out as a two-button
-- prompt, each player answers once, and the counts everyone watches are the WHOLE game's.
--
-- Cross-server tallying is a sum of SUBTOTALS, not a shared counter: each server owns the votes cast
-- on it and writes its own pair into MemoryStore (Admin/PollTally), and every server reads the lot and
-- adds them up. Nothing has to agree on an order, a lost write costs one refresh rather than a wrong
-- total, and a server that dies simply stops contributing. The cost is small and honest: a vote cast
-- elsewhere appears within about two seconds, while a vote cast HERE repaints immediately.
--
-- IT IS A PULL, and it has to be. Subtotals went out over MessagingService until 2026-09-05, whose
-- receive quota is per SERVER and scales with that server's own player count -- so fifty live servers
-- each publishing once a second put every one of them over the cap, and the closing burst was the
-- most likely thing to be dropped. A 2.5k-player poll reported about two hundred votes. See PollTally.
--
-- The deadline travels with the poll, so every server closes on its own clock and none has to be told.
local POLL_TTL = 30
local POLL_MIN_SECONDS, POLL_MAX_SECONDS = 5, 300
local POLL_TOPIC = "AdminPollAsk"
-- How often a running poll writes its own subtotal and reads everyone else's. Two requests per tick
-- against a per-server budget of thousands a minute, so the interval is about how live the counts feel
-- rather than about the budget.
local POLL_PUSH_INTERVAL = 2
-- How often a server with NO poll running asks whether one is. This is what covers a server that
-- missed the nudge, or started after it -- the case where fifty players simply never saw the card.
local POLL_SCAN_INTERVAL = 4
-- After the deadline, how long to keep reading other servers' final subtotals before declaring the
-- result. Each of them writes its last row the instant it closes, which is this same instant.
local POLL_SETTLE = 2.5

type Poll = {
	id: string,
	text: string,
	options: { string },
	endsAt: number,
	-- Votes cast on THIS server, by userId. One entry per player, so changing your mind overwrites.
	votes: { [number]: number },
	-- Every OTHER server's votes, summed, as of the last MemoryStore read. Replaced wholesale.
	remote: { number },
	-- Only the server the admin asked on has one; it is who the closing summary goes back to.
	admin: Player?,
	global: boolean,
	dirty: boolean,
	closed: boolean,
}
local livePoll: Poll? = nil

-- The panel's Force button: the same timed "everyone drives X" event /forcekart arms, so it goes
-- through AdminForceLoadout rather than reimplementing the swap. `here` keeps it to this server.
local function forceOp(admin: Player, payload: any): (string, boolean?)
	if payload.mode == "stop" then
		local was = AdminForceLoadout.stop(payload.here == true)
		return if was then Msg.Force.Stopped else Msg.Force.NotRunning, true
	end
	local kart = if type(payload.kartId) == "string" and #payload.kartId > 0 then payload.kartId else nil
	local ability = if type(payload.abilityId) == "string" and #payload.abilityId > 0 then payload.abilityId else nil
	local rec, why = AdminForceLoadout.start(kart, ability, tonumber(payload.minutes), admin.DisplayName,
		payload.here == true)
	if not rec then
		return why or Msg.Force.Failed, false
	end
	return Msg.fill(Msg.Force.Armed, {
		what = AdminForceLoadout.describe(rec),
		minutes = math.max(1, math.floor((rec.endsAt - os.time()) / 60 + 0.5)),
		reach = if payload.here == true then Msg.Reach.Here else Msg.Reach.Everywhere,
	}), true
end

-- The Chaos page's Disco cards. Server-wide by nature (DiscoPartyService fans it out itself), so the
-- selected target is ignored -- `here` is the only narrowing, and it is what the panel sends when an
-- admin wants to try it without arming every live server.
-- The Set button: hold one kart or ability in the SHOP until it is cleared. Not the same lever as
-- Force -- that HANDS everyone the thing for a few minutes; this puts it on sale, so a player still
-- has to want it and pay for it. The shelves are otherwise clock-derived and identical everywhere.
--
-- One typed word decides which shelf: ids and display names both, case-insensitive and exact, the
-- same reading `/forcekart` and the Force picker do. "Tank" is a kart, "Dance Party" is an ability,
-- and nothing has to say which.
local PIN_KEY = "admin"
local STOCK_DEFAULT_MINUTES = 30
local STOCK_MAX_MINUTES = 720
-- Replicated so the panel can show what is pinned and how long is left, with no remote and no
-- join-time handshake -- the same channel the Force event and the Disco party use.
local STOCK_ATTR = "StockPin"
local STOCK_ENDS_ATTR = "StockPinEnds"
local STOCK_BY_ATTR = "StockPinBy"
-- STOCK_ATTR holds the display NAME, which is what the panel row shows. The announcement needs the
-- thing itself: an id to look a rarity up by, and which shelf it went on.
local STOCK_ID_ATTR = "StockPinId"
local STOCK_KIND_ATTR = "StockPinKind"
-- Every live pin as JSON, for the corner badges: an attribute holds one value, and the badge needs one
-- entry per pin with its own deadline.
local STOCK_LIST_ATTR = "StockPinList"

-- SEVERAL at once, one entry per pinned thing. Both shelf services already take a keyed pin, so the
-- only thing that was single here was this table: a second `/stock` used to replace the first.
type Pin = { kind: "kart" | "ability", id: string, name: string, endsAt: number }
local pins: { [string]: Pin } = {}

-- The service key is per ITEM, never the bare "admin": two pins sharing one key is the second silently
-- evicting the first, which is the bug the keyed API exists to prevent.
local function pinKey(kind: string, id: string): string
	return `{PIN_KEY}:{kind}:{id}`
end

local function stockService(kind: string)
	return if kind == "kart" then Import("KartStockService") else Import("StockShopService")
end

-- A shelf can only show `Slots` cards, and pinned ids take them first: past that the pin is real but
-- invisible, which reads as the command failing. Refused with the number instead.
local function stockSlots(kind: string): number
	return if kind == "kart" then KartStockConfig.Slots else StockShopConfig.Slots
end

local function pinCount(kind: string): number
	local n = 0
	for _, pin in pins do
		if pin.kind == kind then
			n += 1
		end
	end
	return n
end

-- The panel's timed row reads one name and one deadline, so the name is every pin joined and the
-- deadline is the SOONEST -- "what lets go next", which is what a countdown means. The id/kind/by
-- attributes are the ANNOUNCEMENT's, written only when something is added (see publishNew).
local function publishShelf()
	local names: { string } = {}
	local soonest: number? = nil
	for _, pin in pins do
		table.insert(names, pin.name)
		if not soonest or pin.endsAt < soonest then
			soonest = pin.endsAt
		end
	end
	table.sort(names)
	workspace:SetAttribute(STOCK_ATTR, if #names > 0 then table.concat(names, ", ") else nil)
	workspace:SetAttribute(STOCK_ENDS_ATTR, soonest)

	local list: { { k: string, i: string, e: number } } = {}
	for _, pin in pins do
		table.insert(list, { k = pin.kind, i = pin.id, e = pin.endsAt })
	end
	-- Soonest first, so the badges that are about to go are the ones on screen.
	table.sort(list, function(a, b)
		return a.e < b.e
	end)
	workspace:SetAttribute(STOCK_LIST_ATTR, if #list > 0 then HttpService:JSONEncode(list) else nil)
	if #names == 0 then
		workspace:SetAttribute(STOCK_BY_ATTR, nil)
		workspace:SetAttribute(STOCK_ID_ATTR, nil)
		workspace:SetAttribute(STOCK_KIND_ATTR, nil)
	end
end

local function dropPin(key: string)
	local pin = pins[key]
	if not pin then
		return
	end
	pins[key] = nil
	stockService(pin.kind).setPin(key, nil)
	publishShelf()
end

local function clearStock()
	for key in table.clone(pins) do
		dropPin(key)
	end
end

local function holdStock(kind: "kart" | "ability", id: string, name: string, minutes: number, by: string?)
	local key = pinKey(kind, id)
	local pin: Pin = { kind = kind, id = id, name = name, endsAt = os.time() + math.floor(minutes * 60) }
	pins[key] = pin
	stockService(kind).setPin(key, id)
	publishShelf()
	workspace:SetAttribute(STOCK_BY_ATTR, by)
	-- LAST, and that is the whole handshake: the client announces off THIS one, so the name, the giver
	-- and the deadline are all readable by the time it fires. Never rewritten when a pin EXPIRES --
	-- re-publishing a surviving pin's id there would announce it a second time.
	workspace:SetAttribute(STOCK_KIND_ATTR, kind)
	workspace:SetAttribute(STOCK_ID_ATTR, id)

	task.delay(math.max(1, pin.endsAt - os.time()), function()
		-- Identity, not a generation counter: each pin owns its own expiry, so re-arming one cannot
		-- cancel another's.
		if pins[key] == pin then
			dropPin(key)
		end
	end)
end

-- BOTH sides go through this, not just the typed word. Stripping only the input compared "supercar"
-- against "super car" and missed every display name of more than one word -- which is most karts.
local function nameKey(text: string): string
	return string.lower((string.gsub(text, "%s", "")))
end

-- Re-arming something already pinned costs no slot: it is the same card with a new deadline.
local function roomFor(kind: string, id: string): (boolean, string)
	if pins[pinKey(kind, id)] then
		return true, ""
	end
	local slots = stockSlots(kind)
	if pinCount(kind) >= slots then
		return false, Msg.fill(Msg.Stock.ShelfFull, { kind = kind, slots = slots })
	end
	return true, ""
end

local function stockOp(admin: Player, payload: any): (string, boolean?)
	-- Same rule as `gift`: on a relay `admin` is Players:GetPlayers()[1] on THIS server, not the person
	-- who clicked, so the announcement named a bystander on every server but the one it was sent from.
	-- The admin's name rides in the payload; use it wherever it is there.
	local by = if type(payload.by) == "string" then payload.by else admin.DisplayName
	if payload.op == "stop" or payload.clear == true then
		local was = workspace:GetAttribute(STOCK_ATTR)
		clearStock()
		return if was then Msg.Stock.Cleared else Msg.Stock.NothingPinned, true
	end

	local word = if type(payload.id) == "string" then payload.id else ""
	local needle = nameKey(word)
	if #needle == 0 then
		return Msg.Stock.NeedsItem, false
	end
	local minutes = math.clamp(math.floor(tonumber(payload.minutes) or STOCK_DEFAULT_MINUTES),
		1, STOCK_MAX_MINUTES)

	for _, id in KartConfigs.allKartIds() do
		local cfg = KartConfigs.descriptorOf(id)
		local name = (cfg and cfg.Name) or id
		if nameKey(id) == needle or nameKey(name) == needle then
			local room, full = roomFor("kart", id)
			if not room then
				return full, false
			end
			holdStock("kart", id, name, minutes, by)
			return "", true
		end
	end
	for _, id in AbilityConfigs.allIds() do
		local cfg = AbilityConfigs.get(id)
		local name = (cfg and cfg.Name) or id
		if nameKey(id) == needle or nameKey(name) == needle then
			if AbilityConfigs.isDisabled(id) then
				return Msg.fill(Msg.Stock.Disabled, { name = name }), false
			end
			local room, full = roomFor("ability", id)
			if not room then
				return full, false
			end
			holdStock("ability", id, name, minutes, by)
			return "", true
		end
	end
	return Msg.fill(Msg.Stock.Unknown, { word = word }), false
end

local function discoOp(admin: Player, payload: any): (string, boolean?)
	local Disco = Import("DiscoPartyService")
	local here = payload.here == true

	if payload.op == "stop" then
		local was = Disco.stop(here)
		return if was then Msg.Disco.Stopped else Msg.Disco.NotRunning, true
	end

	local rec, why = Disco.start(tonumber(payload.minutes), admin.DisplayName, here)
	if not rec then
		return why or Msg.Disco.Failed, false
	end
	return Msg.fill(Msg.Disco.Started, {
		minutes = math.max(1, math.floor((rec.endsAt - os.time()) / 60 + 0.5)),
		reach = if here then Msg.Reach.Here else Msg.Reach.Everywhere,
	}), true
end

-- The back-seat rider, both directions: "mount" puts the target on the ADMIN's kart, "ride" puts the
-- admin on THEIRS. Both are GunnerService.mount with the pair swapped -- the same thing /gunner does,
-- and the reason both exist is that a content creator wants to be at either end of it.
local function gunnerOp(admin: Player, victim: Player?, payload: any): (string, boolean?)
	local Gunner = Import("GunnerService")

	if payload.op == "off" then
		-- dropRidesFor, not dismount: with `ride` in the picture the admin can be at either end, and
		-- dismount only knows how to let go of the DRIVER's.
		local riding = Gunner.riderOf(admin.UserId) ~= nil or Gunner.driverOf(admin.UserId) ~= nil
		if not riding then
			return "you are not in a ride", false
		end
		Gunner.dropRidesFor(admin.UserId)
		return "ride ended", true
	end

	if not victim then
		return "pick a player first", false
	end
	if victim == admin then
		return "you can't ride your own kart", false
	end

	local ride = payload.op == "ride"
	local ok, why = Gunner.mount(if ride then victim else admin, if ride then admin else victim)
	if not ok then
		return why or "couldn't start the ride", false
	end
	return if ride
		then string.format("you're on %s's back seat", victim.DisplayName)
		else string.format("%s is on your back seat", victim.DisplayName), true
end

-- This server's own votes only. The cross-server sum is countAll, and keeping the two apart is what
-- stops a subtotal we published from being added back on top of the votes it was made of.
local function countVotes(poll: Poll): (number, number)
	local tally = { 0, 0 }
	for _, choice in poll.votes do
		tally[choice] += 1
	end
	return tally[1], tally[2]
end

local function countAll(poll: Poll): (number, number)
	local a, b = countVotes(poll)
	return a + (poll.remote[1] or 0), b + (poll.remote[2] or 0)
end

local function pushTally(poll: Poll, closed: boolean)
	local a, b = countAll(poll)
	ensureRemote("AdminPollTally"):FireAllClients(a, b, closed)
end

-- Write what we hold, then read what everyone else does. Both halves every tick and in that order: a
-- server reading a total it has not yet contributed to would show a number lower than the votes it can
-- see on its own screen. Nothing happens for a local poll, which never leaves this server.
--
-- Yields (two MemoryStore calls), so it runs on the poll's own thread and never on a vote.
local function syncSubtotals(poll: Poll)
	if not poll.global then
		return
	end
	local a, b = countVotes(poll)
	PollTally.report(poll.id, poll.endsAt, a, b)
	local ra, rb = PollTally.sum(poll.id)
	if ra ~= poll.remote[1] or rb ~= poll.remote[2] then
		poll.remote = { ra, rb }
		pushTally(poll, poll.closed)
	end
end

-- Run the poll on THIS server: show it, keep the counts moving, close it on its own deadline. Every
-- server runs this, including the one it was asked on, so there is one code path for both.
local function runPoll(poll: Poll)
	livePoll = poll
	local seconds = math.max(1, poll.endsAt - os.time())
	ensureRemote("AdminPoll"):FireAllClients(poll.text, poll.options[1], poll.options[2], seconds)

	task.spawn(function()
		while livePoll == poll and not poll.closed do
			task.wait(POLL_PUSH_INTERVAL)
			if livePoll ~= poll then
				return
			end
			-- Every tick, not only when OUR count moved: the read half is how votes cast elsewhere
			-- reach this screen, and a server nobody on it voted on still has to show them.
			poll.dirty = false
			syncSubtotals(poll)
		end
	end)

	task.spawn(function()
		task.wait(math.max(0, poll.endsAt - os.time()))
		if livePoll ~= poll then
			return
		end
		poll.closed = true
		-- Our final count is written BEFORE we settle, so every other server is doing the same thing at
		-- the same moment and the read after the wait sees all of them.
		syncSubtotals(poll)
		if poll.global then
			task.wait(POLL_SETTLE)
			if livePoll ~= poll then
				return
			end
			syncSubtotals(poll)
			-- The asking server takes the question down so a late-scanning server cannot raise a card
			-- for a poll that has already been read out. Everyone else leaves it to expire.
			if poll.admin then
				PollTally.clearAsk()
			end
		end
		if livePoll ~= poll then
			return
		end
		livePoll = nil
		local one, two = countAll(poll)
		-- Everyone sees how it landed. A poll whose result only the admin ever reads is a survey, and
		-- the authored card has two vote counters and a result state precisely because it is not one.
		pushTally(poll, true)
		local summary = string.format("🗳 %s: %s %d · %s %d (%d voted)", poll.text,
			poll.options[1], one, poll.options[2], two, one + two)
		if poll.admin and poll.admin.Parent then
			ensureRemote("AdminActionResult"):FireClient(poll.admin, summary, true)
		end
	end)
end

local function pollOp(admin: Player, payload: any): (string, boolean?)
	local text = if type(payload.text) == "string" then string.sub(payload.text, 1, 120) else ""
	local a = if type(payload.optionA) == "string" then string.sub(payload.optionA, 1, 40) else ""
	local b = if type(payload.optionB) == "string" then string.sub(payload.optionB, 1, 40) else ""
	if #text == 0 then return "type a poll question first", false end
	if #a == 0 or #b == 0 then return "a poll needs both options", false end
	if livePoll then return "a poll is already running", false end

	local seconds = math.clamp(math.floor(tonumber(payload.seconds) or POLL_TTL),
		POLL_MIN_SECONDS, POLL_MAX_SECONDS)
	-- STUDIO IS NEVER GLOBAL. Broadcast already keeps a Studio publish local, so nothing would have
	-- left either way -- but the reply said "EVERY server" regardless, and a test that reports itself
	-- as the real thing is worse than one that refuses.
	local studio = RunService:IsStudio()
	local wanted = payload.scope == "global"
	local global = wanted and not studio

	local rec: Poll = {
		-- JobId plus the second it was asked. Unique enough to tell a straggling subtotal from the last
		-- poll apart from this one's, which is all an id has to do here.
		id = string.format("%s:%d", game.JobId, os.time()),
		text = text,
		options = { a, b },
		endsAt = os.time() + seconds,
		votes = {},
		remote = { 0, 0 },
		admin = admin,
		global = global,
		dirty = false,
		closed = false,
	}

	if not global then
		runPoll(rec)
		return string.format("🗳 poll asked here — results in %ds%s", seconds,
			if wanted and studio then " (Studio: a poll cannot leave this server)" else ""), true
	end
	-- The durable half, written FIRST: the nudge below is what makes a poll appear inside a second, and
	-- the record is what a server that never hears it finds on its next scan. Written before the nudge
	-- so a server woken by the nudge can already read it back.
	PollTally.publishAsk({
		id = rec.id,
		text = text,
		optionA = a,
		optionB = b,
		endsAt = rec.endsAt,
		askedBy = admin.UserId,
	})
	-- Dispatches locally before it leaves, so this server runs it through the same subscriber.
	Broadcast.publish(POLL_TOPIC, {
		id = rec.id,
		text = text,
		optionA = a,
		optionB = b,
		endsAt = rec.endsAt,
		-- Who asked, so the closing summary finds them. Resolved per server rather than kept here: the
		-- global path never uses `rec`, and every server has to be able to answer "is the asker on me?"
		-- for itself -- including the one they hopped to while the poll was running.
		askedBy = admin.UserId,
	})
	return string.format("🗳 poll asked on EVERY server — results in %ds", seconds), true
end

-- The Volts tab, behind the same ops as /voltdrop · /volttest · /voltrush. Server-wide by nature, so
-- the selected target is ignored — except by "test", which drops in front of whoever clicked.
local function voltsOp(player: Player, payload: any): (string, boolean?)
	local VoltDrops = Import("VoltDropService")
	local op = tostring(payload.op)
	local count: number? = if type(payload.amount) == "number" then math.floor(payload.amount) else nil

	if op == "clear" then
		return string.format("🧹 swept %d Volts pickup(s)", VoltDrops.clear()), true
	elseif op == "test" then
		local placed = VoltDrops.dropInFront(player, count)
		if placed == 0 then
			return "Nowhere to put them", false
		end
		return string.format("⚡ %d in front of you", placed), true
	elseif op == "drop" then
		-- With no race running there's no racing line to follow, so they land in a ring around the
		-- caller instead; that fallback is what makes this usable from the lobby.
		local here = Karts.getPos(Karts.findByOwner(player.UserId))
		if not here then
			local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
			here = if root and root:IsA("BasePart") then (root :: BasePart).Position else nil
		end
		if type(payload.place) == "string" then
			local landed, where = VoltDrops.scatterAt(payload.place, count, nil, nil, here)
			if landed == 0 then
				return string.format("%s isn't in this server right now", payload.place), false
			end
			return string.format("⚡ %d pickups at %s", landed, where), true
		end
		local placed, maps = VoltDrops.scatter(count, nil, nil, here)
		if placed == 0 then
			return "Nothing placed: no live map", false
		end
		return string.format("⚡ %d pickups %s", placed,
			if maps > 0 then string.format("across %d map(s)", maps) else "around you"), true
	elseif op == "event" then
		if tostring(payload.mode) == "stop" then
			local was = VoltDrops.stopEvent()
			return if was then "🛑 global drop called off everywhere" else "no global drop was running", was
		end
		local minutes = if type(payload.minutes) == "number" then payload.minutes else nil
		local rec, why = VoltDrops.startEvent(tostring(payload.place), minutes, count, nil, nil, player.DisplayName)
		if not rec then
			return why or "could not arm the global drop", false
		end
		return string.format("🌍 global drop on %s for %dm — every server", rec.place,
			math.max(1, (rec.endsAt - os.time()) // 60)), true
	elseif op == "rush" then
		local mode = tostring(payload.mode)
		if tostring(payload.scope) == "global" then
			if mode == "stop" or mode == "off" then
				workspace:SetAttribute(VoltDropConfig.Rush.Attr, nil)
				local live = VoltDrops.eventStatus()
				local was = if live and live.rush then VoltDrops.stopEvent() else false
				return if was then "🛑 volt day called off everywhere" else "no global volt day was running", was
			end
			local minutes = if type(payload.minutes) == "number" then payload.minutes else nil
			local place = if type(payload.place) == "string" then payload.place else nil
			local rec, why = VoltDrops.startRush(place, minutes, nil, nil, nil, player.DisplayName)
			if not rec then
				return why or "could not arm volt day", false
			end
			return string.format("⚡ volt day on every server for %dm%s",
				math.max(1, (rec.endsAt - os.time()) // 60),
				if rec.place then " · " .. rec.place .. " kept stocked" else ""), true
		end
		if mode == "auto" then
			workspace:SetAttribute(VoltDropConfig.Rush.Attr, nil)
		else
			workspace:SetAttribute(VoltDropConfig.Rush.Attr, mode == "on")
		end
		local override = workspace:GetAttribute(VoltDropConfig.Rush.Attr)
		return string.format("⚡ Volt rush %s here (%s)",
			if VoltDropConfig.rushActive() then "ON" else "off",
			if type(override) == "boolean" then "forced" else "by calendar"), true
	end
	return "unknown Volts op", false
end

-- dispatch returns a short human summary which the server relays back to the
-- admin (AdminActionResult). An optional 2nd return = "did it land" (false =>
-- the panel renders the status red instead of green).
-- Panel actions that MEAN something on a server the caller is not in. Deliberately short: everything
-- else either acts on the CALLER's own session (gunner, spectate, the teleport family) or aims at one
-- player picked off a rail that only exists on this server. `disco` and `forceLoadout` are absent on
-- purpose -- they carry their own fan-out and their own `here`, and relaying them would arm the same
-- event once per server.
local RELAYABLE: { [string]: boolean } = {
	speed = true,
	ffa = true,
	lighting = true,
	-- A pin is runtime state per server, so "every server" genuinely means telling each of them. It
	-- does NOT survive a restart -- unlike the disco, there is no record behind it, because this is a
	-- lever an admin holds rather than an event with a deadline.
	stock = true,
	-- Handing something over is the same everywhere, and the relay rewrites `target` to "all" -- so a
	-- global gift is EVERY player on EVERY server, which is exactly what the reach switch says. `by`
	-- rides along, so the recipient's toast names the admin who clicked rather than whichever player
	-- the receiving server happened to hand the dispatcher.
	gift = true,
}

local function dispatch(player: Player, payload: any): (string, boolean?)
	if type(payload) ~= "table" then return "bad payload", false end
	local action = payload.action
	if type(action) ~= "string" then return "bad action", false end
	local i = 1
	if type(payload.intensity) == "number" then
		i = math.clamp(math.floor(payload.intensity), 1, 3)
	end
	local amount: number? = if type(payload.amount) == "number" then payload.amount else nil
	local adminKart = Karts.findByOwner(player.UserId)

	-- The global half. Published rather than looped over here, and Broadcast dispatches LOCALLY first,
	-- so this server runs it through the very same subscriber as every other one -- there is exactly
	-- one code path, and no way for "here" and "everywhere" to drift apart.
	if payload.scope == "global" and RELAYABLE[action] then
		local sent = table.clone(payload)
		sent.scope = nil
		-- There is no caller and no target rail on the other servers; an action that reaches them at
		-- all reaches everyone on them.
		sent.target = "all"
		sent.by = player.DisplayName
		local reached = Broadcast.publish(PANEL_TOPIC, sent)
		return Msg.fill(if reached then Msg.Relay.Sent else Msg.Relay.HereOnly, { action = action }), true
	end

	if action == "announce" then
		local text = payload.text
		if type(text) ~= "string" or #text == 0 then return Msg.Announce.Empty, false end
		text = string.sub(text, 1, ANNOUNCE_MAX_CHARS)
		-- How long the row holds, in SECONDS, chosen by whoever sent it. Clamped rather than trusted:
		-- this reaches every client on every server, and a typed 99999 is a banner nobody can dismiss.
		local seconds = tonumber(payload.seconds)
		seconds = if seconds then math.clamp(math.floor(seconds), 3, ANNOUNCE_MAX_SECONDS) else nil
		-- EVERY server, not just this one. FireAllClients reaches only the players sharing a server
		-- with the admin, which in a hub + match-servers game is a fraction of "everyone"; Broadcast
		-- fans it out and each server fires its own clients (see announceLocally).
		local reached = Broadcast.publish(ANNOUNCE_TOPIC, {
			name = player.DisplayName,
			text = text,
			userId = player.UserId,
			seconds = seconds,
		})
		return if reached then Msg.Announce.Sent else Msg.Announce.SentHereOnly, true
	elseif action == "lighting" then
		-- Server-wide, so it ignores target/intensity entirely.
		local ok, summary = AdminActions.setLobbyLighting(tostring(payload.mode))
		return summary, ok
	elseif action == "spectate" then
		-- Watching costs the watched player nothing, so this is the one panel action that ignores the
		-- target rail entirely: `userId` names who to follow, because a roster row means the person on
		-- the row rather than whoever is highlighted on the right.
		local Spectate = Import("SpectateService")
		local op = tostring(payload.op)
		if op == "stop" then
			Spectate.stopWatching(player)
			return "stopped watching", true
		elseif op == "player" then
			if type(payload.userId) ~= "number" then return "no player on that row", false end
			local victim = Players:GetPlayerByUserId(payload.userId)
			if not victim then return "that player left", false end
			-- followPlayer, not watchPlayer: a roster row is mostly someone standing in the lobby, and
			-- "not in a match" is not a useful answer to a click that named a person.
			local ok, why = Spectate.followPlayer(player, victim)
			return why, ok
		elseif op == "tutorial" or op == "any" then
			local id = Spectate.setFilter(player, if op == "tutorial" then "tutorial" else nil)
			local layer = Spectate.watchFirst(player)
			if layer then
				return string.format("watching %s (%s)", layer, id or "every match"), true
			end
			return string.format("nothing live%s", if id then " in " .. id else ""), false
		end
		return "unknown spectate op", false
	elseif action == "gift" then
		-- On a relay `payload.by` is the admin who typed it on some other server; locally it is whoever
		-- is holding this panel. Either way the recipient's toast names a person.
		local by = if type(payload.by) == "string" then payload.by else player.DisplayName
		return AdminGifts.request(payload, resolveTargets(payload.target), by)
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
	elseif action == "kick" then
		return moderateOp(player, payload, false)
	elseif action == "ban" then
		return moderateOp(player, payload, true)
	elseif action == "unban" then
		return unbanOp(player, payload)
	elseif action == "speed" and payload.on == false then
		-- Speed is a HELD buff (speedUsers, re-stamped by the keep-alive loop), so it has to be
		-- unregistered as well as cleared — and off the registry even for someone who isn't on a
		-- kart right now, or the loop hands it back the moment they spawn one.
		local n = 0
		for _, uid in resolveTargets(payload.target) do
			speedUsers[uid] = nil
			local kart = Karts.findByOwner(uid)
			if kart then
				Effects.clear(kart, "Boost")
			end
			n += 1
		end
		return string.format("🐢 Speed OFF → %d", n), n > 0
	elseif action == "quest" then
		return questOp(player, payload)
	elseif action == "volts" then
		return voltsOp(player, payload)
	elseif action == "ffa" then
		-- Named map skips the vote, `fill` tops the grid up with bots; both optional.
		local mapName = if type(payload.mapName) == "string" and #payload.mapName > 0 then payload.mapName else nil
		return AdminActions.ffaOp(mapName, tonumber(payload.fill))
	elseif action == "stock" then
		return stockOp(player, payload)
	elseif action == "disco" then
		return discoOp(player, payload)
	elseif action == "gunner" then
		-- ONE player, never the everyone-word: a back seat holds one rider, and "all" would mount
		-- whoever the loop reached last while reporting success for every one of them.
		local ids = resolveTargets(payload.target)
		return gunnerOp(player, if #ids == 1 then Players:GetPlayerByUserId(ids[1]) else nil, payload)
	elseif action == "poll" then
		return pollOp(player, payload)
	elseif action == "forceLoadout" then
		return forceOp(player, payload)
	elseif action == "size" then
		return AdminActions.sizeOp(resolveTargets(payload.target), amount, payload.step)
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
			return "💣 giant bomb dropped behind you", true
		end
		return "bomb needs your kart in the match", false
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
		if not AdminMothership.summon(Karts.getPos(adminKart)) then
			return "🛸 one's already up there", false
		end
		return "🛸 mothership inbound. Everyone's going up", true
	elseif action == "shuffle" then
		if doShuffle() < 2 then
			return "🎲 shuffle needs two karts out there", false
		end
		return "🎲 shuffled everyone", true
	elseif action == "swap" then
		if adminKart and type(payload.target) == "number" then
			local tk = Karts.findByOwner(payload.target)
			if tk and tk ~= adminKart then
				doSwap(adminKart, tk)
				return "🔀 swapped places", true
			end
		end
		return "swap needs a player target + your kart", false
	elseif action == "goTo" then
		if adminKart and type(payload.target) == "number" then
			local tk = Karts.findByOwner(payload.target)
			if tk and tk ~= adminKart then
				doGoTo(adminKart, tk)
				return "🏃 teleported to them", true
			end
		end
		return "go-to needs a player target + your kart", false
	elseif action == "changeCar" then
		local kartId = payload.kartId
		if type(kartId) ~= "string" or #kartId == 0 then
			return "change-car needs a kartId", false
		end
		local applied, miss = 0, 0
		local why = "no target"
		for _, uid in resolveTargets(payload.target) do
			local p = Players:GetPlayerByUserId(uid)
			if p then
				local ok, reason = AdminVehicleSwap.giveVehicle(p, kartId)
				if ok then
					applied += 1
				else
					miss += 1
					why = tostring(reason)
				end
			else
				miss += 1
			end
		end
		if applied == 0 then
			-- giveVehicle refuses a config row with no template ("no-model"), a victim on foot
			-- ("no-character") and a failed spawn — all silent before, all worth reading.
			return string.format("🚗 %s → %s", kartId, why), false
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
			if Sabotage.addWheels(uid, Karts.findByOwner(uid)) then applied += 1 end
		end
		return string.format("🛞 wheels restored → %d", applied), applied > 0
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
			if Sabotage.restoreCar(uid, KartService, KartService.SetDriveEnabled) then applied += 1 end
		end
		return string.format("🚗 car restored → %d", applied), applied > 0
	end

	-- per-target actions. Unknown ids used to fall through the loop below and report a green
	-- "applied to 0 kart(s)", which reads identically to a real action that found no target --
	-- so a typo in a payload looked like a working button hitting nobody.
	if not PER_KART_ACTIONS[action] then
		return string.format("unknown action %q", action), false
	end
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
				AdminForceLoadout.forget(uid)
				doSize(kart, uid, 1)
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
		return string.format("🛡 God %s → %d", (if payload.on == false then "OFF" else "ON"), applied), applied > 0
	end
	if applied == 0 then
		return string.format("%s → nobody's on a kart", action), false
	end
	return string.format("%s → %d kart(s)", action, applied), true
end

function AdminActions:Init() end

function AdminActions:Start()
	local remote = ensureRemote("AdminActionRequest")
	local result = ensureRemote("AdminActionResult")
	ensureRemote("AdminAnnounce")
	ensureRemote("AdminSize")

	-- Every server runs this, including the one the admin typed on (Broadcast dispatches locally
	-- first). So the remote is still what reaches clients — only the fan-out changed.
	Broadcast.subscribe(ANNOUNCE_TOPIC, function(msg)
		if type(msg.text) ~= "string" then
			return
		end
		ensureRemote("AdminAnnounce"):FireAllClients(msg.name, msg.text, msg.userId, msg.seconds)
	end)

	-- The rank check (canModerate + outranks, per target) already ran on the server that published
	-- this, and only our own servers can publish to our topics -- so this end just executes. It kicks
	-- whoever it happens to be holding and ignores the rest, which is the whole point of the fan-out.
	Broadcast.subscribe(KICK_TOPIC, function(msg)
		if type(msg.userIds) ~= "table" then
			return
		end
		local reason = if type(msg.reason) == "string" then msg.reason else "Kicked by a moderator"
		for _, uid in msg.userIds do
			local victim = if type(uid) == "number" then Players:GetPlayerByUserId(uid) else nil
			if victim then
				victim:Kick(reason)
			end
		end
	end)
	-- The receiving end of a panel card sent globally. Every server runs this, INCLUDING the one the
	-- admin clicked on, so a relayed action can never drift from a local one.
	Broadcast.subscribe(PANEL_TOPIC, function(msg)
		if type(msg) ~= "table" or type(msg.action) ~= "string" or not RELAYABLE[msg.action] then
			return
		end
		-- The ops want a Player for their reply prefix; nobody else's screen should light up with
		-- another server's card, so the answer goes to the console rather than back to a client.
		local caller = Players:GetPlayers()[1]
		if not caller then
			return -- empty server; there is nobody for the action to land on anyway
		end
		local sent = table.clone(msg)
		sent.scope = nil -- belt and braces: a relayed action must never relay again
		local ok, result = pcall(function()
			return (dispatch(caller, sent))
		end)
		print(string.format("[AdminActions] relayed %s (from %s): %s", msg.action, tostring(msg.by),
			if ok then tostring(result) else "errored " .. tostring(result)))
	end)

	ensureRemote("AdminQuestState")
	ensureRemote("AdminPoll")

	-- Votes are unauthenticated by design (everyone gets one) but still one per userId, and only while
	-- a poll is actually live -- otherwise it is a free FireServer for anyone with a decompiler.
	ensureRemote("AdminPollTally")
	ensureRemote("AdminPollVote").OnServerEvent:Connect(function(voter, choice)
		local poll = livePoll
		if not poll or poll.closed or (choice ~= 1 and choice ~= 2) then return end
		-- The deadline, not just the flag: a client whose close packet was lost would otherwise keep
		-- posting into a poll whose result has already been read out.
		if os.time() >= poll.endsAt then return end
		local before = poll.votes[voter.UserId]
		poll.votes[voter.UserId] = choice
		-- Only when the count actually moved: a player re-pressing the button they already chose would
		-- otherwise be a free FireAllClients per press.
		if before ~= choice then
			-- Repaint HERE at once, and mark the subtotal for the next throttled push. A vote you cast
			-- must land on your own screen immediately; the rest of the game can be a second behind.
			pushTally(poll, false)
			poll.dirty = true
		end
	end)

	-- The receiving end of a global poll, whichever way it arrived: the nudge below, or the scan that
	-- follows it. One starter for both, so a poll that reaches a server twice raises one card.
	local function joinPoll(id: string, text: string, optionA: string, optionB: string, endsAt: number, askedBy: number?)
		if os.time() >= endsAt then
			return -- already over by the time it got here
		end
		if livePoll then
			return -- one at a time; a second question would replace a card people are still answering
		end
		runPoll({
			id = id,
			text = string.sub(text, 1, 120),
			options = { string.sub(optionA, 1, 40), string.sub(optionB, 1, 40) },
			endsAt = math.floor(endsAt),
			votes = {},
			remote = { 0, 0 },
			-- Only the server the asker is actually ON owes them a summary; everywhere else this is nil.
			admin = if askedBy then Players:GetPlayerByUserId(askedBy) else nil,
			global = true,
			dirty = false,
			closed = false,
		})
	end

	Broadcast.subscribe(POLL_TOPIC, function(msg)
		if type(msg) ~= "table" or type(msg.id) ~= "string" then
			return
		end
		if type(msg.text) ~= "string" or type(msg.optionA) ~= "string" or type(msg.optionB) ~= "string" then
			return
		end
		local endsAt = tonumber(msg.endsAt)
		if not endsAt then
			return
		end
		joinPoll(msg.id, msg.text, msg.optionA, msg.optionB, endsAt,
			if type(msg.askedBy) == "number" then msg.askedBy else nil)
	end)

	-- THE SELF-HEAL. A nudge is one best-effort message: a server that was throttled, whose subscribe
	-- failed, or that simply started after the poll did would otherwise show its players nothing at all
	-- for the whole poll -- fifty people who could not vote, per server it missed. This is the only
	-- thing that catches that, so it runs for the life of the server and not just around a poll.
	-- One MemoryStore read every few seconds against a budget of thousands a minute.
	local lastAskId: string? = nil
	task.spawn(function()
		while true do
			task.wait(POLL_SCAN_INTERVAL)
			if not livePoll then
				local ask = PollTally.liveAsk()
				-- Not the one we have already run: a finished poll's record can outlive it by the grace
				-- window, and re-raising it would ask everyone the same question twice.
				if ask and ask.id ~= lastAskId then
					lastAskId = ask.id
					joinPoll(ask.id, ask.text, ask.optionA, ask.optionB, ask.endsAt, ask.askedBy)
				end
			end
		end
	end)
	AdminVehicleSwap.configure({ KartService = KartService, DataService = DataService })
	-- Before AdminForceLoadout.attach: the boot sweep must be listening for ProfileLoaded before a
	-- restored global event starts handing out fresh loans.
	AdminLoan.configure({ DataService = DataService })
	AdminLoan.attach()
	AdminForceLoadout.configure({ DataService = DataService })
	AdminForceLoadout.attach()

	remote.OnServerEvent:Connect(function(player, payload)
		if not AdminAuth.isAdmin(player) then return end
		local ok, summary, landed = pcall(dispatch, player, payload)
		if ok then
			-- landed defaults to true (nil) for actions that don't report it;
			-- a branch returning false (e.g. an ability that hit no target)
			-- renders the admin's status line red instead of green.
			--
			-- An EMPTY summary is an action that already said its piece: the stock pin announces itself
			-- to the whole server, the admin included, and a green line under that white one is the same
			-- news twice in two voices.
			if #tostring(summary) > 0 then
				result:FireClient(player, tostring(summary), landed ~= false)
			end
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
			for uid, scale in sizeUsers do
				local kart = Karts.findByOwner(uid)
				if kart then
					KartEffects.forceHitboxScale(kart, scale, GOD_REFRESH + 1)
					-- A respawn hands back a fresh model at scale 1, so re-broadcast the
					-- visual for that kart only — re-firing every tick would restart the tween.
					if sizeKarts[uid] ~= kart then
						sizeKarts[uid] = kart
						ensureRemote("AdminSize"):FireAllClients(uid, scale)
					end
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

	-- A player who joins mid-resize has never seen the AdminSize broadcast, so every sized
	-- kart would render at 1 for them while the sim treats it as huge.
	Players.PlayerAdded:Connect(function(p)
		for uid, scale in sizeUsers do
			ensureRemote("AdminSize"):FireClient(p, uid, scale)
		end
		-- Same reasoning for a poll: the question is fired once, at the start, so joining a second later
		-- meant no card and no vote. Given the remaining seconds, not the original ttl, so their clock
		-- ends when everyone else's does.
		local poll = livePoll
		if poll and not poll.closed then
			local left = poll.endsAt - os.time()
			if left > 1 then
				ensureRemote("AdminPoll"):FireClient(p, poll.text, poll.options[1], poll.options[2], left)
				local a, b = countAll(poll)
				ensureRemote("AdminPollTally"):FireClient(p, a, b, false)
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(p)
		godUsers[p.UserId] = nil
		speedUsers[p.UserId] = nil
		flyUsers[p.UserId] = nil
		sizeUsers[p.UserId] = nil
		sizeKarts[p.UserId] = nil
		-- Order matters, which is why all three sit here rather than in their own PlayerRemoving
		-- connections: the two restores put the REAL EquippedKart and rack back while the loaned ids
		-- are still owned, and only then does the sweep take the loans away. The other way round the
		-- profile saves pointing at a kart it no longer owns.
		AdminVehicleSwap.forget(p.UserId)
		AdminForceLoadout.forget(p.UserId)
		AdminLoan.closeAll(p)
		Sabotage.clear(p.UserId, Karts.findByOwner(p.UserId), KartService, KartService.SetDriveEnabled)
	end)
end

return AdminActions
