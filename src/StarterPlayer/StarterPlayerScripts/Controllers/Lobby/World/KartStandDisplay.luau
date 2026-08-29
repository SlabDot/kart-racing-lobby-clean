--!nonstrict
--@title: KartStandDisplay
--[[@description:
	The three kart pedestals in Workspace["Kart Selecting"]. This is the wiring only; the work is in
	KartStandSigns (billboards, text, gleam, restock clock), KartStandTier (LED tint + the rarity VFX
	rig) and KartStandKarts (the display kart and its turntable).

	KartStandService (server) owns WHAT is on each pedestal and stamps it on the stand as KartId /
	KartName / Rarity / Shelved / ResetsAt; this only reads those.

	STUDIO CONTRACT -- four tags, each carrying a `StandIndex` attribute where it names one pedestal:
	KartStand (the stand folder), KartStandLed (a neon fixture or Light that wears the tier),
	KartStandSign (a pedestal's billboard), KartRestockSign (the shared countdown billboard). Tags are
	how everything here is found: the room streams in long after boot and is REPLACED on every
	re-entry, and a tag survives that where a name walk has to be re-run. An untagged fixture is
	simply not part of the display.
]]

local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

local Controllers = script:FindFirstAncestor("Controllers")
local Loop = require(Controllers.Shared.Loop)
local PlayerState = require(Controllers.Shared.PlayerState)
local Conns = require(Controllers.Shared.Conns)

local KartStandKarts = require(script.Parent.KartStandKarts)
local KartStandSigns = require(script.Parent.KartStandSigns)
local KartStandTier = require(script.Parent.KartStandTier)

local KartStandDisplay = {}

local STAND_TAG = "KartStand"
-- Weak: stands die with the streamed-out room, and a bind ledger must not be what keeps them alive.
local bound: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any

local PAINT_ATTRS = { "KartId", "KartName", "Rarity", "Shelved" }

local function repaint(stand: Instance)
	KartStandSigns.paint(stand)
	KartStandTier.paint(stand)
end

local function attach(stand: Instance)
	if bound[stand] then
		return
	end
	bound[stand] = true
	-- Every one of these closes over the stand, which is what defeats `bound`'s weak keys: the room is
	-- replaced on each re-entry and a live connection roots the old stand for the session.
	for _, attr in PAINT_ATTRS do
		Conns.instance(stand, stand:GetAttributeChangedSignal(attr):Connect(function()
			repaint(stand)
		end))
	end
	Conns.instance(stand, stand:GetAttributeChangedSignal("KartId"):Connect(function()
		KartStandKarts.rebuild(stand)
	end))
	Conns.onRelease(stand, function()
		bound[stand] = nil
	end)
	KartStandKarts.watch(stand)
	repaint(stand)
end

function KartStandDisplay:Start()
	KartStandTier.start()
	KartStandSigns.start()

	for _, stand in CollectionService:GetTagged(STAND_TAG) do
		attach(stand)
	end
	CollectionService:GetInstanceAddedSignal(STAND_TAG):Connect(attach)

	-- ONE render step for the room, lobby-side only: none of it is on screen from inside a race, and
	-- both consumers read the angle off the clock, so nothing resumes mid-turn on the way back.
	local stepConn: RBXScriptConnection? = nil
	PlayerState.observe(function()
		local want = PlayerState.isLobby()
		if want == (stepConn ~= nil) then
			return
		end
		if want then
			stepConn = RunService.RenderStepped:Connect(function()
				local now = os.clock()
				KartStandTier.tick(now)
				KartStandKarts.spin(now)
			end)
		else
			(stepConn :: RBXScriptConnection):Disconnect()
			stepConn = nil
		end
	end)

	-- The pedestal a kart needs can stream in (and out) any number of times after its KartId lands, and
	-- nothing else re-asks -- so the room is reconciled once a second instead. Everything called here
	-- is idempotent and a no-op once every plinth matches its sign. Off the lifecycle thread because
	-- the boot must never wait on world content.
	Loop.every(1, function()
		local resetsAt
		for _, stand in CollectionService:GetTagged(STAND_TAG) do
			resetsAt = resetsAt or stand:GetAttribute("ResetsAt")
			repaint(stand)
			KartStandKarts.rebuild(stand)
			KartStandKarts.reground(stand)
			KartStandKarts.tidy(stand)
		end
		KartStandSigns.clock(resetsAt)
		KartStandSigns.gleam()
	end, { active = PlayerState.isLobby })
end

return KartStandDisplay
