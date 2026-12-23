-- hub.lua | Jami's Hub loader

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local MarketplaceService = game:GetService("MarketplaceService")
local TeleportService = game:GetService("TeleportService")

local HUB_NAME = "Jami's Hub"
local BASE_URL = "https://raw.githubusercontent.com/isjami/roblox-hub/main/games/"
local WINDUI_URL = "https://github.com/Footagesus/WindUI/releases/latest/download/main.lua"
local DEFAULT_KEY = "RightShift"
local MODULE_TIMEOUT = 45 -- seconds before Settings loads anyway

local player = Players.LocalPlayer

-- ==========================================
-- CLOSE A PREVIOUS RUN
-- ==========================================

for _, name in ipairs({ "JamiHubCleanup", "JamiHubClose" }) do
	if type(_G[name]) == "function" then
		pcall(_G[name])
	end
	_G[name] = nil
end

-- ==========================================
-- LOADING
-- ==========================================

-- Returns the code, or nil and the reason
local function fetch(url)
	local ok, body = pcall(function() return game:HttpGet(url) end)
	if not ok then return nil, tostring(body) end
	if type(body) ~= "string" or body == "" then return nil, "empty response" end
	if body:match("^%s*404:%s*Not%s+Found") then return nil, "404" end
	return body
end

-- Skips GitHub's cache so new pushes show up sooner
local function fetchGameFile(fileName)
	return fetch(BASE_URL .. fileName .. "?t=" .. os.time())
end

local function loadWindUI()
	local code, reason = fetch(WINDUI_URL)
	if not code then return nil, reason end
	local fn, compileError = loadstring(code, "=WindUI")
	if not fn then return nil, compileError end
	local ok, result = pcall(fn)
	if not ok then return nil, result end
	return result
end

local WindUI, windError = loadWindUI()
if not WindUI then
	warn("[Hub] Failed to load WindUI:", windError)
	return
end

-- ==========================================
-- WINDOW
-- ==========================================

local gameName = "Unknown Game"
pcall(function()
	gameName = MarketplaceService:GetProductInfo(game.PlaceId).Name or gameName
end)

local Window = WindUI:CreateWindow({
	Title = HUB_NAME,
	Author = gameName,
	Icon = "sparkles",
	Folder = "JamisHub",
	Size = UDim2.fromOffset(520, 380),
})

_G.JamiHubClose = function()
	pcall(function() Window:Destroy() end)
end

-- Set early so the key works while the game script loads
Window:SetToggleKey(Enum.KeyCode[DEFAULT_KEY])

local function notify(text)
	print("[Hub]", text)
	pcall(function()
		WindUI:Notify({ Title = HUB_NAME, Content = text, Duration = 5 })
	end)
end

-- ==========================================
-- SHARED WITH GAME SCRIPTS
-- ==========================================

local function getFinishTarget()
	local gui = player:FindFirstChild("PlayerGui")
	local container = gui and gui:FindFirstChild("FinishHighlightContainer")
	local highlight = container and container:FindFirstChild("NextFinishHighlight")
	if highlight and highlight:IsA("Highlight") and highlight.Adornee then
		return highlight.Adornee
	end
	local finishes = workspace:FindFirstChild("Finishes")
	return finishes and finishes:FindFirstChild("0")
end

local ctx = {
	WindUI = WindUI,
	Window = Window,
	Players = Players,
	player = player,
	HttpService = HttpService,
	notify = notify,
	gameName = gameName,
	getFinishTarget = getFinishTarget,
}

-- ==========================================
-- RUN THE GAME SCRIPT
-- ==========================================

local getIdentity = getthreadidentity or getidentity
local setIdentity = setthreadidentity or setidentity
local originalIdentity = nil
if getIdentity then
	pcall(function() originalIdentity = getIdentity() end)
end

local function runModule(code, label)
	local fn, compileError = loadstring(code, "=" .. label)
	if not fn then
		warn("[Hub] Compile error (" .. label .. "):", compileError)
		return false
	end

	-- Runs in its own thread so it can't block or break the hub
	local finished, ok, err = false, false, nil
	task.spawn(function()
		ok, err = pcall(function()
			local module = fn()
			assert(type(module) == "function", "file must return a function")
			module(ctx)
		end)
		finished = true
		if not ok then warn("[Hub] Error (" .. label .. "):", err) end
	end)

	local deadline = os.clock() + MODULE_TIMEOUT
	while not finished and os.clock() < deadline do
		task.wait()
	end
	if setIdentity and originalIdentity then
		pcall(setIdentity, originalIdentity)
	end

	if not finished then
		warn("[Hub] " .. label .. " is still loading. Continuing without waiting.")
		return true
	end
	return ok
end

local fileName = string.format("%d.lua", game.PlaceId)
local gameCode, reason = fetchGameFile(fileName)
local loaded = false

if gameCode then
	loaded = runModule(gameCode, fileName)
	if not loaded then
		notify("The script for " .. gameName .. " has an error. Check the console (F9).")
	end
else
	print("[Hub] No game script loaded for " .. fileName .. ":", reason)
end

if not loaded then
	local fallback = fetchGameFile("default.lua")
	if not (fallback and runModule(fallback, "default.lua")) then
		local InfoTab = Window:Tab({ Title = "Info", Icon = "info" })
		InfoTab:Paragraph({
			Title = gameCode and "Script Error" or "Unsupported Game",
			Desc = gameCode and "The script for " .. gameName .. " failed to load. Check the console (F9)."
				or "No script found for " .. gameName .. " (" .. fileName .. ")",
		})
	end
end

-- ==========================================
-- SETTINGS
-- ==========================================

local SettingsTab = Window:Tab({ Title = "Settings", Icon = "settings" })

SettingsTab:Keybind({
	Title = "Toggle UI",
	Desc = "Show or hide the hub",
	Value = DEFAULT_KEY,
	Callback = function(key)
		local name = typeof(key) == "EnumItem" and key.Name or tostring(key)
		local ok, keyCode = pcall(function() return Enum.KeyCode[name] end)
		if ok and keyCode then Window:SetToggleKey(keyCode) end
	end,
})

SettingsTab:Button({
	Title = "Rejoin Server",
	Desc = "Rejoins this server",
	Callback = function()
		TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, player)
	end,
})
