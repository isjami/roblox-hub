local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local MarketplaceService = game:GetService("MarketplaceService")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer
local BASE_URL = "https://raw.githubusercontent.com/isjami/roblox-hub/main/games/"
local CACHE_BUST = true

-- 1. Get Game Name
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
    Size = UDim2.fromOffset(400, 260),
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

-- 4. Settings Tab (Bottom Tab)
local SettingsTab = Window:Tab({ Title = "Settings", Icon = "settings" })

SettingsTab:Keybind({
    Title = "Toggle UI",
    Desc = "Minimize / Maximize Hub",
    Default = Enum.KeyCode.RightShift,
    Callback = function() end,
    OnPressed = function()
        -- WindUI Toggle Logic
        if Window.Visible then -- Assuming standard property, otherwise use Window:Toggle()
             Window:Toggle() 
        else
             Window:Toggle()
        end
    end
})

SettingsTab:Button({
    Title = "Rejoin Server",
    Callback = function()
        game.TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, player)
    end
})
