--------------------------------------------------------------------------------------------------------------
-- Framework Services
local EasyVisuals = require(game.ReplicatedStorage.Framework.UI.EasyVisuals)

-- Constants
local STROKE_SCALE = 0.1
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local RarityConfig = {
	Common = {
		IndexValue = 1,
		Color = Color3.fromRGB(150, 150, 150),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "CommonOutline", 100, STROKE_SCALE)
		end,
	},
	
	Uncommon = {
		IndexValue = 2,
		Color = Color3.fromRGB(0, 170, 0),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "UncommonOutline", 100, STROKE_SCALE)
		end,
	},
	
	Rare = {
		IndexValue = 3,
		Color = Color3.fromRGB(0, 170, 255),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "Rare", 0.1, STROKE_SCALE)
		end,
	},
	
	Epic = {
		IndexValue = 4,
		Color = Color3.fromRGB(170, 85, 255),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "Epic", 1, STROKE_SCALE)
		end,
	},
	
	Legendary = {
		IndexValue = 5,
		Color = Color3.fromRGB(255, 170, 0),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "FireStroke", 0.5, STROKE_SCALE)
		end,
	},
	
	Mythic = {
		IndexValue = 6,
		Color = Color3.fromRGB(255, 0, 255),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "Mythic", 1, STROKE_SCALE)
		end,
	},
	
	Cosmic = {
		IndexValue = 7,
		Color = Color3.fromRGB(85, 0, 255),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "Cosmic", 1, STROKE_SCALE)
		end,
	},
	
	Secret = {
		IndexValue = 8,
		Color = Color3.fromRGB(255, 255, 255),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "Zebra", 1, STROKE_SCALE)
		end,
	},
	
	Divine = {
		IndexValue = 9,
		Color = Color3.fromRGB(255, 245, 200),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "Divine", 1, STROKE_SCALE)
		end,
	},
	
	Godly = {
		IndexValue = 10,
		Color = Color3.fromRGB(255, 255, 255),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "Rainbow", 1, STROKE_SCALE)
		end,
	},
	
	Bubblegum = {
		IndexValue = 11,
		Color = Color3.fromRGB(255,255,255),
		GuiEffects = function(instance: GuiObject)
			return EasyVisuals.new(instance, "Bubblegum", 1, STROKE_SCALE)
		end,
	},
}
--------------------------------------------------------------------------------------------------------------

return RarityConfig