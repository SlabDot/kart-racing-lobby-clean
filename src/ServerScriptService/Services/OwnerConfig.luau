local OwnerConfig = {}

-- List of owner UserIds
Owner_UserIds = {
	9843986548, -- ZombieManJoe123
	7748849612, -- epicguy1729
	8889654838, -- easyboi1987
	10379245443, -- 123_8744
}

function OwnerConfig.IsOwner(player: Player): boolean
	for _, owner_UserId in ipairs(Owner_UserIds) do
		if player.UserId == owner_UserId then
			return true
		end
	end
	return false
end

return OwnerConfig