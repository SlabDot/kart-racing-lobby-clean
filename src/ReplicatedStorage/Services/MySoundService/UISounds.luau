local UISounds = {}

--------------------------------------------------------------------------------------------------------------
local MySoundService = require(script.Parent)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function UISounds.PlaySound_ButtonTick()
	MySoundService.PlaySound_UI("16480549841")
end

function UISounds.PlaySound_ConfirmButton()
	MySoundService.PlaySound_UI("9125402735")
end

function UISounds.PlaySound_ClockTick()
	MySoundService.PlaySound_UI("132088590743295")
end

function UISounds.PlaySound_ApplyMoneyMultiplier()
	MySoundService.PlaySound_UI("91230340421239", 1, MySoundService.GetPitchRange(1, 0))
end

function UISounds.PlaySound_ApplyMoneyMultiplier_WorldPosition(position)
	local rollOffMinDistance = 10
	local rollOffMaxDistance = 30
	
	MySoundService.PlaySound_WorldPosition(position, "7775071555", 0.5, MySoundService.GetPitchRange(1, 0), rollOffMinDistance, rollOffMaxDistance)
end

function UISounds.PlaySound_Drumroll()
	MySoundService.PlaySound_UI("4398694764")
end

function UISounds.PlaySound_Win()
	MySoundService.PlaySound_UI("12222253")
end

function UISounds.PlaySound_Lose()
	MySoundService.PlaySound_UI("116288023510804")
end

function UISounds.PlaySound_CharacterExplosion(character)
	MySoundService.PlaySound_CharacterWorld(character, "70668515192625", 0.25)
end

function UISounds.PlayMusic_MakeADecision()	
	return MySoundService.PlayMusic("9039378673", 1, true)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Prize Tick

--[[
	Play Prize Tick Screen Sound
]]
function UISounds.PlaySound_PrizeTick()
	MySoundService.PlaySound_UI("1289263994", 1, Vector2.new(0.95, 1.05))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Prize Tick

-- Enum
local Enum = require(game.ReplicatedStorage.Services.Enums)
local LootTickSoundEnum = Enum.LootTickSoundEnum

local LootConfig = require(game.ReplicatedStorage.Services.Configs.LootConfig)

function UISounds.PlaySound_LoopingAnimation_LoopingTick_WorldPosition(position: Vector3)
	local rollOffMinDistance = 10
	local rollOffMaxDistance = 30
	MySoundService.PlaySound_WorldPosition(position, "1289263994", 1, MySoundService.GetPitchRange(1, 0.05), rollOffMinDistance, rollOffMaxDistance)
end

function UISounds.PlaySound_LoopingAnimation_FinalPrizeTick_WorldPosition(position: Vector3, lootAmount)
	
	local currentLootConfig = LootConfig[lootAmount]
	if not currentLootConfig then return end
	
	local TickSoundEnum = currentLootConfig.TickSoundEnum
	if not TickSoundEnum then return end
	
	-- Cash
	if TickSoundEnum == LootTickSoundEnum.CASH then
		UISounds.PlaySound_LoopingAnimation_LoopingTick_WorldPosition(position)
	
	-- Gold
	elseif TickSoundEnum == LootTickSoundEnum.GOLD then
		local rollOffMinDistance = 10
		local rollOffMaxDistance = 35
		MySoundService.PlaySound_WorldPosition(position, "4612374393", 1, MySoundService.GetPitchRange(1, 0), rollOffMinDistance, rollOffMaxDistance)
		
	-- Diamond
	elseif TickSoundEnum == LootTickSoundEnum.DIAMOND then
		local rollOffMinDistance = 10
		local rollOffMaxDistance = 40
		MySoundService.PlaySound_WorldPosition(position, "1369094465", 0.5, MySoundService.GetPitchRange(1, 0), rollOffMinDistance, rollOffMaxDistance)
		
	-- Five Million Diamond
	elseif TickSoundEnum == LootTickSoundEnum.FIVE_MILLION_DIAMOND then
		local rollOffMinDistance = 10
		local rollOffMaxDistance = 50
		MySoundService.PlaySound_WorldPosition(position, "4612374036", 0.75, MySoundService.GetPitchRange(1, 0), rollOffMinDistance, rollOffMaxDistance)
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Special Rolls

function UISounds.PlaySound_LuckyRoll()
	MySoundService.PlaySound_UI("2986157260", 0.5)
end

function UISounds.PlaySound_SuperRoll()
	MySoundService.PlaySound_UI("18613451236")
end

function UISounds.PlaySound_2xSuperRoll()
	MySoundService.PlaySound_UI("3406813517", 0.25)
end

function UISounds.PlaySound_GuaranteedJackpot()
	MySoundService.PlaySound_UI("1846251212", 0.75)
end



function UISounds.PlaySound_BoughtLuckyRoll_WorldPosition(position: Vector3)
	MySoundService.PlaySound_WorldPosition(position, "2986157260", 0.5)
end

function UISounds.PlaySound_BoughtSuperRoll_WorldPosition(position: Vector3)
	MySoundService.PlaySound_WorldPosition(position, "18613451236")
end

function UISounds.PlaySound_Bought2XSuperRoll_WorldPosition(position: Vector3)
	MySoundService.PlaySound_WorldPosition(position, "3406813517", 0.25)
end

function UISounds.PlaySound_BoughtGuaranteedJackpot_WorldPosition(position: Vector3)
	MySoundService.PlaySound_WorldPosition(position, "1846251212", 0.75)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Revenge

function UISounds.PlaySound_RevengeStoled()
	MySoundService.PlaySound_UI("1601659619")
end

function UISounds.PlaySound_RevengeStolenFrom()
	MySoundService.PlaySound_UI("138503230526760")
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Name Tag Shop

function UISounds.PlaySound_SuccessfulPurchase()
	MySoundService.PlaySound_UI("6398002445", 0.1)
end

function UISounds.PlaySound_FailedPurchase()
	MySoundService.PlaySound_UI("3779045779")
end

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Chair Equip 

function UISounds.PlaySound_EquipChair()
	MySoundService.PlaySound_UI("79480035097773", 0.5)
end

function UISounds.PlaySound_FailedEquipChair()
	MySoundService.PlaySound_UI("3779045779")
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Chair Shop

function UISounds.PlaySound_ChairShop_SuccessfulPurchase()
	MySoundService.PlaySound_UI("9015096840", 0.5)
end

function UISounds.PlaySound_ChairShop_FailedPurchase()
	MySoundService.PlaySound_UI("3779045779")
end

function UISounds.PlaySound_ChairShop_Reset()
	MySoundService.PlaySound_UI("137402801272072")
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Bounce Check 

function UISounds.PlaySound_BounceCheck_PopUp()
	return MySoundService.PlaySound_UI("8610623488")
end

function UISounds.PlaySound_BounceCheck_Accepted()
	MySoundService.PlaySound_UI("18613451236")
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Spinner Sound
function UISounds.PlaySound_SpinnerTick()
	return MySoundService.PlaySound_UI("93076868992220")
end

function UISounds.PlaySound_SpinnerReward()
	return MySoundService.PlaySound_UI("99608180022223")
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function UISounds.PlaySound_EnterJackpotEvent()
	return MySoundService.PlaySound_UI("108165586294729")
end

function UISounds.PlaySound_ExitJackpotEvent()
	
end

function UISounds.PlaySound_CompletedJackpotEvent()
	return MySoundService.PlaySound_UI("1845411858", 0.5)
end

function UISounds.PlayMusic_JackpotEventMusic()	
	return MySoundService.PlayMusic("129965590529951", 0.05, true)
end
--------------------------------------------------------------------------------------------------------------

return UISounds
