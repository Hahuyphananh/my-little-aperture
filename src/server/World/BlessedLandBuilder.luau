--!strict
-- BlessedLandBuilder -- materialises a generated land's record into Instances.
--
-- This is the only module allowed to create world geometry. Everything it needs
-- comes from the profile: it never re-rolls anything, so what the player sees
-- always matches what was persisted.
--
-- The build is idempotent: an existing model for the same user is destroyed
-- first, which is what makes a rejoin safe.
--
-- Layout is a fixed grid keyed by UserId, so a player's land sits in the same
-- place every session instead of drifting as players join and leave.

local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Types = require(Shared:WaitForChild("Types"))

local BlessedLandBuilder = {}

local FOLDER_NAME = "BlessedLands"

local PLOT_SIZE = 96
local PLOT_SPACING = 128
local PLOT_COLUMNS = 8

local PLATE_COLOR = Color3.fromRGB(58, 62, 74)
local MARKER_COLOR = Color3.fromRGB(240, 226, 178)

-- Terrain theme -> platform tint. Unknown themes fall back to a neutral grey
-- rather than erroring, so adding a theme later cannot break an existing land.
local THEME_COLORS: { [string]: Color3 } = {
	Volcanic = Color3.fromRGB(196, 78, 58),
	Tidal = Color3.fromRGB(58, 118, 188),
	Rocky = Color3.fromRGB(138, 118, 92),
	Windswept = Color3.fromRGB(168, 196, 198),
	Verdant = Color3.fromRGB(92, 158, 96),
	Metallic = Color3.fromRGB(150, 154, 164),
	Storm = Color3.fromRGB(126, 106, 198),
	Radiant = Color3.fromRGB(226, 200, 120),
	Umbral = Color3.fromRGB(82, 72, 112),
}

local FALLBACK_COLOR = Color3.fromRGB(120, 124, 134)

local function modelName(userId: number): string
	return string.format("BlessedLand_%d", userId)
end

local function container(): Instance
	local existing = Workspace:FindFirstChild(FOLDER_NAME)
	if existing ~= nil and existing:IsA("Folder") then
		return existing
	end
	if existing ~= nil then
		existing:Destroy() -- wrong class; recreate rather than parent into it
	end
	local folder = Instance.new("Folder")
	folder.Name = FOLDER_NAME
	folder.Parent = Workspace
	return folder
end

-- Deterministic plot slot. Wrapping keeps every land inside a bounded square no
-- matter how large the UserId is.
local function plotOrigin(userId: number): Vector3
	local slot = userId % (PLOT_COLUMNS * PLOT_COLUMNS)
	local column = slot % PLOT_COLUMNS
	local row = math.floor(slot / PLOT_COLUMNS)
	return Vector3.new(column * PLOT_SPACING, 0, row * PLOT_SPACING)
end

local function colorFor(theme: string?): Color3
	if theme == nil then
		return FALLBACK_COLOR
	end
	return THEME_COLORS[theme] or FALLBACK_COLOR
end

local function makePlate(name: string, size: Vector3, position: Vector3, color: Color3, parent: Instance): Part
	local plate = Instance.new("Part")
	plate.Name = name
	plate.Anchored = true
	plate.CanCollide = false
	plate.Material = Enum.Material.SmoothPlastic
	plate.Size = size
	plate.Position = position
	plate.Color = color
	plate.TopSurface = Enum.SurfaceType.Smooth
	plate.BottomSurface = Enum.SurfaceType.Smooth
	plate.Parent = parent
	return plate
end

local function label(part: Part, text: string)
	local surface = Instance.new("SurfaceGui")
	surface.Name = "Label"
	surface.Face = Enum.NormalId.Top
	surface.CanvasSize = Vector2.new(400, 100)
	surface.Parent = part

	local textLabel = Instance.new("TextLabel")
	textLabel.Size = UDim2.fromScale(1, 1)
	textLabel.BackgroundTransparency = 1
	textLabel.Font = Enum.Font.GothamBold
	textLabel.TextScaled = true
	textLabel.TextColor3 = Color3.new(1, 1, 1)
	textLabel.Text = text
	textLabel.Parent = surface
end

-- Builds the land. Returns false when there is nothing to build, so WorldService
-- can report "not generated" instead of an empty model.
function BlessedLandBuilder.Build(profile: Types.Profile, parent: Instance?): boolean
	local regions = profile.Aperture.Regions
	if #regions == 0 then
		return false
	end

	local target = parent or container()
	local name = modelName(profile.Player.UserId)

	local previous = target:FindFirstChild(name)
	if previous ~= nil then
		previous:Destroy() -- rejoin safety: never stack two lands on one slot
	end

	local model = Instance.new("Model")
	model.Name = name
	model:SetAttribute("Grade", profile.Aperture.Grade)
	model:SetAttribute("UserId", profile.Player.UserId)

	local origin = plotOrigin(profile.Player.UserId)

	makePlate("Ground", Vector3.new(PLOT_SIZE, 2, PLOT_SIZE), origin, PLATE_COLOR, model)

	local columns = math.ceil(math.sqrt(#regions))
	local cell = PLOT_SIZE / columns
	local centers: { [string]: Vector3 } = {}

	for index, region in ipairs(regions) do
		local column = (index - 1) % columns
		local row = math.floor((index - 1) / columns)
		local center = origin + Vector3.new((column - (columns - 1) / 2) * cell, 0, (row - (columns - 1) / 2) * cell)

		local platform = makePlate(
			region.Name,
			Vector3.new(cell * 0.86, 1, cell * 0.86),
			center + Vector3.new(0, 1.5, 0),
			colorFor(region.TerrainTheme),
			model
		)
		label(platform, region.Name)
		centers[region.Id] = center
	end

	-- Markers sit on their own region, offset so several points stay distinct.
	for index, point in ipairs(profile.Aperture.ResourcePoints) do
		local center = centers[point.RegionId]
		if center ~= nil then
			local angle = (index - 1) * (math.pi / 3)
			local offset = Vector3.new(math.cos(angle) * (cell * 0.22), 0, math.sin(angle) * (cell * 0.22))
			local marker = makePlate(
				string.format("Resource_%s", point.ResourceId),
				Vector3.new(4, 3, 4),
				center + offset + Vector3.new(0, 3.5, 0),
				MARKER_COLOR,
				model
			)
			marker.Shape = Enum.PartType.Cylinder
			marker.Orientation = Vector3.new(0, 0, 90)
		end
	end

	-- Parent last: one replication with the finished tree.
	model.Parent = target
	return true
end

-- Removes a player's land. Called on leave so the slot is free for the next one.
function BlessedLandBuilder.Destroy(userId: number)
	local folder = Workspace:FindFirstChild(FOLDER_NAME)
	if folder == nil then
		return
	end
	local model = folder:FindFirstChild(modelName(userId))
	if model ~= nil then
		model:Destroy()
	end
end

BlessedLandBuilder._internal = {
	modelName = modelName,
	plotOrigin = plotOrigin,
}

return BlessedLandBuilder
