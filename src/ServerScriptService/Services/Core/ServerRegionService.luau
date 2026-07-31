--@title: ServerRegionService
--[[@description: Resolves which datacenter region this server sits in (one geo-IP lookup at boot)
	and publishes it as the ReplicatedStorage "ServerRegion" attribute for the netstat HUD. Stays nil
	if HttpService is off or the lookup fails — the HUD then shows ping only. ]]

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ServerRegionService = {}

local ATTR = "ServerRegion"
local ENDPOINT = "http://ip-api.com/json/?fields=status,countryCode,continent,lon"
local RETRIES = 3

-- Roblox only runs datacenters in a handful of places, so the continent (split east/west for the
-- US, where both coasts are live) is as fine-grained as this can honestly get.
local CONTINENT: { [string]: string } = {
	["North America"] = "North America",
	["South America"] = "South America",
	Europe = "Europe",
	Asia = "Asia",
	Africa = "Africa",
	Oceania = "Oceania",
}

local function label(info): string?
	if info.countryCode == "US" or info.countryCode == "CA" then
		return if type(info.lon) == "number" and info.lon < -100 then "US West" else "US East"
	end
	return CONTINENT[info.continent]
end

local function resolve(): string?
	for attempt = 1, RETRIES do
		local ok, body = pcall(HttpService.GetAsync, HttpService, ENDPOINT)
		if ok then
			local decoded, info = pcall(HttpService.JSONDecode, HttpService, body)
			if decoded and info.status == "success" then
				return label(info)
			end
		end
		task.wait(attempt * 2)
	end
	return nil
end

function ServerRegionService:Init() end

function ServerRegionService:Start()
	if RunService:IsStudio() then
		ReplicatedStorage:SetAttribute(ATTR, "Studio")
		return
	end
	task.spawn(function()
		ReplicatedStorage:SetAttribute(ATTR, resolve())
	end)
end

return ServerRegionService
