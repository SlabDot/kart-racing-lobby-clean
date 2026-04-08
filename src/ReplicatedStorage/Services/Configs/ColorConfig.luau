local ColorConfig = {
	GOOD_COLOR3 = Color3.fromRGB(0, 255, 0),
	BAD_COLOR3 = Color3.fromRGB(255, 0, 0),
	WHITE_COLOR3 = Color3.new(255, 255, 255),
	BLACK_COLOR3 = Color3.new(0, 0, 0),
	GRAY_COLOR3 = Color3.fromRGB(128, 128, 128),
	
	CASH_COLOR3 = Color3.fromRGB(0, 255, 0),
	CASH_MULTIPLIER_COLOR3 = Color3.fromRGB(170, 255, 0),
	LUCK_COLOR3 = Color3.fromRGB(0, 255, 255),
	KEY_COLOR3 = Color3.fromRGB(255, 255, 127),
	
	LUCKY_ROLL_COLOR3 = Color3.fromRGB(160, 255, 160),
	SUPER_ROLL_COLOR3 = Color3.fromRGB(255, 0, 255),
	JACKPOT_COLOR3 = Color3.fromRGB(255, 255, 0),
	
	EVENT_SPINNER_TICKET_COLOR3 = Color3.fromRGB(255, 85, 0),
	JACKPOT_EVENT_COLOR3 = Color3.fromRGB(255, 255, 0),
}

function ColorConfig.Color3ToHex(color: Color3): string
	local r = math.floor(color.R * 255)
	local g = math.floor(color.G * 255)
	local b = math.floor(color.B * 255)
	return string.format("#%02X%02X%02X", r, g, b)
end

function ColorConfig.ColorText(text: string, color: Color3): string
	local hexColor = ColorConfig.Color3ToHex(color)
	return '<font color="' .. hexColor .. '">' .. text .. '</font>'
end

return ColorConfig