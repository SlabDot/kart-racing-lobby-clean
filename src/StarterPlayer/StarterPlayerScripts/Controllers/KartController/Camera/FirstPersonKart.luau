--!strict
--@title: FirstPersonKart
--[[@description:
	First-person view of your OWN kart: every part tagged `FPHide` is blanked so the cockpit lens
	is not looking at the inside of a roof. What each kart hides is authored in Studio on the
	KartTemplates model, not listed here -- see docs/first-person.md.

	Only the local client sees any of it (LocalTransparencyModifier never replicates), and only
	while KartCamera reports first person -- the chase rig frames the whole kart and must see the
	roof it just removed. Sibling of FirstPersonBody, which does the same for your rider.

	Pure helper: no Init/Start, required by KartCamera. ]]

local CollectionService = game:GetService("CollectionService")

local FirstPersonKart = {}

-- Tag a BasePart to blank that part; tag a Model/Folder to blank everything under it.
local TAG = "FPHide"

local activeKart: Model? = nil
local addedConn: RBXScriptConnection? = nil
-- Decals/Textures carry their own Transparency and ignore LocalTransparencyModifier, so a livery on
-- a hidden roof panel would hang in the air on its own (Texture is a Decal subclass, so one branch
-- covers both). Weak keys: a destroyed kart takes its
-- entries with it.
local decalRest: { [Instance]: number } = (setmetatable({}, { __mode = "k" }) :: any)

local function paintOne(inst: Instance, hide: boolean)
	local parts: { Instance } = if inst:IsA("BasePart") then { inst } else inst:GetDescendants()
	for _, d in parts do
		if d:IsA("BasePart") then
			d.LocalTransparencyModifier = if hide then 1 else 0
			for _, c in d:GetChildren() do
				if c:IsA("Decal") then
					local dec = c :: Decal
					if hide then
						if decalRest[dec] == nil then
							decalRest[dec] = dec.Transparency
						end
						dec.Transparency = 1
					elseif decalRest[dec] ~= nil then
						dec.Transparency = decalRest[dec]
						decalRest[dec] = nil
					end
				end
			end
		end
	end
end

local function paint(kart: Model, hide: boolean)
	for _, inst in CollectionService:GetTagged(TAG) do
		if inst:IsDescendantOf(kart) then
			paintOne(inst, hide)
		end
	end
end

local function clear()
	if addedConn then
		addedConn:Disconnect()
		addedConn = nil
	end
	local kart = activeKart
	activeKart = nil
	if kart then
		paint(kart, false)
	end
end

-- `kart` is the model KartCamera is bound to; `on` is its live first-person state. Idempotent, and
-- safe to call with a different kart than last time -- a kart SWITCH remounts mid-race.
function FirstPersonKart.set(kart: Model?, on: boolean)
	if not (on and kart) then
		if activeKart then
			clear()
		end
		return
	end
	if activeKart == kart then
		return
	end
	clear()
	activeKart = kart
	paint(kart, true)

	-- Bodywork grafted on after the mount (Kart_ThinKarts) arrives at full opacity and would hang
	-- in front of the lens; so would a panel tagged live while tuning in Studio.
	addedConn = CollectionService:GetInstanceAddedSignal(TAG):Connect(function(inst)
		if activeKart and inst:IsDescendantOf(activeKart) then
			paintOne(inst, true)
		end
	end)
end

return FirstPersonKart
