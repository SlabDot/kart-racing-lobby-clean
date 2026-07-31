--@title: KartStandService
--[[@description:
	Says WHICH kart each of the three pedestals in Workspace["Kart Selecting"] is selling this cycle,
	by stamping it on the pedestal's own folder. It builds nothing — KartStandDisplay (client) reads
	these and renders the kart, the sign and the lights.

	Same split as the lobby ability stand: the server owns the offer, the client owns the picture. The
	three pedestals still agree between players because the shelf is server-drawn, so every client is
	rendering the same answer — and a display kart nobody can touch has no business costing 130 parts
	of replication per pedestal.

	A pedestal is any folder tagged `KartStand`, ordered by its StandIndex attribute.

	Stamped onto each stand:
		KartId · KartName · Rarity · Volts · Shelved · ResetsAt
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local Import = require(script:FindFirstAncestor("Services").Import)

local KartStandService = {}

local TAG = "KartStand"

local function stands(): { Instance }
	local out = {}
	for _, s in CollectionService:GetTagged(TAG) do
		if s:IsDescendantOf(Workspace) and s:GetAttribute("StandIndex") then
			table.insert(out, s)
		end
	end
	table.sort(out, function(a, b)
		return (a:GetAttribute("StandIndex") :: number) < (b:GetAttribute("StandIndex") :: number)
	end)
	return out
end

local function apply(shelf: any)
	if type(shelf) ~= "table" or type(shelf.offers) ~= "table" then
		return
	end
	-- Keyed by the offer's OWN slot, never by its position in the array: payload() rebuilds the rows
	-- with table.insert, so a shelf that ever draws fewer karts than it has slots would compact them
	-- and every stand after the hole would quietly show the wrong kart.
	local bySlot: { [number]: any } = {}
	for _, offer in shelf.offers do
		bySlot[offer.slot] = offer
	end
	for _, stand in stands() do
		local offer = bySlot[stand:GetAttribute("StandIndex")]
		if offer then
			local desc = KartConfigs.descriptorOf(offer.kartId)
			stand:SetAttribute("KartId", offer.kartId)
			stand:SetAttribute("KartName", if desc then desc.Name else offer.kartId)
			stand:SetAttribute("Rarity", offer.rarity)
			stand:SetAttribute("Volts", offer.volts)
			stand:SetAttribute("Shelved", true)
			stand:SetAttribute("ResetsAt", shelf.resetsAt)
		else
			-- Fewer shelf slots than pedestals: say so rather than leaving last cycle's kart standing
			-- with a sign that now describes nothing.
			stand:SetAttribute("KartId", "")
			stand:SetAttribute("Shelved", false)
			stand:SetAttribute("ResetsAt", shelf.resetsAt)
		end
	end
end

function KartStandService:Start()
	if #stands() == 0 then
		return -- no pedestals in this place (the match place has no lobby); nothing to drive
	end
	local Stock = Import("KartStockService")
	Stock.Changed:Connect(apply)
	apply(Stock.current()) -- the shelf was drawn before this service started
end

return KartStandService
