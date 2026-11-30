--!strict
-- WorldService -- the server-side representation of a player's Blessed Land.
--
-- What it owns:
--
--   * forming a starting land when a profile has none (`EnsureGenerated`)
--   * the projection from stored aperture data to the client-visible world view
--   * the registration point for world builders (`RegisterBuilder`)
--   * readiness bookkeeping so the UI can distinguish "land not generated yet"
--     from "land generated but not streamed"
--
-- Generation is delegated: World/LandGenerator decides *what* the land is and
-- World/BlessedLandBuilder decides what it looks like. Nothing outside those two
-- creates world geometry, so there is exactly one place that could leak
-- Instances into the persisted profile (there must be none).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Types = require(Shared:WaitForChild("Types"))
local Utilities = require(Shared:WaitForChild("Utilities"))

local Services = script.Parent
local ApertureService = require(Services:WaitForChild("ApertureService"))
local DataService = require(Services:WaitForChild("DataService"))
local PlayerService = require(Services:WaitForChild("PlayerService"))

local WorldFolder = script.Parent.Parent:WaitForChild("World")
local LandGenerator = require(WorldFolder:WaitForChild("LandGenerator"))
local BlessedLandBuilder = require(WorldFolder:WaitForChild("BlessedLandBuilder"))

local WorldService = {}
WorldService.Name = "WorldService"
WorldService.Dependencies = { "ApertureService", "DataService", "PlayerService" }

export type Builder = (profile: Types.Profile, parent: Instance?) -> boolean

local builders: { [string]: Builder } = {}
local readyPlayers: { [number]: boolean } = {}
local logger: any = nil

function WorldService.Init(registry: any)
	logger = registry:GetLogger():Child("World")
	-- Registered in Init, not Start, so a build is never attempted without a
	-- builder available.
	WorldService.RegisterBuilder("BlessedLand", BlessedLandBuilder.Build)
end

-- Forms the land if the profile has none yet, then materialises its geometry.
-- Returns true when this player's world is ready.
function WorldService.EnsureGenerated(player: Player, profile: Types.Profile): boolean
	if ApertureService.IsGenerated(profile) then
		local rebuilt = WorldService.Build(profile, nil)
		return rebuilt
	end

	local generated, reason = LandGenerator.Generate(profile)
	if not generated then
		logger:Warn("could not form a land for %s (%d): %s", player.Name, player.UserId, tostring(reason))
		return false
	end

	-- Regions and resource points are real progress: make sure they are persisted
	-- even if the player leaves moments later.
	DataService.MarkDirty(player)
	logger:Info(
		"formed %s land for %s (%d): %d region(s)",
		profile.Aperture.Grade,
		player.Name,
		player.UserId,
		#profile.Aperture.Regions
	)

	local built = WorldService.Build(profile, nil)
	return built
end

function WorldService.Start()
	-- Registered in Start so every service is initialised before a profile can
	-- arrive (PlayerService only fires callbacks once it is running).
	PlayerService.OnProfileReady(function(player: Player, profile: Types.Profile)
		WorldService.EnsureGenerated(player, profile)
	end)

	PlayerService.OnProfileReleased(function(player: Player)
		WorldService.MarkUnloaded(player.UserId)
		BlessedLandBuilder.Destroy(player.UserId)
	end)
end

-- Registers a world builder. The generation phase will call this with its own
-- implementation; the foundation ships with none, which is why every player is
-- reported as "not generated" rather than showing an empty world.
function WorldService.RegisterBuilder(name: string, builder: Builder): boolean
	if builders[name] ~= nil then
		return false
	end
	builders[name] = builder
	return true
end

function WorldService.HasBuilder(): boolean
	for _ in pairs(builders) do
		return true
	end
	return false
end

-- Runs every registered builder for a profile. Returns false when the land has
-- not been generated yet, which is the normal state in this phase.
function WorldService.Build(profile: Types.Profile, parent: Instance?): (boolean, string?)
	if not ApertureService.IsGenerated(profile) then
		return false, "not generated"
	end

	local built = false
	for name, builder in pairs(builders) do
		local ok, err = pcall(builder, profile, parent)
		if not ok then
			return false, string.format("builder %s failed: %s", name, tostring(err))
		end
		built = true
	end

	readyPlayers[profile.Player.UserId] = built
	if built then
		return true, nil
	end
	return false, "no builder registered"
end

function WorldService.MarkUnloaded(userId: number)
	readyPlayers[userId] = nil
end

function WorldService.IsReady(userId: number): boolean
	return readyPlayers[userId] == true
end

-- The client-visible world view. Counts and identity only: the client never needs
-- the entity tables to render the shell, and later phases can add a dedicated
-- streaming contract rather than widening this one.
function WorldService.GetView(profile: Types.Profile)
	local summary = ApertureService.GetSummary(profile)
	return {
		Rank = summary.Rank,
		Grade = summary.Grade,
		Capacity = summary.Capacity,
		UsedCapacity = summary.UsedCapacity,
		IsGenerated = summary.IsGenerated,
		RegionCount = summary.RegionCount,
		ResourcePointCount = summary.ResourcePointCount,
		CreatureCount = summary.CreatureCount,
		PopulationTotal = summary.PopulationTotal,
		HistoryCount = Utilities.countArray(profile.Aperture.WorldHistory),
	}
end

return WorldService
