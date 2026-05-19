local BaseConfig = {}
local baseStatus = {}

local anchorFolder = workspace:WaitForChild("BaseAnchors", 10)

if anchorFolder then
	task.wait(0.5) -- Wait a moment for parts to load
	for _, anchor in ipairs(anchorFolder:GetChildren()) do
		baseStatus[anchor.Name] = {
			AnchorPart = anchor,
			Occupied = false,
			Owner = nil
		}
	end
else
	warn("❌ BaseAnchors folder not found!")
end

function BaseConfig.GetAvailableBase()
	local keys = {}
	for k in pairs(baseStatus) do table.insert(keys, k) end
	table.sort(keys)

	for _, id in ipairs(keys) do
		local data = baseStatus[id]
		if not data.Occupied then
			return id, data
		end
	end
	return nil
end

function BaseConfig.SetBaseOccupied(id, status, player)
	if baseStatus[id] then
		baseStatus[id].Occupied = status
		baseStatus[id].Owner = player
	end
end

function BaseConfig.GetBaseByOwner(player)
	for id, data in pairs(baseStatus) do
		if data.Owner == player then
			return id, data
		end
	end
	return nil
end

return BaseConfig