--!strict
-- ApertureService -- the Blessed Land's capacity and composition records.
--
-- Owns the rules that decide how much a land can hold and how much is in use.
-- It does NOT generate terrain; the generation phase will call
-- `RecalculateCapacity` and populate `Regions`/`ResourcePoints` through the
-- ResourceService.
--
-- Capacity is derived, never trusted from the client and never hand-edited:
-- every mutation goes through `Reserve` / `Release`, which keep
-- `UsedCapacity` consistent with the entities that actually exist.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Config = require(Shared:WaitForChild("Config"))
local Constants = require(Shared:WaitForChild("Constants"))
local Types = require(Shared:WaitForChild("Types"))
local Utilities = require(Shared:WaitForChild("Utilities"))

local Validation = require(script.Parent.Parent:WaitForChild("Infrastructure"):WaitForChild("Validation"))

local ApertureService = {}
ApertureService.Name = "ApertureService"
ApertureService.Dependencies = {}

function ApertureService.Init(_registry: any) end

-- Capacity implied by the current rank and grade.
function ApertureService.GetCapacity(profile: Types.Profile): number
	return Constants.CapacityFor(profile.Aperture.Rank, profile.Aperture.Grade)
end

-- Recomputes and stores capacity after a rank or grade change. Returns the delta
-- so the caller can log or notify the player.
function ApertureService.RecalculateCapacity(profile: Types.Profile): number
	local previous = profile.Aperture.Capacity
	local capacity = ApertureService.GetCapacity(profile)
	profile.Aperture.Capacity = capacity
	-- A capacity shrink must not leave UsedCapacity above the ceiling.
	profile.Aperture.UsedCapacity = math.min(profile.Aperture.UsedCapacity, capacity)
	return capacity - previous
end

function ApertureService.GetUsedCapacity(profile: Types.Profile): number
	return profile.Aperture.UsedCapacity
end

function ApertureService.GetFreeCapacity(profile: Types.Profile): number
	return math.max(0, profile.Aperture.Capacity - profile.Aperture.UsedCapacity)
end

function ApertureService.HasCapacity(profile: Types.Profile, amount: number): boolean
	if not Validation.isNonNegativeInteger(amount) then
		return false
	end
	return ApertureService.GetFreeCapacity(profile) >= amount
end

-- Reserves capacity for an entity that will be committed by the caller. Fails
-- closed: an invalid or oversized request changes nothing.
function ApertureService.Reserve(profile: Types.Profile, amount: number): (boolean, string?)
	if not Validation.isFiniteNumber(amount) or amount <= 0 or amount % 1 ~= 0 then
		return false, Validation.Codes.InvalidPayload
	end
	if not ApertureService.HasCapacity(profile, amount) then
		return false, Validation.Codes.CapacityExceeded
	end
	profile.Aperture.UsedCapacity += amount
	return true, nil
end

function ApertureService.Release(profile: Types.Profile, amount: number): boolean
	if not Validation.isNonNegativeInteger(amount) then
		return false
	end
	profile.Aperture.UsedCapacity = math.max(0, profile.Aperture.UsedCapacity - amount)
	return true
end

-- True once the generation phase has produced a real grade and at least one
-- region. Used by the UI to decide between "placeholder" and real land data.
function ApertureService.IsGenerated(profile: Types.Profile): boolean
	return profile.Aperture.Grade ~= Config.Aperture.DefaultGrade and Utilities.countArray(profile.Aperture.Regions) > 0
end

function ApertureService.GetRank(profile: Types.Profile): Types.ApertureRank
	return profile.Aperture.Rank
end

function ApertureService.GetGrade(profile: Types.Profile): Types.BlessedLandGrade
	return profile.Aperture.Grade
end

-- Sets the rank and keeps derived capacity in sync. Server-internal: no remote
-- may call this directly.
function ApertureService.SetRank(profile: Types.Profile, rank: string): boolean
	if not Constants.IsValidRank(rank) then
		return false
	end
	profile.Aperture.Rank = rank :: Types.ApertureRank
	ApertureService.RecalculateCapacity(profile)
	return true
end

-- Sets the grade (used by the future generation phase) and resyncs capacity.
function ApertureService.SetGrade(profile: Types.Profile, grade: string): boolean
	if not Constants.IsValidGrade(grade) then
		return false
	end
	profile.Aperture.Grade = grade :: Types.BlessedLandGrade
	ApertureService.RecalculateCapacity(profile)
	return true
end

-- The projection the UI and WorldService consume. Counts only; the client never
-- receives the raw entity tables.
function ApertureService.GetSummary(profile: Types.Profile)
	local aperture = profile.Aperture
	return {
		Rank = aperture.Rank,
		RankIndex = Constants.RankIndex(aperture.Rank) or 1,
		Grade = aperture.Grade,
		Capacity = aperture.Capacity,
		UsedCapacity = aperture.UsedCapacity,
		FreeCapacity = ApertureService.GetFreeCapacity(profile),
		IsGenerated = ApertureService.IsGenerated(profile),
		RegionCount = Utilities.countArray(aperture.Regions),
		ResourcePointCount = Utilities.countArray(aperture.ResourcePoints),
		CreatureCount = Utilities.countArray(aperture.Creatures),
		PopulationTotal = Utilities.sumField(aperture.Population, "Count"),
	}
end

return ApertureService
