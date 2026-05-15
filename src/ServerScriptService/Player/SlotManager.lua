local SlotManager = {}

local slots = {}        -- index -> { podium, player }
local byPlayer = {}     -- player -> index

function SlotManager.Init(podiums)
	for i, podium in ipairs(podiums) do
		slots[i] = { podium = podium, player = nil }
	end
end

function SlotManager.Assign(player)
	for i, slot in ipairs(slots) do
		if not slot.player then
			slot.player = player
			byPlayer[player] = i
			return { index = i, podium = slot.podium }
		end
	end
	return nil
end

function SlotManager.Release(player)
	local i = byPlayer[player]
	if i then
		slots[i].player = nil
		byPlayer[player] = nil
	end
end

function SlotManager.GetSlot(player)
	local i = byPlayer[player]
	return i and slots[i] or nil
end

return SlotManager
