--!strict
--@title: PlayerThumb
--[[@description:
	Headshot URLs for a user id, and the retry that makes one stick. Every surface that draws a player
	built its own rbxthumb string, so a refused fetch stayed refused for the session. ]]

local ContentProvider = game:GetService("ContentProvider")
local RunService = game:GetService("RunService")

local PlayerThumb = {}

-- A refused content id is cached against its URL and never re-fetched, so a retry has to ask for a
-- DIFFERENT one: these are all real headshot sizes, so each rung is a fresh URL rather than a bust.
local SIZES = { 150, 180, 352 }
local CHECK_DELAY = 1.5

function PlayerThumb.url(userId: number, size: number?): string
	local px = size or SIZES[1]
	return string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=%d&h=%d", userId, px, px)
end

-- Paint `image` with that user's headshot and keep watching it: a fetch that comes back refused is
-- re-asked at the next size up. Returns immediately; the watch runs on its own thread and drops the
-- moment the image is gone or someone else has repainted it.
function PlayerThumb.set(image: ImageLabel | ImageButton, userId: number)
	local first = PlayerThumb.url(userId)
	image.Image = first
	if not RunService:IsClient() then
		return -- only a live client's fetch verdicts mean anything (see docs/loading.md)
	end
	task.spawn(function()
		local url = first
		for rung = 2, #SIZES do
			task.wait(CHECK_DELAY)
			if not image.Parent or image.Image ~= url then
				return
			end
			local status = ContentProvider:GetAssetFetchStatus(url)
			if status ~= Enum.AssetFetchStatus.Failure and status ~= Enum.AssetFetchStatus.TimedOut then
				return
			end
			url = PlayerThumb.url(userId, SIZES[rung])
			image.Image = url
		end
	end)
end

return PlayerThumb
