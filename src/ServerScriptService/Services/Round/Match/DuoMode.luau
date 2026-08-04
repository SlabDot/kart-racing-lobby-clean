--@title: DuoMode
--[[@description:
	The driver/gunner half of a duo match (DuoConfig.ModeId), one instance per Match. Owns the role
	pick that runs at the head of Selection, keeps each team's gunner in the back seat of its driver's
	kart (GunnerService), and mirrors the gunner into the results so a pair is paid as a pair.

	Match asks it three things: who needs a grid pad (drivers), who is riding (gunners), and when the
	seat needs re-taking. Everything else — laps, payout, podium — stays exactly the race path.

	`promote(player, lostDriverId)` is Match's kart-spawn hook: when a driver leaves mid-race their
	gunner takes the wheel rather than being dropped out of a moving race.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local DuoConfig = require(ReplicatedStorage.Config.DuoConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchLog = Import("MatchLog")

local DuoMode = {}

type Pair = { a: number, b: number?, driverId: number?, shooterId: number? }

local function playerOf(userId: number?): Player?
	if not userId then
		return nil
	end
	local p = Players:GetPlayerByUserId(userId)
	return if p and p.Parent == Players then p else nil
end

-- "" rather than a placeholder: an empty name is what the client reads as "you have no partner"
-- (a team of one), which is a different sentence from "with <someone>".
local function nameOf(userId: number?): string
	local p = playerOf(userId)
	return if p then p.DisplayName else ""
end

-- teams: { { userId } } exactly as Match holds them; promote: spawn a kart for a gunner whose driver
-- has gone (returns whether they really got one).
function DuoMode.new(matchId: string, teams: { { number } }, promote: (Player, number) -> boolean)
	local self = {}

	local pairs_: { Pair } = {}
	local pairOf: { [number]: Pair } = {}
	for _, team in teams do
		for i = 1, #team, 2 do
			local entry: Pair = { a = team[i], b = team[i + 1] }
			-- A lone member drives; there is nobody to hand the launcher to.
			if not entry.b then
				entry.driverId = entry.a
			end
			table.insert(pairs_, entry)
			pairOf[entry.a] = entry
			if entry.b then
				pairOf[entry.b] = entry
			end
		end
	end

	local function otherOf(entry: Pair, userId: number): number?
		return if entry.a == userId then entry.b else entry.a
	end

	local function resolved(entry: Pair): boolean
		return entry.driverId ~= nil
	end

	local function assign(entry: Pair, userId: number, role: string)
		local partner = otherOf(entry, userId)
		if role == DuoConfig.Shooter and partner then
			entry.shooterId, entry.driverId = userId, partner
		else
			entry.driverId, entry.shooterId = userId, partner
		end
	end

	local function publishAttributes()
		for _, entry in pairs_ do
			for _, userId in { entry.driverId, entry.shooterId } do
				local p = playerOf(userId)
				if p then
					local isDriver = userId == entry.driverId
					p:SetAttribute(DuoConfig.RoleAttr, if isDriver then DuoConfig.Driver else DuoConfig.Shooter)
					p:SetAttribute(DuoConfig.PartnerAttr, if isDriver then entry.shooterId else entry.driverId)
				end
			end
		end
	end

	function self.isShooter(userId: number): boolean
		local entry = pairOf[userId]
		return entry ~= nil and entry.shooterId == userId
	end

	function self.driverIdOf(shooterId: number): number?
		local entry = pairOf[shooterId]
		return if entry and entry.shooterId == shooterId then entry.driverId else nil
	end

	-- The racers a LapTracker should watch: a gunner has no kart to cross a checkpoint with.
	function self.driverMembers(members: { Player }): { Player }
		local out: { Player } = {}
		for _, p in members do
			if not self.isShooter(p.UserId) then
				table.insert(out, p)
			end
		end
		return out
	end

	-- Open the pick, then hold until every pair has decided or the window runs out. Whoever picks
	-- first takes that seat and their partner gets the other one — the pair only ever answers once.
	function self.pickRoles(duration: number, selectionTime: number)
		for _, entry in pairs_ do
			for _, userId in { entry.a, entry.b } do
				local p = playerOf(userId)
				if p then
					Network:FireClient(DuoConfig.OpenRemote, p, {
						duration = duration,
						partnerName = nameOf(otherOf(entry, userId)),
						locked = resolved(entry),
					})
				end
			end
		end

		local conn = Network.OnServerEvent(DuoConfig.PickRemote):Connect(function(player, role)
			local entry = pairOf[player.UserId]
			if not entry or resolved(entry) or type(role) ~= "string" then
				return
			end
			if role ~= DuoConfig.Driver and role ~= DuoConfig.Shooter then
				return
			end
			assign(entry, player.UserId, role)
			MatchLog.event(matchId, "duo: %s picked %s", player.Name, role)
		end)

		local deadline = os.clock() + duration
		while os.clock() < deadline do
			local pending = false
			for _, entry in pairs_ do
				if not resolved(entry) then
					pending = true
					break
				end
			end
			if not pending then
				break
			end
			task.wait(0.15)
		end
		conn:Disconnect()

		-- Nobody in the pair answered: the seat is drawn rather than left to the roster order, so the
		-- same player isn't handed the wheel every silent match.
		for _, entry in pairs_ do
			if not resolved(entry) then
				assign(entry, if math.random(2) == 1 then entry.a else (entry.b or entry.a), DuoConfig.Driver)
			end
		end
		publishAttributes()

		for _, entry in pairs_ do
			for _, userId in { entry.driverId, entry.shooterId } do
				local p = playerOf(userId)
				if p then
					local isDriver = userId == entry.driverId
					Network:FireClient(DuoConfig.StateRemote, p, {
						role = if isDriver then DuoConfig.Driver else DuoConfig.Shooter,
						partnerName = nameOf(if isDriver then entry.shooterId else entry.driverId),
						selectionTime = selectionTime,
					})
				end
			end
			MatchLog.event(matchId, "duo pair: driver %s / gunner %s",
				nameOf(entry.driverId), if entry.shooterId then nameOf(entry.shooterId) else "none")
		end
	end

	-- Take (or re-take) every back seat. GunnerService is the authority on whether a mount is legal,
	-- so a failure here is a seat we try again for on the next watch tick, not an error.
	function self.mountAll()
		local GunnerService = Import("GunnerService")
		for _, entry in pairs_ do
			local driver, shooter = playerOf(entry.driverId), playerOf(entry.shooterId)
			if driver and shooter and GunnerService.riderOf(driver.UserId) ~= shooter.UserId then
				GunnerService.mount(driver, shooter, {
					stayOnDismount = true,
					notice = `You're the GUNNER — aim with the mouse, FIRE (or F) to shoot`,
				})
			end
		end
	end

	local watching = false

	-- A driver respawn, a character reset or a mid-race despawn all end the ride (GunnerService drops
	-- it with the kart), so the seat is re-taken on a tick rather than hooked to each of those.
	function self.startWatch()
		if watching then
			return
		end
		watching = true
		task.spawn(function()
			local GunnerService = Import("GunnerService")
			while watching do
				task.wait(DuoConfig.RemountInterval)
				if not watching then
					break
				end
				for _, entry in pairs_ do
					local shooter = playerOf(entry.shooterId)
					local lostId = entry.driverId
					if not (shooter and lostId) or playerOf(lostId) then
						continue
					end
					-- The driver left. Their gunner takes the wheel instead of riding a kart that is
					-- about to be despawned out from under them.
					GunnerService.dismount(lostId)
					if promote(shooter, lostId) then
						entry.driverId, entry.shooterId = shooter.UserId, nil
						shooter:SetAttribute(DuoConfig.RoleAttr, DuoConfig.Driver)
						shooter:SetAttribute(DuoConfig.PartnerAttr, nil)
						Network:FireClient(DuoConfig.StateRemote, shooter, {
							role = DuoConfig.Driver,
							partnerName = "",
							notice = "Your driver left — you're driving now",
						})
						MatchLog.event(matchId, "duo: %s promoted to driver", shooter.Name)
					end
				end
				self.mountAll()
			end
		end)
	end

	-- A gunner never crosses a checkpoint, so the tracker never lists them. Their pair's result is
	-- their result: same lap, same finish, same side — the payout loop then pays them like any racer.
	function self.mirrorResults(results: { any })
		local byId: { [number]: any } = {}
		for _, entry in results do
			byId[entry.userId] = entry
		end
		for _, entry in pairs_ do
			local shooter = playerOf(entry.shooterId)
			if not shooter or byId[shooter.UserId] then
				continue
			end
			local driven = byId[entry.driverId or 0]
			table.insert(results, {
				userId = shooter.UserId,
				name = shooter.DisplayName,
				position = if driven then driven.position else #results + 1,
				lap = if driven then driven.lap else 0,
				finished = if driven then driven.finished else false,
				gunner = true,
			})
		end
	end

	function self.stop()
		watching = false
		local GunnerService = Import("GunnerService")
		for _, entry in pairs_ do
			if entry.driverId then
				GunnerService.dismount(entry.driverId)
			end
			for _, userId in { entry.a, entry.b } do
				local p = playerOf(userId)
				if p then
					p:SetAttribute(DuoConfig.RoleAttr, nil)
					p:SetAttribute(DuoConfig.PartnerAttr, nil)
				end
			end
		end
	end

	return self
end

return DuoMode
