--!strict
-- WorldService -- the server-side representation of a player's Blessed Land.
--
-- This phase deliberately contains NO terrain generation. What it does own:
--
--   * the projection from stored aperture data to the client-visible world view
--   * the place where the generation phase will plug in (`RegisterBuilder`)
--   * readiness bookkeeping so the UI can distinguish "land not generated yet"
--     from "land generated but not streamed"
--
-- When generation lands, a builder is registered here and `Build` materialises
-- the serialised regions into Instances. Nothing outside this module should
-- create world geometry, so there is exactly one place that can leak Instances
-- into the persisted profile (there must be none).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Types = require(Shared:WaitForChild("Types"))
local Utilities = require(Shared:WaitForChild("Utilities"))

local ApertureService = require(script.Parent:WaitForChild("ApertureService"))

local WorldService = {}
WorldService.Name = "WorldService"
WorldService.Dependencies = { "ApertureService" }

export type Builder = (profile: Types.Profile, parent: Instance?) -> boolean

local builders: { [string]: Builder } = {}
local readyPlayers: { [number]: boolean } = {}

function WorldService.Init(_registry: any) end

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
