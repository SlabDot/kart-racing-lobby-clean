--@title: ServerRegionService
--[[@description: Resolves which datacenter this server sits in (one lookup at boot) and publishes it
	as the ReplicatedStorage "ServerRegion" attribute for the netstat HUD. Stays nil if HttpService is
	off or the lookup fails — the HUD then shows ping only. ]]

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ServerRegionService = {}

local ATTR = "ServerRegion"
local ENDPOINT = "http://ip-api.com/json/?fields=status,query,country,countryCode,continent,lon"
local RETRIES = 3

-- Roblox funnels HttpService for tens of thousands of servers through a handful of egress IPs per
-- datacenter, and the free geo-IP databases have not kept up — several of those IPs resolve to the
-- wrong city entirely. The /24 the request leaves from is the reliable signal, so it decides and the
-- geo-IP body is only the fallback. Ranges: devforum "Roblox Server Region" IP list, topic 3094401.
local SITES = {
	{ label = "US West", prefixes = { "128.116.115", "128.116.116", "128.116.1", "128.116.63", "128.116.117", "209.206.42", "209.206.43" } },
	{ label = "US East", prefixes = { "128.116.95", "128.116.101", "128.116.48", "128.116.22", "128.116.99", "128.116.45", "128.116.127", "128.116.102", "128.116.53", "128.116.32" } },
	{ label = "UK", prefixes = { "128.116.33", "128.116.119" } },
	{ label = "Netherlands", prefixes = { "128.116.21" } },
	{ label = "France", prefixes = { "128.116.4", "128.116.122" } },
	{ label = "Germany", prefixes = { "128.116.5", "128.116.44", "128.116.123" } },
	{ label = "Poland", prefixes = { "128.116.31", "128.116.124" } },
	{ label = "India", prefixes = { "128.116.104" } },
	{ label = "Japan", prefixes = { "128.116.55", "128.116.120" } },
	{ label = "Singapore", prefixes = { "128.116.50", "128.116.97" } },
	{ label = "Australia", prefixes = { "128.116.51" } },
	{ label = "Hong Kong", prefixes = { "128.116.30", "128.116.118" } },
}

local DATACENTER: { [string]: string } = {}
for _, site in ipairs(SITES) do
	for _, prefix in ipairs(site.prefixes) do
		DATACENTER[prefix] = site.label
	end
end

local SHORT: { [string]: string } = {
	["United States"] = "US",
	["United Kingdom"] = "UK",
	["United Arab Emirates"] = "UAE",
}

local function siteOf(ip: any): string?
	if type(ip) ~= "string" then
		return nil
	end
	local prefix = ip:match("^(%d+%.%d+%.%d+)%.%d+$")
	return if prefix then DATACENTER[prefix] else nil
end

local function geoLabel(info: any): string?
	if info.countryCode == "US" then
		return if type(info.lon) == "number" and info.lon < -100 then "US West" else "US East"
	end
	if type(info.country) == "string" and info.country ~= "" then
		return SHORT[info.country] or info.country
	end
	return if type(info.continent) == "string" and info.continent ~= "" then info.continent else nil
end

local function resolve(): string?
	for attempt = 1, RETRIES do
		local ok, body = pcall(HttpService.GetAsync, HttpService, ENDPOINT)
		if ok then
			local decoded, info = pcall(HttpService.JSONDecode, HttpService, body)
			if decoded and info.status == "success" then
				return siteOf(info.query) or geoLabel(info)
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
