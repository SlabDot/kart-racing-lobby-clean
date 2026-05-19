local model = script.Parent

-- 🔍 1. Find or Create the AnimationController
local animController = model:FindFirstChildWhichIsA("AnimationController")
if not animController then
	animController = Instance.new("AnimationController")
	animController.Parent = model
end

-- 🔍 2. Find or Create the Animator
local animator = animController:FindFirstChildOfClass("Animator")
if not animator then
	animator = Instance.new("Animator")
	animator.Parent = animController
end

-- 🔍 3. Find the Animation Object
local idleAnim = model:FindFirstChild("Idle", true)

if idleAnim and idleAnim:IsA("Animation") then
	-- Load the animation onto the animator
	local track = animator:LoadAnimation(idleAnim)

	-- Set it to loop and play!
	track.Looped = true
	track:Play()

	print("🎬 Display Model: Playing Idle Animation Loop")
else
	warn("🚨 Display Model: Could not find an Animation object named 'Idle'!")
end