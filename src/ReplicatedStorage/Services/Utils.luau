local Utils = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
--------------------------------------------------------------------------------------------------------------

function Utils.Now()
	return workspace:GetServerTimeNow()
	-- return DateTime.now().UnixTimestampMillis / 1000
end

function Utils.RoundToDecimalPlaces(value: number, decimalPlaces: number): number
	local multiplier = 10 ^ decimalPlaces
	return math.round(value * multiplier) / multiplier
end

function Utils.RoundDecimal_KeepOneSignificantDecimalDigit(n)
	if n == 0 then
		return 0.0
	end

	local absN = math.abs(n)

	if absN < 1 then
		-- Handle small decimals: retain the first non-zero digit
		local scale = 1
		while absN < 1 do
			absN *= 10
			scale *= 10
		end

		local decimals = math.ceil(math.log10(scale))
		local factor = 10 ^ decimals
		local rounded = math.floor(n * factor + 0.5) / factor
		return rounded
	else
		-- Handle regular numbers: always round to 1 decimal place
		local rounded = math.floor(n * 10 + 0.5) / 10
		return rounded
	end
end

function Utils.FormatNumberWithCommas(number)
	local formatted = tostring(number)
	local k
	repeat
		formatted, k = formatted:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
	until k == 0
	return formatted
end

function Utils.FormatDecimalAsPercentage(decimal)
	decimal *= 100
	decimal = Utils.RoundToDecimalPlaces(decimal, 0)
	return Utils.FormatNumberWithCommas(decimal) .. "%"
end

-- Toggle a model's visibility
function Utils.SetModelVisible(model: Model, isVisible: boolean)
	for _, descendant in model:GetDescendants() do
		if descendant:IsA("BasePart") or descendant:IsA("Decal") or descendant:IsA("Texture") then
			if descendant.Name == "VFXPart" then continue end

			local originalTransparency = descendant:GetAttribute("OriginalTransparency")
			if originalTransparency == nil then
				originalTransparency = descendant.Transparency
				descendant:SetAttribute("OriginalTransparency", originalTransparency)
			end

			descendant.Transparency = isVisible and originalTransparency or 1

			if descendant.Name == "Diamond" then
				descendant.Transparency = isVisible and 0.3 or 1
			elseif descendant.Name == "Rainbow_Texture" then
				descendant.Transparency = isVisible and 0.5 or 1
			end

		elseif descendant:IsA("ParticleEmitter") then
			descendant.Enabled = false
		elseif descendant:IsA("Trail") or descendant:IsA("Beam") or descendant:IsA("Fire") or descendant:IsA("Smoke") or descendant:IsA("Sparkles") or descendant:IsA("Highlight") then
			descendant.Enabled = isVisible
		elseif descendant:IsA("SelectionBox") then
			descendant.Visible = isVisible
		elseif descendant:IsA("BillboardGui") or descendant:IsA("SurfaceGui") then
			descendant.Enabled = isVisible
		end
	end
end
--[[
	Tween the camera to a model with an offset and duration.
	Make sure to set the camera type to scriptable before calling this function.
	And setting it back afterwards.
]]
function Utils.TweenCameraToModel(model: Model, offset: Vector3, tiltDegrees: number, duration: number)
	if not model then return end

	local camera = workspace.CurrentCamera

	local focusPosition

	if model.PrimaryPart then
		focusPosition = model.PrimaryPart.Position
	else
		local boundingCFrame = model:GetBoundingBox()
		focusPosition = boundingCFrame.Position
	end

	local startCFrame = camera.CFrame
	local targetPosition = focusPosition + offset
	local pitch = math.rad(tiltDegrees)
	local endCFrame = CFrame.lookAt(targetPosition, focusPosition) * CFrame.Angles(pitch, 0, 0)

	local cfValue = Instance.new("CFrameValue")
	cfValue.Value = startCFrame

	local tweenInfo = TweenInfo.new(duration, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
	local tween = TweenService:Create(cfValue, tweenInfo, {Value = endCFrame})
	tween:Play()

	local connection
	connection = RunService.RenderStepped:Connect(function()
		camera.CFrame = cfValue.Value
	end)

	tween.Completed:Once(function()
		connection:Disconnect()
		cfValue:Destroy()
	end)
end


--[[
	Tweens the camera position from one offset to another around a model, keeping the original rotation
	Make sure to set the camera type to scriptable before calling this function.
	And setting it back afterwards.
]]
function Utils.TweenCameraAroundModel(model: Model, startOffset: Vector3, endOffset: Vector3, duration: number)
	if not model then return end

	local camera = workspace.CurrentCamera
	local originalRotation = camera.CFrame - camera.CFrame.Position -- isolates rotation

	local focusPosition
	if model.PrimaryPart then
		focusPosition = model.PrimaryPart.Position
	else
		local boundingCFrame = model:GetBoundingBox()
		focusPosition = boundingCFrame.Position
	end

	local startPosition = focusPosition + startOffset
	local endPosition = focusPosition + endOffset

	local positionValue = Instance.new("Vector3Value")
	positionValue.Value = startPosition

	local tweenInfo = TweenInfo.new(duration, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
	local tween = TweenService:Create(positionValue, tweenInfo, {Value = endPosition})
	tween:Play()

	local connection
	connection = RunService.RenderStepped:Connect(function()
		camera.CFrame = originalRotation + positionValue.Value
	end)

	tween.Completed:Once(function()
		connection:Disconnect()
		positionValue:Destroy()
	end)
end


function Utils.FlashCharacterHighlight(character: Model, flashColor: Color3, duration: number)
	local highlight = Instance.new("Highlight")
	highlight.Adornee = character
	highlight.FillColor = flashColor
	highlight.OutlineColor = flashColor
	highlight.FillTransparency = 1
	highlight.OutlineTransparency = 0
	highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	highlight.Parent = character

	-- Half duration for in and out
	local halfDuration = duration / 2
	local tweenInfo = TweenInfo.new(halfDuration, Enum.EasingStyle.Linear, Enum.EasingDirection.Out)

	local tweenIn = TweenService:Create(highlight, tweenInfo, {
		FillTransparency = 0
	})

	local tweenOut = TweenService:Create(highlight, tweenInfo, {
		FillTransparency = 1
	})

	tweenIn:Play()

	tweenIn.Completed:Once(function()
		tweenOut:Play()
	end)

	tweenOut.Completed:Once(function()
		if highlight and highlight.Parent then
			highlight:Destroy()
		end
	end)
end

return Utils
