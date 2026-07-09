local TweenService = game:GetService("TweenService")
local Spring = require(script:WaitForChild("Spring"))

local module = {}

function module:Tween(obj : Instance,tweeninfo : TweenInfo,goal : {},yield : boolean)
	if obj and tweeninfo and goal then
		local tween = TweenService:Create(obj,tweeninfo,goal)
		tween:Play()

		if not yield then
			tween.Completed:Connect(function()
				tween:Destroy()
				tween = nil
			end)
		else
			tween.Completed:Wait()
			tween:Destroy()
			tween = nil
		end

		return tween
	end
end

function module:TweenBounce(obj : Instance, goal : {},damping : number, frequency : number)
	if obj and goal then
		return Spring.target(obj, damping or 0.375, frequency or 4, goal)
	end
end

return module
