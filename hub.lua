local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local player = Players.LocalPlayer

local BASE_URL = "https://raw.githubusercontent.com/isjami/roblox-hub/main/games/"
local CACHE_BUST = true

local function fetchScript(url: string): string?
	local finalUrl = CACHE_BUST and (url .. (url:find("?", 1, true) and "&" or "?") .. "t=" .. os.clock()) or url
	local ok, body = pcall(function()
		return game:HttpGet(finalUrl)
	end)
	if not ok or type(body) ~= "string" or #body == 0 then
		return nil
	end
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
	if hl and hl:IsA("Highlight") and hl.Adornee then
		return hl.Adornee
	end
	local finishes = workspace:FindFirstChild("Finishes")
	return finishes and finishes:FindFirstChild("0")
end

local WindUI = loadWindUI()
if not WindUI then
	warn("[Hub] Failed to load WindUI.")
	return
end

local Window = WindUI:CreateWindow({
	Title = "Script Hub",
	Icon = "layers",
	Folder = "ScriptHub",
	Size = UDim2.fromOffset(360, 220),
})

-- Shared context passed to every per-game module
local ctx = {
	WindUI = WindUI,
	Window = Window,
	Players = Players,
	player = player,
	HttpService = HttpService,
	getFinishTarget = getFinishTarget,
}

local placeUrl = ("%s%d.lua"):format(BASE_URL, game.PlaceId)
local gameCode = fetchScript(placeUrl)

if gameCode then
	local fn, err = loadstring(gameCode)
	if fn then
		task.spawn(fn, ctx)
	else
		warn("[Hub] Compile error for " .. game.PlaceId .. ": " .. tostring(err))
	end
else
	local fallback = fetchScript(BASE_URL .. "default.lua")
	if fallback then
		local fn = loadstring(fallback)
		if fn then task.spawn(fn, ctx) end
	else
		local Tab = Window:Tab({ Title = "Info", Icon = "info" })
		Tab:Paragraph({
			Title = "Unsupported Game",
			Desc = ("No script found for PlaceId %d."):format(game.PlaceId),
		})
	end
end
