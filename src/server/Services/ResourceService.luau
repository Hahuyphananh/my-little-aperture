--!strict
-- ResourceService -- resource points and the quantities they hold.
--
-- A resource point always belongs to a region and consumes land capacity. Adding
-- or removing one is the only way `UsedCapacity` moves, and every mutation is
-- validated here so the aperture totals can never drift from reality.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Types = require(Shared:WaitForChild("Types"))
local Utilities = require(Shared:WaitForChild("Utilities"))

local Infrastructure = script.Parent.Parent:WaitForChild("Infrastructure")
local Validation = require(Infrastructure:WaitForChild("Validation"))

local ApertureService = require(script.Parent:WaitForChild("ApertureService"))

local ResourceService = {}
ResourceService.Name = "ResourceService"
ResourceService.Dependencies = { "ApertureService" }

-- Capacity cost per resource point. Kept here rather than in Config because it is
-- a rule, not a tunable economy number.
local CAPACITY_PER_POINT = 5
ResourceService.CAPACITY_PER_POINT = CAPACITY_PER_POINT

local nextId = 0

local function generateId(): string
	nextId += 1
	return string.format("rp_%d_%d", os.time(), nextId)
end

function ResourceService.Init(_registry: any) end

function ResourceService.FindPoint(profile: Types.Profile, pointId: string): (number?, Types.ResourcePoint?)
	for index, point in ipairs(profile.Aperture.ResourcePoints) do
		if point.Id == pointId then
			return index, point
		end
	end
	return nil, nil
end

-- Total stored quantity of one resource across the whole land.
function ResourceService.GetTotal(profile: Types.Profile, resourceId: string): number
	local total = 0
	for _, point in ipairs(profile.Aperture.ResourcePoints) do
		if point.ResourceId == resourceId then
			total += math.max(0, point.Quantity)
		end
	end
	return total
end

function ResourceService.GetTotalsByResource(profile: Types.Profile): { [string]: number }
	local totals: { [string]: number } = {}
	for _, point in ipairs(profile.Aperture.ResourcePoints) do
		totals[point.ResourceId] = (totals[point.ResourceId] or 0) + math.max(0, point.Quantity)
	end
	return totals
end

-- Adds a resource point if the land can hold it. Returns the new point id.
function ResourceService.AddPoint(
	profile: Types.Profile,
	regionId: string,
	resourceId: string,
	capacity: number
): (boolean, string?, string?)
	local cleanRegion = Validation.sanitizeId(regionId)
	local cleanResource = Validation.sanitizeId(resourceId)
	if cleanRegion == nil or cleanResource == nil then
		return false, Validation.Codes.InvalidPayload, nil
	end
	if not Validation.isPositiveInteger(capacity) then
		return false, Validation.Codes.InvalidPayload, nil
	end

	-- The region must exist: a point on a phantom region would be unremovable.
	local regionExists = false
	for _, region in ipairs(profile.Aperture.Regions) do
		if region.Id == cleanRegion then
			regionExists = true
			break
		end
	end
	if not regionExists then
		return false, Validation.Codes.NotFound, nil
	end

	local reserved, reason = ApertureService.Reserve(profile, CAPACITY_PER_POINT)
	if not reserved then
		return false, reason or Validation.Codes.CapacityExceeded, nil
	end

	local point: Types.ResourcePoint = {
		Id = generateId(),
		RegionId = cleanRegion,
		ResourceId = cleanResource,
		Quantity = 0,
		Capacity = capacity,
	}
	table.insert(profile.Aperture.ResourcePoints, point)
	return true, nil, point.Id
end

function ResourceService.RemovePoint(profile: Types.Profile, pointId: string): boolean
	local index = ResourceService.FindPoint(profile, pointId)
	if index == nil then
		return false
	end
	table.remove(profile.Aperture.ResourcePoints, index)
	ApertureService.Release(profile, CAPACITY_PER_POINT)
	return true
end

-- Moves quantity into a point, bounded by its own capacity. Returns the amount
-- actually accepted, so callers can report partial fills honestly.
function ResourceService.Deposit(profile: Types.Profile, pointId: string, amount: number): number
	if not Validation.isPositiveInteger(amount) then
		return 0
	end

	local _, point = ResourceService.FindPoint(profile, pointId)
	if point == nil then
		return 0
	end

	local space = math.max(0, point.Capacity - point.Quantity)
	local accepted = math.min(space, amount)
	point.Quantity += accepted
	return accepted
end

function ResourceService.Withdraw(profile: Types.Profile, pointId: string, amount: number): number
	if not Validation.isPositiveInteger(amount) then
		return 0
	end

	local _, point = ResourceService.FindPoint(profile, pointId)
	if point == nil then
		return 0
	end

	local taken = math.min(point.Quantity, amount)
	point.Quantity -= taken
	return taken
end

function ResourceService.GetSummary(profile: Types.Profile)
	local totals = ResourceService.GetTotalsByResource(profile)
	return {
		PointCount = Utilities.countArray(profile.Aperture.ResourcePoints),
		Totals = totals,
		CapacityPerPoint = CAPACITY_PER_POINT,
	}
end

return ResourceService
