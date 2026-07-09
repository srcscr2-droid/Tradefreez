local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local CoreGui = game:GetService("CoreGui")
local UserInputService = game:GetService("UserInputService")
local LocalPlayer = Players.LocalPlayer

local Config = {
    Debug = true,
    HookNamecall = true,
    ForceAcceptMethods = true,
    AcceptSpamCount = 10,
    AcceptSpamDelay = 0.05,
    AutoDetectTrade = true,
}

local function log(tag, msg)
    if Config.Debug then print(string.format("[TRADE:%s] %s", tostring(tag), tostring(msg))) end
end
local function warnLog(tag, msg)
    warn(string.format("[TRADE:%s] %s", tostring(tag), tostring(msg)))
end

local function findFirst(parent, patterns, instanceType)
    for _, pattern in ipairs(patterns) do
        local lowerPattern = pattern:lower()
        for _, obj in ipairs(parent:GetDescendants()) do
            if not instanceType or obj:IsA(instanceType) then
                if obj.Name:lower():find(lowerPattern) then
                    return obj
                end
            end
        end
    end
    return nil
end

local TradeRemotes = { events = {}, functions = {}, tradeRelated = {} }

local function scanAllRemotes()
    log("SCAN", "Scanning remotes...")
    TradeRemotes = { events = {}, functions = {}, tradeRelated = {} }
    local searchTargets = { ReplicatedStorage, game:GetService("Workspace"), game:GetService("StarterGui"), game:GetService("StarterPlayer") }

    for _, target in ipairs(searchTargets) do
        pcall(function()
            for _, obj in ipairs(target:GetDescendants()) do
                local nameLower = obj.Name:lower()
                local isTrade = nameLower:find("trade") or nameLower:find("accept") or nameLower:find("confirm") or nameLower:find("item") or nameLower:find("invite") or nameLower:find("decline") or nameLower:find("cancel") or nameLower:find("exchange") or nameLower:find("offer")
                if obj:IsA("RemoteEvent") then
                    table.insert(TradeRemotes.events, obj)
                    if isTrade then table.insert(TradeRemotes.tradeRelated, obj) end
                elseif obj:IsA("RemoteFunction") then
                    table.insert(TradeRemotes.functions, obj)
                    if isTrade then table.insert(TradeRemotes.tradeRelated, obj) end
                end
            end
        end)
    end
    log("SCAN", string.format("Events: %d, Functions: %d, Trade: %d", #TradeRemotes.events, #TradeRemotes.functions, #TradeRemotes.tradeRelated))
end

local function categorizeTradeRemotes()
    local cat = { sendTrade={},}, acceptTrade={}, declineTrade={}, updateTrade={}, addItem={}, removeItem={}, confirmTrade={}, cancelTrade={}, unknown={} }
    for _, remote in ipairs(TradeRemotes.tradeRelated) do
        local n = remote.Name:lower()
        if n:find("send") and n:find("trade") then table.insert(cat.sendTrade, remote)
        elseif n:find("accept") then table.insert(cat.acceptTrade, remote)
        elseif n:find("decline") then table.insert(cat.declineTrade, remote)
        elseif n:find("update") and (n:find("trade") or n:find("item")) then table.insert(cat.updateTrade, remote)
        elseif n:find("add") and n:find("item") then table.insert(cat.addItem, remote)
        elseif n:find("remove") and n:find("item") then table.insert(cat.removeItem, remote)
        elseif n:find("confirm") then table.insert(cat.confirmTrade, remote)
        elseif n:find("cancel") then table.insert(cat.cancelTrade, remote)
        else table.insert(cat.unknown, remote) end
    end
    return cat
end

local TradeGUI = nil
local TradeState = {
    active = false, partner = nil, partnerId = nil,
    myItems = {}, partnerItems = {},
    frozen = false, snapshotTaken = false,
    mySideSnapshot = {}, partnerSideSnapshot = {},
    partnerForcedAccept = false, myAcceptForced = false,
}

local function findTradeGUI()
    local playerGui = LocalPlayer:WaitForChild("PlayerGui")
    local names = {"TradeGUI", "TradeFrame", "TradeUI", "TradeSystem", "TradeWindow", "TradePanel", "Trade", "TradeMenu", "ExchangeGUI", "OfferGUI"}
    for _, name in ipairs(names) do
        local gui = playerGui:FindFirstChild(name, true)
        if gui then return gui end
    end
    for _, child in ipairs(playerGui:GetDescendants()) do
        if child:IsA("ScreenGui") or child:IsA("Frame") then
            for _, desc in ipairs(child:GetDescendants()) do
                if (desc:IsA("TextLabel") or desc:IsA("TextButton")) and (desc.Text:lower():find("trade") or desc.Text:lower():find("accept") or desc.Text:lower():find("offer")) then
                    return child
                end
            end
        end
    end
    return nil
end

local function findTradeSides(gui)
    local mySide, partnerSide
    local myNames = {"MySide", "YourSide", "YourItems", "Player1", "SelfSide", "MyItems", "LeftSide", "MyOffer"}
    local partnerNames = {"TheirSide", "PartnerSide", "OtherItems", "Player2", "OpponentSide", "TheirItems", "RightSide", "TheirOffer"}
    for _, name in ipairs(myNames) do mySide = mySide or gui:FindFirstChild(name, true) end
    for _, name in ipairs(partnerNames) do partnerSide = partnerSide or gui:FindFirstChild(name, true) end
    if not mySide or not partnerSide then
        local frames = {}
        for _, child in ipairs(gui:GetDescendants()) do
            if child:IsA("Frame") and (child.Name:lower():find("side") or child.Name:lower():find("panel")) then
                table.insert(frames, child)
            end
        end
        if #frames >= 2 then mySide = mySide or frames[1]; partnerSide = partnerSide or frames[2] end
    end
    return mySide, partnerSide
end

local function findTradeButtons(gui)
    local acceptBtn, declineBtn, confirmBtn, cancelBtn
    for _, child in ipairs(gui:GetDescendants()) do
        if child:IsA("TextButton") or child:IsA("ImageButton") then
            local n = child.Name:lower()
            local t = child:IsA("TextButton") and child.Text:lower() or ""
            if n:find("accept") or t:find("accept") then acceptBtn = acceptBtn or child
            elseif n:find("decline") or t:find("decline") or t:find("reject") then declineBtn = declineBtn or child
            elseif n:find("confirm") or t:find("confirm") then confirmBtn = confirmBtn or child
            elseif n:find("cancel") or t:find("cancel") then cancelBtn = cancelBtn or child end
        end
    end
    return acceptBtn, declineBtn, confirmBtn, cancelBtn
end

local function extractItemsFromSide(side)
    local items = {}
    if not side then return items end
    for _, child in ipairs(side:GetDescendants()) do
        local data = {}
        for _, prop in ipairs({"ItemName", "Name", "WeaponName", "Item", "Title"}) do
            local label = child:FindFirstChild(prop, true)
            if label and (label:IsA("TextLabel") or label:IsA("TextBox")) and label.Text ~= "" then data.name = label.Text break end
        end
        for _, prop in ipairs({"ItemIcon", "Icon", "Image", "ItemImage", "Thumbnail"}) do
            local img = child:FindFirstChild(prop, true)
            if img and img:IsA("ImageLabel") and img.Image ~= "" then data.icon = img.Image break end
        end
        data.frameName = child.Name
        data.id = child:GetAttribute("ItemId") or child:GetAttribute("UUID") or child.Name
        if data.name and data.name ~= "" then table.insert(items, data) end
    end
    return items
end

local function snapshotSide(side)
    local snapshot = {}
    if not side then return snapshot end
    for _, child in ipairs(side:GetDescendants()) do
        local entry = { className = child.ClassName, name = child.Name, properties = {} }
        pcall(function()
            if child:IsA("TextLabel") or child:IsA("TextBox") then
                entry.properties.Text = child.Text
                entry.properties.TextColor3 = child.TextColor3
                entry.properties.TextSize = child.TextSize
                entry.properties.Visible = child.Visible
                entry.properties.Font = child.Font
            elseif child:IsA("ImageLabel") or child:IsA("ImageButton") then
                entry.properties.Image = child.Image
                entry.properties.ImageColor3 = child.ImageColor3
                entry.properties.Visible = child.Visible
            elseif child:IsA("Frame") or child:IsA("ScrollingFrame") then
                entry.properties.Visible = child.Visible
                entry.properties.BackgroundColor3 = child.BackgroundColor3
                entry.properties.BackgroundTransparency = child.BackgroundTransparency
                entry.properties.Size = child.Size
                entry.properties.Position = child.Position
            end
        end)
        table.insert(snapshot, entry)
    end
    return snapshot
end

local function restoreSideSnapshot(side, snapshot)
    if not side or not snapshot then return end
    local currentByName = {}
    for _, child in ipairs(side:GetDescendants()) do
        local key = child.Name .. "_" .. child.ClassName
        if not currentByName[key] then currentByName[key] = child end
    end
    for _, entry in ipairs(snapshot) do
        local key = entry.name .. "_" .. entry.className
        local child = currentByName[key]
        if child then
            pcall(function()
                for prop, value in pairs(entry.properties) do child[prop] = value end
            end)
        end
    end
end

local sideUpdateBlockers = {}
local function blockSideUpdates(side)
    if not side or sideUpdateBlockers[side] then return end
    local blocker = {}
    blocker.connection = side.DescendantAdded:Connect(function(descendant)
        pcall(function() if descendant:IsA("Frame") then descendant.Visible = false end end)
    end)
    sideUpdateBlockers[side] = blocker
end
local function unblockSideUpdates(side)
    local blocker = sideUpdateBlockers[side]
    if blocker then
        if blocker.connection then blocker.connection:Disconnect() end
        sideUpdateBlockers[side] = nil
    end
end

local HookState = { active = false, loggedRemotes = {} }
local function installNamecallHook()
    if HookState.active then return end
    if not hookmetamethod then return end
    local mt = getrawmetatable(game)
    local oldNamecall = mt.__namecall
    setreadonly(mt, false)
    hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
        local method = getnamecallmethod()
        if method == "FireServer" and self:IsA("RemoteEvent") then
            local rname = self.Name:lower()
            if TradeState.frozen and rname:find("remove") and rname:find("item") then return nil end
            if Config.Debug and (rname:find("trade") or rname:find("accept") or rname:find("item") or rname:find("confirm")) then
                if not HookState.loggedRemotes[self.Name] then
                    HookState.loggedRemotes[self.Name] = { fullName = self:GetFullName(), callCount = 1 }
                    log("NAMECALL", "First: " .. self.Name .. " @ " .. self:GetFullName())
                else
                    HookState.loggedRemotes[self.Name].callCount += 1
                end
            end
        end
        return oldNamecall(self, ...)
    end))
    setreadonly(mt, true)
    HookState.active = true
end

local function detectTradePartner(gui)
    if gui then
        for _, child in ipairs(gui:GetDescendants()) do
            if child:IsA("TextLabel") then
                for _, player in ipairs(Players:GetPlayers()) do
                    if player ~= LocalPlayer and (child.Text:find(player.Name) or (player.DisplayName and child.Text:find(player.DisplayName))) then
                        return player
                    end
                end
            end
        end
    end
    local closest, closestDist = nil, math.huge
    local myRoot = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
    if myRoot then
        for _, player in ipairs(Players:GetPlayers()) do
            if player ~= LocalPlayer and player.Character then
                local root = player.Character:FindFirstChild("HumanoidRootPart")
                if root then
                    local dist = (root.Position - myRoot.Position).Magnitude
                    if dist < closestDist and dist < 20 then closest = player; closestDist = dist end
                end
            end
        end
    end
    return closest
end

local ForceAccept = {}
function ForceAccept.methodSpoofUserId(cat, partner)
    if not partner then return false end
    local ok = false
    for _, remote in ipairs(cat.acceptTrade or {}) do
        pcall(function() remote:FireServer(partner.UserId); ok = true end)
        pcall(function() remote:FireServer(true, partner.UserId); ok = true end)
        pcall(function() remote:FireServer(partner); ok = true end)
        pcall(function() remote:FireServer({ userId = partner.UserId, playerName = partner.Name, accepted = true }); ok = true end)
        pcall(function() remote:FireServer(partner.Name, true); ok = true end)
        pcall(function() remote:FireServer(); ok = true end)
    end
    return ok
end
function ForceAccept.methodConfirmRemotes(cat, partner)
    local ok = false
    for _, remote in ipairs(cat.confirmTrade or {}) do
        pcall(function() remote:FireServer(); ok = true end)
        if partner then pcall(function() remote:FireServer(partner.UserId); ok = true end) end
        pcall(function() remote:FireServer(true); ok = true end)
        pcall(function() remote:FireServer({ confirm = true, playerId = partner and partner.UserId or nil, tradeId = "force" }); ok = true end)
    end
    return ok
end
function ForceAccept.methodSpamAll(cat, partner)
    local ok = false
    for _, remote in ipairs(TradeRemotes.tradeRelated or {}) do
        local n = remote.Name:lower()
        if n:find("accept") or n:find("confirm") then
            for _ = 1, Config.AcceptSpamCount do
                pcall(function()
                    if remote:IsA("RemoteEvent") then
                        remote:FireServer()
                        if partner then remote:FireServer(partner.UserId); remote:FireServer(true, partner.UserId); remote:FireServer(partner) end
                    elseif remote:IsA("RemoteFunction") then
                        remote:InvokeServer()
                        if partner then remote:InvokeServer(partner.UserId) end
                    end
                    ok = true
                end)
                task.wait(Config.AcceptSpamDelay)
            end
        end
    end
    return ok
end
function ForceAccept.methodFireSignal(gui, partner)
    if not firesignal then return false end
    local ok = false
    for _, child in ipairs(gui:GetDescendants()) do
        if child:IsA("TextButton") or child:IsA("ImageButton") then
            local n = child.Name:lower()
            local t = child:IsA("TextButton") and child.Text:lower() or ""
            if n:find("accept") or t:find("accept") or n:find("confirm") or t:find("confirm") then
                pcall(function() firesignal(child.MouseButton1Click); ok = true end)
                pcall(function() firesignal(child.Activated); ok = true end)
            end
        end
    end
    return ok
end
function ForceAccept.methodDirectNamecall(cat, partner)
    local ok = false
    for _, remote in ipairs(cat.acceptTrade or {}) do
        pcall(function()
            remote:FireServer({ accepted = true, targetUserId = partner and partner.UserId or nil, source = "partner", forceAccept = true })
            ok = true
        end)
    end
    return ok
end
function ForceAccept.methodAttributeSpoof(gui, partner)
    if not gui then return false end
    pcall(function()
        gui:SetAttribute("PartnerAccepted", true)
        gui:SetAttribute("PartnerAcceptedTimestamp", os.time())
        gui:SetAttribute("ForceAccept", true)
        if partner then gui:SetAttribute("PartnerUserId", partner.UserId) end
    end)
    return true
end
function ForceAccept.methodSimulatedInput(gui)
    local ok = false
    for _, child in ipairs(gui:GetDescendants()) do
        if child:IsA("TextButton") or child:IsA("ImageButton") then
            local n = child.Name:lower()
            local t = child:IsA("TextButton") and child.Text:lower() or ""
            if n:find("accept") or t:find("accept") then
                pcall(function() if child.Click then child:Click(); ok = true end end)
            end
        end
    end
    return ok
end

local function executeForceAccept(cat, gui, partner)
    local r = {}
    r.m1 = ForceAccept.methodSpoofUserId(cat, partner); task.wait(0.1)
    r.m2 = ForceAccept.methodConfirmRemotes(cat, partner); task.wait(0.1)
    r.m3 = ForceAccept.methodSpamAll(cat, partner); task.wait(0.1)
    r.m4 = ForceAccept.methodFireSignal(gui, partner); task.wait(0.1)
    r.m5 = ForceAccept.methodDirectNamecall(cat, partner); task.wait(0.1)
    r.m6 = ForceAccept.methodAttributeSpoof(gui, partner); task.wait(0.1)
    r.m7 = ForceAccept.methodSimulatedInput(gui)
    local anyOk = false
    for _, ok in pairs(r) do if ok then anyOk = true break end end
    if anyOk then TradeState.partnerForcedAccept = true end
    return anyOk
end

local function executeFreeze(cat, gui)
    if TradeState.frozen then return false end
    local mySide, partnerSide = findTradeSides(gui)
    TradeState.myItems = extractItemsFromSide(mySide)
    TradeState.partnerItems = extractItemsFromSide(partnerSide)
    TradeState.mySideSnapshot = snapshotSide(mySide)
    TradeState.snapshotTaken = true

    local removed = 0
    for _, remote in ipairs(cat.removeItem or {}) do
        for _, item in ipairs(TradeState.myItems) do
            pcall(function() remote:FireServer(item.name); removed += 1 end)
            pcall(function() remote:FireServer(item.id) end)
            pcall(function() remote:FireServer({ name = item.name, id = item.id }) end)
            task.wait(0.05)
        end
    end
    for _, remote in ipairs(cat.updateTrade or {}) do
        pcall(function() remote:FireServer({}) end)
        pcall(function() remote:FireServer("clear") end)
        pcall(function() remote:FireServer("removeAll") end)
    end

    if mySide then blockSideUpdates(mySide) end
    task.wait(0.2)
    if mySide then restoreSideSnapshot(mySide, TradeState.mySideSnapshot) end

    task.spawn(function()
        while TradeState.frozen and TradeState.snapshotTaken do
            if mySide and mySide.Parent then pcall(restoreSideSnapshot, mySide, TradeState.mySideSnapshot) end
            task.wait(0.5)
        end
    end)

    TradeState.frozen = true
    return true
end

local function executeAcceptMe(cat, gui)
    for _, remote in ipairs(cat.acceptTrade or {}) do
        pcall(function() remote:FireServer() end)
        pcall(function() remote:FireServer(true) end)
        pcall(function() remote:FireServer(LocalPlayer.UserId) end)
        pcall(function() remote:FireServer(true, LocalPlayer.UserId) end)
    end
    for _, remote in ipairs(cat.confirmTrade or {}) do
        pcall(function() remote:FireServer() end)
        pcall(function() remote:FireServer(true) end)
    end
    local acceptBtn = findTradeButtons(gui)
    if acceptBtn and firesignal then
        pcall(function() firesignal(acceptBtn.MouseButton1Click) end)
        pcall(function() firesignal(acceptBtn.Activated) end)
    end
    for _ = 1, 5 do
        for _, remote in ipairs(cat.acceptTrade or {}) do pcall(function() remote:FireServer(true) end) end
        task.wait(0.05)
    end
    TradeState.myAcceptForced = true
    return true
end

local function executeUnfreeze(gui)
    if not TradeState.frozen then return end
    local mySide = findTradeSides(gui)
    unblockSideUpdates(mySide)
    TradeState.frozen = false
    TradeState.snapshotTaken = false
    TradeState.mySideSnapshot = {}
    TradeState.partnerForcedAccept = false
    TradeState.myAcceptForced = false
end

local tradeMonitorActive = false
local function startTradeMonitor()
    if tradeMonitorActive then return end
    tradeMonitorActive = true
    task.spawn(function()
        while tradeMonitorActive do
            if Config.AutoDetectTrade and not TradeState.active then
                local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
                if playerGui then
                    for _, name in ipairs({"TradeGUI", "TradeFrame", "TradeUI", "Trade"}) do
                        local gui = playerGui:FindFirstChild(name, true)
                        if gui and gui.Visible then
                            TradeState.active = true
                            TradeGUI = gui
                            TradeState.partner = detectTradePartner(gui)
                            scanAllRemotes()
                            break
                        end
                    end
                end
            elseif TradeState.active and TradeGUI then
                if not TradeGUI.Visible then
                    TradeState.active = false
                    TradeState.frozen = false
                end
            end
            task.wait(2)
        end
    end)
end

local function createUI()
    local old = CoreGui:FindFirstChild("TradeDupeUI")
    if old then old:Destroy() end

    local ScreenGui = Instance.new("ScreenGui")
    ScreenGui.Name = "TradeDupeUI"
    ScreenGui.ResetOnSpawn = false
    ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    ScreenGui.Parent = CoreGui

    local MainFrame = Instance.new("Frame")
    MainFrame.Size = UDim2.new(0, 320, 0, 420)
    MainFrame.Position = UDim2.new(0.5, -160, 0.5, -210)
    MainFrame.BackgroundColor3 = Color3.fromRGB(15, 15, 20)
    MainFrame.BorderSizePixel = 0
    MainFrame.Parent = ScreenGui

    local TitleBar = Instance.new("Frame")
    TitleBar.Size = UDim2.new(1, 0, 0, 35)
    TitleBar.BackgroundColor3 = Color3.fromRGB(120, 20, 30)
    TitleBar.BorderSizePixel = 0
    TitleBar.Parent = MainFrame

    local Title = Instance.new("TextLabel")
    Title.Size = UDim2.new(1, -10, 1, 0)
    Title.Position = UDim2.new(0, 10, 0, 0)
    Title.BackgroundTransparency = 1
    Title.Text = "MM2 TRADE FREEZE & DUPE"
    Title.TextColor3 = Color3.fromRGB(255, 255, 255)
    Title.Font = Enum.Font.GothamBold
    Title.TextSize = 14
    Title.TextXAlignment = Enum.TextXAlignment.Left
    Title.Parent = TitleBar

    local dragging = false
    local dragInput, mousePos, framePos
    TitleBar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true; mousePos = input.Position; framePos = MainFrame.Position
            input.Changed:Connect(function() if input.UserInputState == Enum.UserInputState.End then dragging = false end end)
        end
    end)
    TitleBar.InputChanged:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then dragInput = input end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) and dragging and dragInput then
            local delta = input.Position - mousePos
            MainFrame.Position = UDim2.new(framePos.X.Scale, framePos.X.Offset + delta.X, framePos.Y.Scale, framePos.Y.Offset + delta.Y)
        end
    end)

    local ContentFrame = Instance.new("Frame")
    ContentFrame.Size = UDim2.new(1, 0, 1, -35)
    ContentFrame.Position = UDim2.new(0, 0, 0, 35)
    ContentFrame.BackgroundTransparency = 1
    ContentFrame.Parent = MainFrame

    local y = 10
    local StatusLabel = Instance.new("TextLabel")
    StatusLabel.Size = UDim2.new(1, -20, 0, 20)
    StatusLabel.Position = UDim2.new(0, 10, 0, y)
    StatusLabel.BackgroundTransparency = 1
    StatusLabel.Text = "Status: IDLE"
    StatusLabel.TextColor3 = Color3.fromRGB(150, 150, 150)
    StatusLabel.Font = Enum.Font.Gotham
    StatusLabel.TextSize = 12
    StatusLabel.TextXAlignment = Enum.TextXAlignment.Left
    StatusLabel.Parent = ContentFrame
    y += 25

    local PartnerLabel = Instance.new("TextLabel")
    PartnerLabel.Size = UDim2.new(1, -20, 0, 20)
    PartnerLabel.Position = UDim2.new(0, 10, 0, y)
    PartnerLabel.BackgroundTransparency = 1
    PartnerLabel.Text = "Partner: N/A"
    PartnerLabel.TextColor3 = Color3.fromRGB(150, 150, 150)
    PartnerLabel.Font = Enum.Font.Gotham
    PartnerLabel.TextSize = 12
    PartnerLabel.TextXAlignment = Enum.TextXAlignment.Left
    PartnerLabel.Parent = ContentFrame
    y += 30

    local function mkButton(text, color, h, posY)
        local btn = Instance.new("TextButton")
        btn.Size = UDim2.new(1, -20, 0, h)
        btn.Position = UDim2.new(0, 10, 0, posY)
        btn.BackgroundColor3 = color
        btn.Text = text
        btn.TextColor3 = Color3.fromRGB(255, 255, 255)
        btn.Font = Enum.Font.GothamBold
        btn.TextSize = 13
        btn.BorderSizePixel = 0
        btn.Parent = ContentFrame
        return btn
    end

    local ScanBtn = mkButton("1. SCAN REMOTES", Color3.fromRGB(40, 40, 55), 35, y); y += 40
    local FreezeBtn = mkButton("2. FREEZE TRADE", Color3.fromRGB(180, 30, 30), 40, y); y += 45
    local ForceAcceptBtn = mkButton("3. FORCE ACCEPT PARTNER", Color3.fromRGB(180, 100, 20), 40, y); y += 45
    local AcceptMeBtn = mkButton("4. ACCEPT ME (FINAL)", Color3.fromRGB(30, 120, 60), 40, y); y += 45
    local UnfreezeBtn = mkButton("UNFREEZE (CANCEL)", Color3.fromRGB(60, 60, 60), 30, y); y += 35

    local LogFrame = Instance.new("ScrollingFrame")
    LogFrame.Size = UDim2.new(1, -20, 0, 60)
    LogFrame.Position = UDim2.new(0, 10, 0, y)
    LogFrame.BackgroundColor3 = Color3.fromRGB(10, 10, 15)
    LogFrame.BorderSizePixel = 0
    LogFrame.ScrollBarThickness = 4
    LogFrame.Parent = ContentFrame

    local LogList = Instance.new("UIListLayout")
    LogList.Parent = LogFrame
    LogList.SortOrder = Enum.SortOrder.LayoutOrder
    LogList.Padding = UDim.new(0, 2)
    LogFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y

    local function addLog(text, color)
        color = color or Color3.fromRGB(200, 200, 200)
        local label = Instance.new("TextLabel")
        label.Size = UDim2.new(1, -10, 0, 16)
        label.BackgroundTransparency = 1
        label.Text = text
        label.TextColor3 = color
        label.Font = Enum.Font.Code
        label.TextSize = 11
        label.TextXAlignment = Enum.TextXAlignment.Left
        label.TextWrapped = true
        label.Parent = LogFrame
        LogFrame.CanvasPosition = Vector2.new(0, LogFrame.CanvasSize.Y.Offset)
    end

    task.spawn(function()
        while ScreenGui.Parent do
            local status = "IDLE"
            if TradeState.frozen and TradeState.partnerForcedAccept and TradeState.myAcceptForced then status = "DUPE ATTEMPTED"
            elseif TradeState.frozen and TradeState.partnerForcedAccept then status = "PARTNER FORCED — READY"
            elseif TradeState.frozen then status = "FROZEN"
            elseif TradeState.active then status = "TRADE ACTIVE" end
            StatusLabel.Text = "Status: " .. status
            StatusLabel.TextColor3 = TradeState.frozen and Color3.fromRGB(255, 100, 100) or Color3.fromRGB(150, 150, 150)
            PartnerLabel.Text = "Partner: " .. (TradeState.partner and TradeState.partner.Name or "N/A")
            if TradeState.frozen then FreezeBtn.Text = "2. FROZEN ✓"; FreezeBtn.BackgroundColor3 = Color3.fromRGB(80, 80, 80)
            else FreezeBtn.Text = "2. FREEZE TRADE"; FreezeBtn.BackgroundColor3 = Color3.fromRGB(180, 30, 30) end
            if TradeState.partnerForcedAccept then ForceAcceptBtn.Text = "3. PARTNER FORCED ✓"; ForceAcceptBtn.BackgroundColor3 = Color3.fromRGB(60, 100, 50)
            else ForceAcceptBtn.Text = "3. FORCE ACCEPT PARTNER"; ForceAcceptBtn.BackgroundColor3 = Color3.fromRGB(180, 100, 20) end
            if TradeState.myAcceptForced then AcceptMeBtn.Text = "4. ACCEPTED ✓"; AcceptMeBtn.BackgroundColor3 = Color3.fromRGB(60, 100, 50)
            else AcceptMeBtn.Text = "4. ACCEPT ME (FINAL)"; AcceptMeBtn.BackgroundColor3 = Color3.fromRGB(30, 120, 60) end
            task.wait(0.5)
        end
    end)

    local cat = nil
    ScanBtn.MouseButton1Click:Connect(function()
        addLog("Scanning remotes...", Color3.fromRGB(150, 200, 255))
        scanAllRemotes()
        cat = categorizeTradeRemotes()
        TradeGUI = TradeGUI or findTradeGUI()
        if TradeGUI then
            TradeState.partner = detectTradePartner(TradeGUI)
            addLog("GUI: " .. TradeGUI.Name, Color3.fromRGB(100, 255, 100))
            addLog("Partner: " .. (TradeState.partner and TradeState.partner.Name or "unknown"), Color3.fromRGB(255, 200, 100))
        else
            addLog("GUI not found — open trade first!", Color3.fromRGB(255, 100, 100))
        end
        addLog("Trade remotes: " .. #TradeRemotes.tradeRelated, Color3.fromRGB(100, 255, 100))
        ScanBtn.Text = "1. SCANNED ✓"
        ScanBtn.BackgroundColor3 = Color3.fromRGB(60, 100, 50)
    end)

    FreezeBtn.MouseButton1Click:Connect(function()
        if TradeState.frozen then return end
        if not cat then scanAllRemotes(); cat = categorizeTradeRemotes() end
        TradeGUI = TradeGUI or findTradeGUI()
        if not TradeGUI then addLog("No trade GUI!", Color3.fromRGB(255, 100, 100)); return end
        addLog("Freezing...", Color3.fromRGB(255, 100, 100))
        if executeFreeze(cat, TradeGUI) then
            addLog("FREEZE SUCCESS", Color3.fromRGB(255, 50, 50))
        else
            addLog("FREEZE FAILED", Color3.fromRGB(255, 100, 100))
        end
    end)

    ForceAcceptBtn.MouseButton1Click:Connect(function()
        if not TradeState.frozen then return end
        if not cat then scanAllRemotes(); cat = categorizeTradeRemotes() end
        TradeGUI = TradeGUI or findTradeGUI()
        addLog("Force accepting partner...", Color3.fromRGB(255, 200, 50))
        if executeForceAccept(cat, TradeGUI, TradeState.partner) then
            addLog("PARTNER FORCED", Color3.fromRGB(100, 255, 100))
        else
            addLog("ALL METHODS FAILED", Color3.fromRGB(255, 100, 100))
        end
    end)

    AcceptMeBtn.MouseButton1Click:Connect(function()
        if not TradeState.frozen then return end
        if not cat then scanAllRemotes(); cat = categorizeTradeRemotes() end
        TradeGUI = TradeGUI or findTradeGUI()
        addLog("Sending accept...", Color3.fromRGB(100, 255, 100))
        executeAcceptMe(cat, TradeGUI)
        addLog("ACCEPT SENT", Color3.fromRGB(100, 255, 100))
    end)

    UnfreezeBtn.MouseButton1Click:Connect(function()
        TradeGUI = TradeGUI or findTradeGUI()
        executeUnfreeze(TradeGUI)
        addLog("Unfrozen", Color3.fromRGB(150, 150, 150))
        ScanBtn.Text = "1. SCAN REMOTES"
        ScanBtn.BackgroundColor3 = Color3.fromRGB(40, 40, 55)
    end)

    addLog("Trade Dupe UI loaded.", Color3.fromRGB(100, 255, 100))
    addLog("Steps: Scan → Freeze → Force Accept → Accept Me", Color3.fromRGB(200, 200, 200))
    return ScreenGui
end

if Config.HookNamecall then installNamecallHook() end
scanAllRemotes()
TradeGUI = findTradeGUI()
startTradeMonitor()
createUI()
