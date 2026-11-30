--!strict
-- UIController -- binds the authored StarterGui shell to profile state.
--
-- The visual tree is authored as Instances in `StarterGui.GameInterface` (see
-- default.project.json), so it is inspectable in Explorer rather than being built
-- by a script. This module only fills in text and toggles visibility.
--
-- Layout rule: sizes are scale-based with bounded offsets so the shell works on
-- phone, tablet and desktop without a second composition.

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Types = require(Shared:WaitForChild("Types"))
local Utilities = require(Shared:WaitForChild("Utilities"))

local ProfileController = require(script.Parent:WaitForChild("ProfileController"))

local UIController = {}

local gui: ScreenGui? = nil
local loading: Frame? = nil
local loadingStatus: TextLabel? = nil
local loadingFill: Frame? = nil
local main: Frame? = nil
local headerCurrency: TextLabel? = nil
local profileBody: TextLabel? = nil
local landBody: TextLabel? = nil
local footerStatus: TextLabel? = nil

local function findChild(parent: Instance?, ...: string): any
	local current = parent
	for _, name in ipairs({ ... }) do
		if current == nil then
			return nil
		end
		current = current:FindFirstChild(name)
	end
	return current
end

local function setFill(ratio: number)
	local fill = loadingFill
	if fill == nil then
		return
	end
	local clamped = math.clamp(ratio, 0, 1)
	TweenService:Create(fill, TweenInfo.new(0.35, Enum.EasingStyle.Quad), {
		Size = UDim2.fromScale(clamped, 1),
	}):Play()
end

local function setLoadingVisible(visible: boolean)
	local frame = loading
	if frame == nil then
		return
	end

	if not visible then
		frame.Visible = false
		return
	end

	frame.Visible = true
	frame.BackgroundTransparency = 1
	TweenService:Create(frame, TweenInfo.new(0.25), { BackgroundTransparency = 0 }):Play()
end

local function describeRank(rank: string): string
	-- "QiCondensation" -> "Qi Condensation"
	return (rank:gsub("(%u)", " %1"):gsub("^%s+", ""))
end

local function renderProfile(view: Types.ProfileView)
	if headerCurrency ~= nil then
		headerCurrency.Text = string.format("%s spirit stones", Utilities.formatNumber(view.Currency.SpiritStones))
	end

	if profileBody ~= nil then
		profileBody.Text = table.concat({
			string.format("%s", view.Player.DisplayName),
			string.format("Rank  %s", describeRank(view.Aperture.Rank)),
			string.format("Level %d", view.Progression.Level),
			string.format("Sessions %d", view.Statistics.SessionCount),
			string.format("Played %s", Utilities.formatDuration(view.Statistics.PlayTimeSeconds)),
		}, "\n")
	end

	if landBody ~= nil then
		local aperture = view.Aperture
		if aperture.IsGenerated then
			landBody.Text = table.concat({
				string.format("Grade  %s", describeRank(aperture.Grade)),
				string.format("Capacity  %d / %d", aperture.UsedCapacity, aperture.Capacity),
				string.format("Regions  %d", aperture.RegionCount),
				string.format("Resource points  %d", aperture.ResourcePointCount),
				string.format("Creatures  %d", aperture.CreatureCount),
				string.format("Population  %d", aperture.PopulationTotal),
			}, "\n")
		else
			-- Honest placeholder: the land genuinely does not exist yet.
			landBody.Text = table.concat({
				"Not yet formed.",
				"",
				string.format("Rank  %s", describeRank(aperture.Rank)),
				string.format("Capacity  %d", aperture.Capacity),
				"",
				"Your Blessed Land will take shape in the next phase.",
			}, "\n")
		end
	end

	if footerStatus ~= nil then
		footerStatus.Text = "Connected"
	end
end

local function onStateChanged(state: any)
	if state.Status == "connecting" or state.Status == "loading" then
		setLoadingVisible(true)
		if loadingStatus ~= nil then
			loadingStatus.Text = state.Message or "Opening your Blessed Land…"
		end
		-- Progress is deliberately vague: a progress bar that lies is worse than
		-- one that shows honest steps.
		setFill(math.min(0.85, 0.15 + state.Attempts * 0.06))
		return
	end

	if state.Status == "error" then
		setLoadingVisible(true)
		setFill(1)
		if loadingStatus ~= nil then
			loadingStatus.Text = state.Message or "Something went wrong."
			loadingStatus.TextColor3 = Color3.fromRGB(214, 122, 122)
		end
		if footerStatus ~= nil then
			footerStatus.Text = "Disconnected"
		end
		return
	end

	if state.Status == "ready" and state.Profile ~= nil then
		setFill(1)
		renderProfile(state.Profile)
		if main ~= nil then
			main.Visible = true
		end
		setLoadingVisible(false)
	end
end

function UIController.Start()
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	local screen = playerGui:WaitForChild("GameInterface", 20)
	if screen == nil then
		warn("[MLA][UI] GameInterface was not replicated; interface disabled")
		return
	end

	gui = screen :: ScreenGui
	loading = findChild(gui, "Loading") :: Frame?
	loadingStatus = findChild(gui, "Loading", "Vignette", "Status") :: TextLabel?
	loadingFill = findChild(gui, "Loading", "Vignette", "Bar", "Fill") :: Frame?
	main = findChild(gui, "Main") :: Frame?
	headerCurrency = findChild(gui, "Main", "Header", "Currency") :: TextLabel?
	profileBody = findChild(gui, "Main", "Content", "ProfilePanel", "Body") :: TextLabel?
	landBody = findChild(gui, "Main", "Content", "LandPanel", "Body") :: TextLabel?
	footerStatus = findChild(gui, "Main", "Footer", "Status") :: TextLabel?

	-- The screen survives respawn; nothing here is per-character.
	if gui ~= nil then
		gui.ResetOnSpawn = false
	end

	ProfileController.OnChanged(onStateChanged)
end

function UIController.GetScreen(): ScreenGui?
	return gui
end

return UIController
