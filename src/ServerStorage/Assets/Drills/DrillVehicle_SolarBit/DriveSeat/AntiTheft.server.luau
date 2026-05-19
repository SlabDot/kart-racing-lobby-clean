local seat = script.Parent
local vehicle = seat:FindFirstAncestorOfClass("Model")

seat:GetPropertyChangedSignal("Occupant"):Connect(function()
	local humanoid = seat.Occupant

	if humanoid then
		-- Someone sat down! Let's find out who it is.
		local character = humanoid.Parent
		local player = game.Players:GetPlayerFromCharacter(character)
		local ownerId = vehicle:GetAttribute("Owner")

		if player and ownerId then
			if player.UserId ~= ownerId then
				-- 🚨 HIJACK ATTEMPT! Force them to jump out of the seat.
				humanoid.Sit = false
				print(player.Name .. " tried to steal a vehicle!")
			end
		end
	end
end)