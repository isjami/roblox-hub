local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local MarketplaceService = game:GetService("MarketplaceService")
local UserInputService = game:GetService("UserInputService")
local TeleportService = game:GetService("TeleportService")

local player = Players.LocalPlayer
local BASE_URL = "https://raw.githubusercontent.com/isjami/roblox-hub/main/games/"
local CACHE_BUST = true

-- 1. Get Game Name for Subtitle
local gameName = "Unknown Game"
pcall(function()
	local info = MarketplaceService:GetProductInfo(game.PlaceId)
	if info and info.Name then gameName = info.Name end
end)

local function fetchScript(url)
	local finalUrl = CACHE_BUST and (url .. (url:find("?", 1, true) and "&" or "?") .. "t=" .. tostring(os.clock())) or url
	local ok, body = pcall(function() return game:HttpGet(finalUrl) end)
	if not ok or type(body) ~= "string" or #body == 0 then return nil end
	if body:match("^%s*404:%s*Not%s+Found") then return nil end
	return body
end

local function loadWindUI()
	local src = fetchScript("https://github.com/Footagesus/WindUI/releases/latest/download/main.lua")
	return src and loadstring(src)() or nil
end

local function getFinishTarget()
	local gui = player:FindFirstChild("PlayerGui")
	local container = gui and gui:FindFirstChild("FinishHighlightContainer")
	local hl = container and container:FindFirstChild("NextFinishHighlight")
	if hl and hl:IsA("Highlight") and hl.Adornee then return hl.Adornee end
	local finishes = workspace:FindFirstChild("Finishes")
	return finishes and finishes:FindFirstChild("0")
end

local WindUI = loadWindUI()
if not WindUI then warn("[Hub] Failed to load WindUI.") return end

-- 2. Create Window (NAMED "Jami's Hub")
local Window = WindUI:CreateWindow({
	Title = "Jami's Hub",
	SubTitle = gameName,
	Icon = "sparkles",
	Folder = "JamisHub",
	Size = UDim2.fromOffset(420, 280),
})

local ctx = {
	WindUI = WindUI,
	Window = Window,
	Players = Players,
	player = player,
	HttpService = HttpService,
	getFinishTarget = getFinishTarget,
}

local function runModule(code, label)
	local fn, err = loadstring(code)
	if not fn then warn("[Hub] Compile error ("..label.."):", err) return false end
	local ok, mod = pcall(fn)
	if not ok then warn("[Hub] Load error ("..label.."):", mod) return false end
	if type(mod) ~= "function" then warn("[Hub] Invalid module ("..label..")") return false end
	local ran, runErr = pcall(mod, ctx)
	if not ran then warn("[Hub] Runtime error ("..label.."):", runErr) return false end
	return true
end

-- 3. Load Game Module (Top Tab)
local placeUrl = ("%s%d.lua"):format(BASE_URL, game.PlaceId)
local gameCode = fetchScript(placeUrl)
local hasGameScript = false

if gameCode then
	hasGameScript = runModule(gameCode, tostring(game.PlaceId))
end

if not hasGameScript then
	local fallback = fetchScript(BASE_URL .. "default.lua")
	if not (fallback and runModule(fallback, "default")) then
		local Tab = Window:Tab({ Title = "Info", Icon = "info" })
		Tab:Paragraph({ Title = "Unsupported Game", Desc = "No script found for " .. gameName })
	end
end

-- 4. Settings Tab (WITH YOUR FIX)
local SettingsTab = Window:Tab({ Title = "Settings", Icon = "settings" })

local toggleKey = Enum.KeyCode.RightShift
local isVisible = true

local function parseKeyCode(key)
	if typeof(key) == "EnumItem" and key.EnumType == Enum.KeyCode then
		return key
	end
	if type(key) == "string" then
		local clean = key:gsub("^Enum%.KeyCode%.", "")
		if Enum.KeyCode[clean] then return Enum.KeyCode[clean] end
		local upper = clean:upper()
		if Enum.KeyCode[upper] then return Enum.KeyCode[upper] end
	end
	return nil
end

local function toggleWindow()
	isVisible = not isVisible
	for _, method in ipairs({ "Toggle", "Minimize" }) do
		if type(Window[method]) == "function" then
			if pcall(function() Window[method](Window) end) then return end
		end
	end

	local roots = {}
	if typeof(gethui) == "function" then
		pcall(function() table.insert(roots, gethui()) end)
	end
	pcall(function() table.insert(roots, game:GetService("CoreGui")) end)
	table.insert(roots, player:WaitForChild("PlayerGui"))

	for _, root in ipairs(roots) do
		for _, gui in ipairs(root:GetChildren()) do
			if gui:IsA("ScreenGui") and (gui.Name:find("WindUI") or gui:FindFirstChild("Jami's Hub", true)) then
				gui.Enabled = isVisible
				return
			end
		end
	end

	if Window.Frame and Window.Frame:IsA("GuiObject") then
		Window.Frame.Visible = isVisible
	end
end

SettingsTab:Keybind({
	Title = "Toggle UI",
	Desc = "Minimize / Maximize Hub (Default: RightShift)",
	Default = "RightShift",
	Callback = function(key)
		local kc = parseKeyCode(key)
		if kc then toggleKey = kc end
	end,
})

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed then return end
	if input.KeyCode == toggleKey then
		toggleWindow()
	end
end)

SettingsTab:Button({
	Title = "Rejoin Server",
	Desc = "Teleport to the same server instance",
	Callback = function()
		TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, player)
	end,
})
