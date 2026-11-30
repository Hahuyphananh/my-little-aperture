--!strict
-- ProgressionService -- experience, levels and aperture rank advancement.
--
-- Rank is *derived progression*, not a client value: nothing a client sends can
-- set it. Advancing a rank also recomputes land capacity through ApertureService,
-- which is why this service depends on it rather than editing the aperture itself.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Constants = require(Shared:WaitForChild("Constants"))
local Types = require(Shared:WaitForChild("Types"))

local Infrastructure = script.Parent.Parent:WaitForChild("Infrastructure")
local Validation = require(Infrastructure:WaitForChild("Validation"))

local ApertureService = require(script.Parent:WaitForChild("ApertureService"))

local ProgressionService = {}
ProgressionService.Name = "ProgressionService"
ProgressionService.Dependencies = { "ApertureService" }

-- Experience needed to leave a given level. Sub-linear so later levels stay
-- reachable while still costing more than early ones.
function ProgressionService.ExperienceForLevel(level: number): number
	local safeLevel = math.max(1, math.floor(level))
	return 100 + (safeLevel - 1) * 75
end

function ProgressionService.Init(_registry: any) end

-- Grants experience. Returns how many levels were gained and whether the rank
-- advanced, so the caller can decide what to show the player.
function ProgressionService.AddExperience(profile: Types.Profile, amount: number)
	local gained = 0

	if not Validation.isPositiveInteger(amount) then
		return { levelsGained = 0, rankedUp = false, newLevel = profile.Progression.Level }
	end

	profile.Progression.Experience += amount
	profile.Progression.TotalExperience += amount

	-- Loop because one large grant may cross several levels.
	while profile.Progression.Experience >= ProgressionService.ExperienceForLevel(profile.Progression.Level) do
		profile.Progression.Experience -= ProgressionService.ExperienceForLevel(profile.Progression.Level)
		profile.Progression.Level += 1
		gained += 1
	end

	local rankedUp = false
	if ProgressionService.CanAdvanceRank(profile) then
		rankedUp = ProgressionService.AdvanceRank(profile)
	end

	return {
		levelsGained = gained,
		rankedUp = rankedUp,
		newLevel = profile.Progression.Level,
	}
end

-- A rank needs both a level floor and a banked-experience floor, so rank-ups
-- cannot be farmed by thousands of tiny grants.
function ProgressionService.CanAdvanceRank(profile: Types.Profile): boolean
	local nextRank = Constants.NextRank(profile.Aperture.Rank)
	if nextRank == nil then
		return false
	end
	local rankIndex = Constants.RankIndex(profile.Aperture.Rank) or 1
	local levelRequirement = rankIndex * 10
	local experienceRequirement = rankIndex * 500

	return profile.Progression.Level >= levelRequirement and profile.Progression.TotalExperience >= experienceRequirement
end

function ProgressionService.AdvanceRank(profile: Types.Profile): boolean
	local nextRank = Constants.NextRank(profile.Aperture.Rank)
	if nextRank == nil then
		return false
	end
	if not ApertureService.SetRank(profile, nextRank) then
		return false
	end
	profile.Progression.RankUpCount += 1
	return true
end

function ProgressionService.GetLevel(profile: Types.Profile): number
	return profile.Progression.Level
end

function ProgressionService.GetProgress(profile: Types.Profile)
	local required = ProgressionService.ExperienceForLevel(profile.Progression.Level)
	return {
		Level = profile.Progression.Level,
		Experience = profile.Progression.Experience,
		Required = required,
		Ratio = if required > 0 then math.clamp(profile.Progression.Experience / required, 0, 1) else 0,
		Rank = profile.Aperture.Rank,
		NextRank = Constants.NextRank(profile.Aperture.Rank),
	}
end

return ProgressionService
