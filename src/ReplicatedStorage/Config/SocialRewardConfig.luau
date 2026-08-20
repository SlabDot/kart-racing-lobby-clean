--!strict
--@title: SocialRewardConfig
--[[@description:
	The lobby TV's one-time "join the group, like the game" reward -- the LikeRewards SurfaceGui adorned
	to Workspace.Lobby.TvRewards.Screen. Shared so the client raises the join sheet on the same id the
	server checks membership against.
]]

local ShopConfig = require(script.Parent.ShopConfig)

local SocialRewardConfig = {}

-- The "Based Racers" community. A wrong id here pays nobody rather than everybody: IsInGroup is the
-- only real check in the flow, so 0 (or a typo) closes the reward instead of opening it.
SocialRewardConfig.GroupId = 1066238212

SocialRewardConfig.Remote = "ClaimSocialReward"
SocialRewardConfig.RateSeconds = 1

SocialRewardConfig.Grant = {
	volts = 50,
	items = { crate_basic = 2 },
} :: ShopConfig.Grant

-- Profile fields (DataTemplate). Claimed is the one-time gate. Liked records that the player has been
-- asked about the like ONCE: a like cannot be read from a server -- there is no API for it -- so the
-- prompt is the whole check, and the press after it pays out.
SocialRewardConfig.ClaimedField = "GroupRewardClaimed"
SocialRewardConfig.LikeAskedField = "GroupRewardLikeAsked"

-- What the client does with each refusal, so the server names the beat rather than the client
-- inferring it from a message string.
SocialRewardConfig.State = table.freeze({
	Group = "group", -- not a member: send them to the group page
	Like = "like", -- member, first press: the like prompt
	Claimed = "claimed",
	Error = "error",
})

-- The fallback for a client with no join sheet (GroupService:PromptJoinAsync); the sheet is the path
-- everyone else takes, since a browser hop loses a phone player to the login page.
function SocialRewardConfig.groupUrl(): string
	return `https://www.roblox.com/groups/{SocialRewardConfig.GroupId}`
end

return SocialRewardConfig
