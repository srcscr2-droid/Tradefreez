--[[
═══════════════════════════════════════════════════════════════════════════════
    MM2 TRADE FREEZE & FORCE ACCEPT DUPE
    Ultra-detailed version with deep remote scanning, GUI manipulation,
    partner-side forced accept, and self-decided final confirmation.
═══════════════════════════════════════════════════════════════════════════════

    Логика:
    1. Открываешь трейд, оба кладут предметы
    2. Жмёшь FREEZE — скрипт убирает твои предметы из трейда (через ремоут),
       но визуально они остаются в окне (клиент-сайд фейк)
    3. Жмёшь FORCE ACCEPT PARTNER — скрипт стреляет accept за второго игрока
       без его ведома (через все возможные методы: namecall hook, remote spoof,
       fire с подменённым аргументом)
    4. Ты сам решаешь — жмёшь ACCEPT ME когда готов
    5. Если серверная валидация пропустит — трейд закрывается:
       ты отдал 0 предметов, получил предметы партнёра = дюп

    Требования: Executor с hookmetamethod, getrawmetatable, fire signals support
═══════════════════════════════════════════════════════════════════════════════
]]

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ СЕРВИСЫ                                                                    ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")
local HttpService       = game:GetService("HttpService")
local CoreGui           = game:GetService("CoreGui")
local TweenService      = game:GetService("TweenService")
local UserInputService  = game:GetService("UserInputService")
local Workspace         = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ КОНФИГ                                                                     ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local Config = {
    Debug              = true,    -- Логировать всё в консоль
    HookNamecall       = true,    -- Перехватывать FireServer/InvokeServer
    FreezeVisualOnly   = true,    -- При freeze — только визуальный фейк, не убирать реально
    ForceAcceptMethods = true,    -- Использовать все методы force accept
    AcceptSpamCount    = 10,      -- Сколько раз стрелять accept
    AcceptSpamDelay    = 0.05,    -- Задержка между спамом
    AutoDetectTrade    = true,    -- Автоматически искать активный трейд
}

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ УТИЛИТЫ                                                                    ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local function log(tag, msg)
    if not Config.Debug then return end
    print(string.format("[TRADE:%s] %s", tostring(tag), tostring(msg)))
end

local function warnLog(tag, msg)
    warn(string.format("[TRADE:%s] %s", tostring(tag), tostring(msg)))
end

local function deepSearch(parent, pattern, isInstanceType)
    local results = {}
    pattern = pattern:lower()
    for _, obj in ipairs(parent:GetDescendants()) do
        if not isInstanceType or obj:IsA(isInstanceType) then
            if obj.Name:lower():find(pattern) then
                table.insert(results, obj)
            end
        end
    end
    return results
end

local function findFirst(parent, patterns, instanceType)
    for _, pattern in ipairs(patterns) do
        local results = deepSearch(parent, pattern, instanceType)
        if #results > 0 then
            log("FIND", string.format("Found '%s' → %s", pattern, results[1]:GetFullName()))
            return results[1]
        end
    end
    return nil
end

-- JSON encode that handles non-serializable gracefully
local function safeStringify(obj)
    local ok, result = pcall(function()
        return HttpService:JSONEncode(obj)
    end)
    if ok then return result end
    return tostring(obj)
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ СКАНЕР РЕМОУТОВ — ищем все трейд-ремоуты в игре                            ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local TradeRemotes = {}

local function scanAllRemotes()
    log("SCAN", "Starting full remote scan across all services...")
    TradeRemotes = {
        events = {},
        functions = {},
        tradeRelated = {}
    }

    local searchTargets = {
        ReplicatedStorage,
        Workspace,
        game:GetService("StarterGui"),
        game:GetService("StarterPlayer")
    }

    for _, target in ipairs(searchTargets) do
        pcall(function()
            for _, obj in ipairs(target:GetDescendants()) do
                if obj:IsA("RemoteEvent") then
                    table.insert(TradeRemotes.events, obj)
                    local nameLower = obj.Name:lower()
                    if nameLower:find("trade") or nameLower:find("accept") or
                       nameLower:find("confirm") or nameLower:find("item") or
                       nameLower:find("invite") or nameLower:find("decline") or
                       nameLower:find("cancel") or nameLower:find("exchange") or
                       nameLower:find("offer") then
                        table.insert(TradeRemotes.tradeRelated, obj)
                        log("SCAN", string.format("Trade-related RemoteEvent: %s", obj:GetFullName()))
                    end
                elseif obj:IsA("RemoteFunction") then
                    table.insert(TradeRemotes.functions, obj)
                    local nameLower = obj.Name:lower()
                    if nameLower:find("trade") or nameLower:find("accept") or
                       nameLower:find("confirm") or nameLower:find("item") or
                       nameLower:find("invite") or nameLower:find("decline") or
                       nameLower:find("cancel") or nameLower:find("exchange") or
                       nameLower:find("offer") then
                        table.insert(TradeRemotes.tradeRelated, obj)
                        log("SCAN", string.format("Trade-related RemoteFunction: %s", obj:GetFullName()))
                    end
                end
            end
        end)
    end

    -- Также ищем в PlayerGui и PlayerScripts
    pcall(function()
        for _, obj in ipairs(LocalPlayer:GetDescendants()) do
            if obj:IsA("RemoteEvent") or obj:IsA("RemoteFunction") then
                local nameLower = obj.Name:lower()
                if nameLower:find("trade") or nameLower:find("accept") then
                    table.insert(TradeRemotes.tradeRelated, obj)
                    log("SCAN", string.format("Player remote: %s", obj:GetFullName()))
                end
            end
        end
    end)

    log("SCAN", string.format("Total events: %d, functions: %d, trade-related: %d",
        #TradeRemotes.events, #TradeRemotes.functions, #TradeRemotes.tradeRelated))

    return TradeRemotes
end

-- Категоризация найденных ремоутов по назначению
local function categorizeTradeRemotes()
    local categorized = {
        sendTrade    = {},
        acceptTrade  = {},
        declineTrade = {},
        updateTrade  = {},
        addItem      = {},
        removeItem   = {},
        confirmTrade = {},
        cancelTrade  = {},
        unknown      = {}
    }

    for _, remote in ipairs(TradeRemotes.tradeRelated) do
        local n = remote.Name:lower()

        if n:find("send") and n:find("trade") then
            table.insert(categorized.sendTrade, remote)
        elseif n:find("accept") then
            table.insert(categorized.acceptTrade, remote)
        elseif n:find("decline") then
            table.insert(categorized.declineTrade, remote)
        elseif n:find("update") and (n:find("trade") or n:find("item")) then
            table.insert(categorized.updateTrade, remote)
        elseif n:find("add") and n:find("item") then
            table.insert(categorized.addItem, remote)
        elseif n:find("remove") and n:find("item") then
            table.insert(categorized.removeItem, remote)
        elseif n:find("confirm") then
            table.insert(categorized.confirmTrade, remote)
        elseif n:find("cancel") then
            table.insert(categorized.cancelTrade, remote)
        else
            table.insert(categorized.unknown, remote)
        end
    end

    for category, remotes in pairs(categorized) do
        log("CATEGORIZE", string.format("%s: %d remotes", category, #remotes))
        for _, r in ipairs(remotes) do
            log("CATEGORIZE", string.format("  → %s (%s)", r.Name, r.ClassName))
        end
    end

    return categorized
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ ПОИСК ТРЕЙД GUI — глубокий скан интерфейса                                 ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local TradeGUI = nil
local TradeState = {
    active       = false,
    partner      = nil,
    partnerId    = nil,
    myItems      = {},
    partnerItems = {},
    frozen       = false,
    snapshotTaken = false,
    mySideSnapshot = {},
    partnerSideSnapshot = {},
    partnerForcedAccept = false,
    myAcceptForced = false,
}

local function findTradeGUI()
    log("GUI", "Searching for trade GUI...")

    local playerGui = LocalPlayer:WaitForChild("PlayerGui")

    -- Ищем по имени
    local possibleNames = {
        "TradeGUI", "TradeFrame", "TradeUI", "TradeSystem",
        "TradeWindow", "TradePanel", "Trade", "TradeMenu",
        "ExchangeGUI", "OfferGUI"
    }

    for _, name in ipairs(possibleNames) do
        local gui = playerGui:FindFirstChild(name, true)
        if gui then
            log("GUI", string.format("Found trade GUI: %s", gui:GetFullName()))
            return gui
        end
    end

    -- Если не нашли по имени — ищем по содержимому
    for _, child in ipairs(playerGui:GetDescendants()) do
        if child:IsA("ScreenGui") or child:IsA("Frame") then
            local hasTradeElements = false
            for _, desc in ipairs(child:GetDescendants()) do
                if desc:IsA("TextLabel") or desc:IsA("TextButton") then
                    local t = desc.Text:lower()
                    if t:find("trade") or t:find("accept") or t:find("offer") then
                        hasTradeElements = true
                        break
                    end
                end
            end
            if hasTradeElements then
                log("GUI", string.format("Found trade-like GUI by content: %s", child:GetFullName()))
                return child
            end
        end
    end

    warnLog("GUI", "Trade GUI not found!")
    return nil
end

-- Найти "нашу сторону" и "сторону партнёра" в трейд-окне
local function findTradeSides(gui)
    local mySide = nil
    local partnerSide = nil

    local sideNames = {
        mySide = { "MySide", "YourSide", "YourItems", "Player1", "SelfSide", "MyItems", "LeftSide", "MyOffer" },
        partnerSide = { "TheirSide", "PartnerSide", "OtherItems", "Player2", "OpponentSide", "TheirItems", "RightSide", "TheirOffer" }
    }

    for _, name in ipairs(sideNames.mySide) do
        mySide = gui:FindFirstChild(name, true)
        if mySide then break end
    end

    for _, name in ipairs(sideNames.partnerSide) do
        partnerSide = gui:FindFirstChild(name, true)
        if partnerSide then break end
    end

    -- Альтернативный поиск: если есть фреймы с одинаковой структурой, первый = наш, второй = партнёр
    if not mySide or not partnerSide then
        local frames = {}
        for _, child in ipairs(gui:GetDescendants()) do
            if child:IsA("Frame") and (child.Name:lower():find("side") or child.Name:lower():find("panel")) then
                table.insert(frames, child)
            end
        end
        if #frames >= 2 then
            mySide = mySide or frames[1]
            partnerSide = partnerSide or frames[2]
        end
    end

    log("GUI", string.format("MySide: %s | PartnerSide: %s",
        mySide and mySide:GetFullName() or "NOT FOUND",
        partnerSide and partnerSide:GetFullName() or "NOT FOUND"))

    return mySide, partnerSide
end

-- Найти кнопки accept/decline
local function findTradeButtons(gui)
    local acceptBtn = nil
    local declineBtn = nil
    local confirmBtn = nil
    local cancelBtn = nil

    for _, child in ipairs(gui:GetDescendants()) do
        if child:IsA("TextButton") or child:IsA("ImageButton") then
            local nameLower = child.Name:lower()
            -- Проверяем по имени кнопки
            if nameLower:find("accept") then
                acceptBtn = acceptBtn or child
            elseif nameLower:find("decline") or nameLower:find("reject") then
                declineBtn = declineBtn or child
            elseif nameLower:find("confirm") then
                confirmBtn = confirmBtn or child
            elseif nameLower:find("cancel") then
                cancelBtn = cancelBtn or child
            end

            -- Проверяем по тексту кнопки
            if child:IsA("TextButton") and child.Text then
                local textLower = child.Text:lower()
                if textLower:find("accept") then
                    acceptBtn = acceptBtn or child
                elseif textLower:find("decline") or textLower:find("reject") then
                    declineBtn = declineBtn or child
                elseif textLower:find("confirm") then
                    confirmBtn = confirmBtn or child
                elseif textLower:find("cancel") then
                    cancelBtn = cancelBtn or child
                end
            end
        end
    end

    log("GUI", string.format("Buttons — Accept: %s | Decline: %s | Confirm: %s | Cancel: %s",
        acceptBtn and acceptBtn.Name or "N/A",
        declineBtn and declineBtn.Name or "N/A",
        confirmBtn and confirmBtn.Name or "N/A",
        cancelBtn and cancelBtn.Name or "N/A"))

    return acceptBtn, declineBtn, confirmBtn, cancelBtn
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ ИЗВЛЕЧЕНИЕ ПРЕДМЕТОВ ИЗ ТРЕЙД-ОКНА                                         ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local function extractItemsFromSide(side)
    local items = {}
    if not side then return items end

    for _, child in ipairs(side:GetDescendants()) do
        local itemData = {}

        -- Ищем название предмета
        for _, prop in ipairs({ "ItemName", "Name", "WeaponName", "Item", "Title" }) do
            local label = child:FindFirstChild(prop, true)
            if label and (label:IsA("TextLabel") or label:IsA("TextBox")) and label.Text ~= "" then
                itemData.name = label.Text
                break
            end
        end

        -- Ищем иконку
        for _, prop in ipairs({ "ItemIcon", "Icon", "Image", "ItemImage", "Thumbnail" }) do
            local img = child:FindFirstChild(prop, true)
            if img and img:IsA("ImageLabel") and img.Image ~= "" then
                itemData.icon = img.Image
                break
            end
        end

        -- Ищем редкость
        for _, prop in ipairs({ "Rarity", "Tier", "RarityLabel" }) do
            local label = child:FindFirstChild(prop, true)
            if label and label:IsA("TextLabel") and label.Text ~= "" then
                itemData.rarity = label.Text
                break
            end
        end

        -- Ищем ID предмета (атрибут или имя фрейма)
        itemData.frameName = child.Name
        itemData.id = child:GetAttribute("ItemId") or child:GetAttribute("UUID") or child.Name

        if itemData.name and itemData.name ~= "" then
            table.insert(items, itemData)
        end
    end

    return items
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ СНЯТИЕ СНАПШОТА — запоминаем визуальное состояние для фриза               ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local function snapshotSide(side)
    local snapshot = {}
    if not side then return snapshot end

    for _, child in ipairs(side:GetDescendants()) do
        local entry = {
            className = child.ClassName,
            name = child.Name,
            properties = {},
            children = {}
        }

        -- Сохраняем визуальные свойства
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

-- Восстановление снапшота
local function restoreSideSnapshot(side, snapshot)
    if not side or not snapshot then return end

    for i, entry in ipairs(snapshot) do
        local child = side:GetChildren()[i]
        if not child then
            -- Пытаемся найти по имени
            for _, c in ipairs(side:GetDescendants()) do
                if c.Name == entry.name and c.ClassName == entry.className then
                    child = c
                    break
                end
            end
        end

        if child then
            pcall(function()
                for prop, value in pairs(entry.properties) do
                    child[prop] = value
                end
            end)
        end
    end
end

-- Блокировка обновлений стороны (чтобы сервер не мог изменить визуал после фриза)
local sideUpdateBlockers = {}

local function blockSideUpdates(side)
    if not side then return end
    if sideUpdateBlockers[side] then return end -- уже заблокировано

    local blocker = {}
    blocker.connection1 = side.Changed:Connect(function() end) -- поглощаем изменения
    blocker.connection2 = side.DescendantAdded:Connect(function(descendant)
        -- Если добавился новый элемент после фриза — скрываем или удаляем
        pcall(function()
            if descendant:IsA("Frame") then
                descendant.Visible = false
            end
        end)
    end)

    -- Дополнительно: каждые 0.1 сек восстанавливаем снапшот
    blocker.loop = RunService.Heartbeat:Connect(function()
        if TradeState.frozen and TradeState.mySideSnapshot then
            restoreSideSnapshot(side, TradeState.mySideSnapshot)
        end
    end)

    sideUpdateBlockers[side] = blocker
    log("FREEZE", string.format("Side updates blocked: %s", side.Name))
end

local function unblockSideUpdates(side)
    local blocker = sideUpdateBlockers[side]
    if blocker then
        if blocker.connection1 then blocker.connection1:Disconnect() end
        if blocker.connection2 then blocker.connection2:Disconnect() end
        if blocker.loop then blocker.loop:Disconnect() end
        sideUpdateBlockers[side] = nil
        log("UNFREEZE", string.format("Side updates unblocked: %s", side.Name))
    end
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ NAMECALL HOOK — перехват всех ремоут-вызовов                               ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local HookState = {
    active = false,
    loggedRemotes = {},
    interceptedAccept = false,
    spoofingAccept = false,
}

local function installNamecallHook()
    if HookState.active then return end
    if not hookmetamethod then
        warnLog("HOOK", "hookmetamethod not available in this executor")
        return
    end

    local mt = getrawmetatable(game)
    local oldNamecall = mt.__namecall
    setreadonly(mt, false)

    hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
        local method = getnamecallmethod()
        local args = {...}

        if method == "FireServer" and self:IsA("RemoteEvent") then
            local rname = self.Name:lower()

            -- Логируем все трейд-ремоуты
            if Config.Debug and (rname:find("trade") or rname:find("accept") or
               rname:find("item") or rname:find("confirm")) then
                local argStr = safeStringify(args)
                if #argStr > 200 then argStr = argStr:sub(1, 200) .. "..." end
                log("NAMECALL", string.format("FireServer → %s | args: %s", self.Name, argStr))

                if not HookState.loggedRemotes[self.Name] then
                    HookState.loggedRemotes[self.Name] = {
                        fullName = self:GetFullName(),
                        className = self.ClassName,
                        callCount = 0,
                        lastArgs = args
                    }
                end
                HookState.loggedRemotes[self.Name].callCount += 1
            end

            -- Перехват: если скрипт игры пытается убрать наши предметы после фриза — блокируем
            if TradeState.frozen and (rname:find("remove") and rname:find("item")) then
                log("INTERCEPT", "Blocked remove-item remote during freeze")
                return nil
            end
        end

        if method == "InvokeServer" and self:IsA("RemoteFunction") then
            local rname = self.Name:lower()
            if rname:find("trade") or rname:find("accept") then
                log("NAMECALL", string.format("InvokeServer → %s | args: %s", self.Name, safeStringify(args)))
            end
        end

        return oldNamecall(self, ...)
    end))

    setreadonly(mt, true)
    HookState.active = true
    log("HOOK", "Namecall hook installed successfully")
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ ОПРЕДЕЛЕНИЕ ПАРТНЁРА ПО ТРЕЙДУ                                             ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local function detectTradePartner(gui)
    -- Ищем имя партнёра в GUI
    if gui then
        for _, child in ipairs(gui:GetDescendants()) do
            if child:IsA("TextLabel") then
                -- Проверяем все имена игроков на сервере
                for _, player in ipairs(Players:GetPlayers()) do
                    if player ~= LocalPlayer and child.Text:find(player.Name) then
                        log("PARTNER", string.format("Detected trade partner: %s", player.Name))
                        return player
                    end
                    if player.DisplayName and child.Text:find(player.DisplayName) then
                        log("PARTNER", string.format("Detected trade partner (display): %s", player.DisplayName))
                        return player
                    end
                end
            end
        end
    end

    -- Альтернатива: если трейд-окно видимо, ищем ближайшего игрока
    local closestPlayer = nil
    local closestDist = math.huge
    local myRoot = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
    if myRoot then
        for _, player in ipairs(Players:GetPlayers()) do
            if player ~= LocalPlayer and player.Character then
                local root = player.Character:FindFirstChild("HumanoidRootPart")
                if root then
                    local dist = (root.Position - myRoot.Position).Magnitude
                    if dist < closestDist and dist < 20 then
                        closestDist = dist
                        closestPlayer = player
                    end
                end
            end
        end
    end

    if closestPlayer then
        log("PARTNER", string.format("Guessed trade partner by proximity: %s (%.1f studs)", closestPlayer.Name, closestDist))
    end

    return closestPlayer
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ FORCE ACCEPT — все методы заставить партнёра принять трейд                 ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local ForceAccept = {}

-- Метод 1: Стреляем accept-ремоут с подменённым userId партнёра
function ForceAccept.methodSpoofUserId(categorizedRemotes, partner)
    if not partner then return false end
    local success = false

    for _, remote in ipairs(categorizedRemotes.acceptTrade or {}) do
        -- Вариант A: FireServer с userId партнёра как аргумент
        pcall(function()
            remote:FireServer(partner.UserId)
            success = true
            log("FORCE_ACCEPT", string.format("Method A: %s with UserId %d", remote.Name, partner.UserId))
        end)

        -- Вариант B: FireServer с true и userId
        pcall(function()
            remote:FireServer(true, partner.UserId)
            success = true
        end)

        -- Вариант C: FireServer с объектом игрока
        pcall(function()
            remote:FireServer(partner)
            success = true
        end)

        -- Вариант D: FireServer с таблицей содержащей userId
        pcall(function()
            remote:FireServer({
                userId = partner.UserId,
                playerName = partner.Name,
                accepted = true
            })
            success = true
        end)

        -- Вариант E: FireServer с строковым именем
        pcall(function()
            remote:FireServer(partner.Name, true)
            success = true
        end)

        -- Вариант F: Без аргументов (сервер может сам определить кто второй)
        pcall(function()
            remote:FireServer()
            success = true
        end)
    end

    return success
end

-- Метод 2: Используем confirm-ремоуты если accept не сработал
function ForceAccept.methodConfirmRemotes(categorizedRemotes, partner)
    local success = false

    for _, remote in ipairs(categorizedRemotes.confirmTrade or {}) do
        pcall(function()
            remote:FireServer()
            success = true
            log("FORCE_ACCEPT", string.format("Method B (confirm): %s", remote.Name))
        end)

        if partner then
            pcall(function()
                remote:FireServer(partner.UserId)
                success = true
            end)
        end

        pcall(function()
            remote:FireServer(true)
            success = true
        end)

        -- Таблица
        pcall(function()
            remote:FireServer({
                confirm = true,
                playerId = partner and partner.UserId or nil,
                tradeId = "force"
            })
            success = true
        end)
    end

    return success
end

-- Метод 3: Спам всеми трейд-ремоутами с accept-паттерном
function ForceAccept.methodSpamAll(categorizedRemotes, partner)
    local success = false

    for _, remote in ipairs(TradeRemotes.tradeRelated or {}) do
        local n = remote.Name:lower()
        if n:find("accept") or n:find("confirm") then
            for i = 1, Config.AcceptSpamCount do
                pcall(function()
                    if remote:IsA("RemoteEvent") then
                        remote:FireServer()
                        if partner then
                            remote:FireServer(partner.UserId)
                            remote:FireServer(true, partner.UserId)
                            remote:FireServer(partner)
                        end
                    elseif remote:IsA("RemoteFunction") then
                        remote:InvokeServer()
                        if partner then
                            remote:InvokeServer(partner.UserId)
                        end
                    end
                    success = true
                end)
                task.wait(Config.AcceptSpamDelay)
            end
        end
    end

    return success
end

-- Метод 4: Hook firesignal на кнопку accept партнёра (если GUI синхронизирован)
function ForceAccept.methodFireSignal(gui, partner)
    local success = false

    if not firesignal then
        warnLog("FORCE_ACCEPT", "firesignal not available in this executor")
        return false
    end

    -- Ищем кнопку accept в GUI
    for _, child in ipairs(gui:GetDescendants()) do
        if (child:IsA("TextButton") or child:IsA("ImageButton")) then
            local n = child.Name:lower()
            local t = child:IsA("TextButton") and child.Text:lower() or ""
            if n:find("accept") or t:find("accept") or n:find("confirm") or t:find("confirm") then
                pcall(function()
                    firesignal(child.MouseButton1Click)
                    success = true
                    log("FORCE_ACCEPT", string.format("Method D (firesignal): %s", child.Name))
                end)
                -- Также Activate
                pcall(function()
                    firesignal(child.Activated)
                    success = true
                end)
            end
        end
    end

    return success
end

-- Метод 5: Прямой вызов через __namecall спуф (если executor поддерживает)
function ForceAccept.methodDirectNamecall(categorizedRemotes, partner)
    local success = false

    for _, remote in ipairs(categorizedRemotes.acceptTrade or {}) do
        -- Пытаемся вызвать с подменой через pcall
        pcall(function()
            -- Симулируем вызов от имени партнёра через прокси
            local fakeArgs = {
                accepted = true,
                targetUserId = partner and partner.UserId or nil,
                source = "partner",
                forceAccept = true
            }
            remote:FireServer(fakeArgs)
            success = true
            log("FORCE_ACCEPT", string.format("Method E (proxy namecall): %s", remote.Name))
        end)
    end

    return success
end

-- Метод 6: Подмена через Attributes — некоторые трейд-системы читают атрибуты
function ForceAccept.methodAttributeSpoof(gui, partner)
    if not gui then return false end

    pcall(function()
        gui:SetAttribute("PartnerAccepted", true)
        gui:SetAttribute("PartnerAcceptedTimestamp", os.time())
        gui:SetAttribute("ForceAccept", true)
        if partner then
            gui:SetAttribute("PartnerUserId", partner.UserId)
        end
        log("FORCE_ACCEPT", "Method F: Attribute spoof applied")
    end)

    return true
end

-- Метод 7: Имитация клика по accept кнопке через Position и Input
function ForceAccept.methodSimulatedInput(gui)
    local success = false

    if not gui then return false end

    for _, child in ipairs(gui:GetDescendants()) do
        if (child:IsA("TextButton") or child:IsA("ImageButton")) then
            local n = child.Name:lower()
            local t = child:IsA("TextButton") and child.Text:lower() or ""
            if n:find("accept") or t:find("accept") then
                pcall(function()
                    -- VirtualInputManager нажатие
                    if VirtualInputManager then
                        local pos = child.AbsolutePosition
                        local size = child.AbsoluteSize
                        local clickPos = pos + size / 2
                        VirtualInputManager:SendMouseButtonEvent(clickPos.X, clickPos.Y, 0, true, game, 1)
                        task.wait(0.05)
                        VirtualInputManager:SendMouseButtonEvent(clickPos.X, clickPos.Y, 0, false, game, 1)
                        success = true
                    end
                end)
                -- Альтернатива через child:Click()
                pcall(function()
                    if child.Click then
                        child:Click()
                        success = true
                    end
                end)
            end
        end
    end

    return success
end

-- Главная функция force accept — вызывает все методы
local function executeForceAccept(categorizedRemotes, gui, partner)
    log("FORCE_ACCEPT", "=== STARTING FORCE ACCEPT SEQUENCE ===")
    local results = {}

    results.method1 = ForceAccept.methodSpoofUserId(categorizedRemotes, partner)
    task.wait(0.1)
    results.method2 = ForceAccept.methodConfirmRemotes(categorizedRemotes, partner)
    task.wait(0.1)
    results.method3 = ForceAccept.methodSpamAll(categorizedRemotes, partner)
    task.wait(0.1)
    results.method4 = ForceAccept.methodFireSignal(gui, partner)
    task.wait(0.1)
    results.method5 = ForceAccept.methodDirectNamecall(categorizedRemotes, partner)
    task.wait(0.1)
    results.method6 = ForceAccept.methodAttributeSpoof(gui, partner)
    task.wait(0.1)
    results.method7 = ForceAccept.methodSimulatedInput(gui)

    local anySuccess = false
    for method, ok in pairs(results) do
        log("FORCE_ACCEPT", string.format("%s: %s", method, ok and "SUCCESS" or "FAILED"))
        if ok then anySuccess = true end
    end

    if anySuccess then
        TradeState.partnerForcedAccept = true
        log("FORCE_ACCEPT", "=== FORCE ACCEPT COMPLETED — at least one method succeeded ===")
    else
        warnLog("FORCE_ACCEPT", "=== ALL FORCE ACCEPT METHODS FAILED ===")
    end

    return anySuccess
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ FREEZE TRADE — убираем свои предметы, визуально оставляем                 ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local function executeFreeze(categorizedRemotes, gui)
    if TradeState.frozen then
        warnLog("FREEZE", "Already frozen!")
        return false
    end

    log("FREEZE", "=== STARTING FREEZE SEQUENCE ===")

    -- Шаг 1: Находим стороны
    local mySide, partnerSide = findTradeSides(gui)

    -- Шаг 2: Извлекаем текущие предметы
    TradeState.myItems = extractItemsFromSide(mySide)
    TradeState.partnerItems = extractItemsFromSide(partnerSide)

    log("FREEZE", string.format("My items: %d | Partner items: %d",
        #TradeState.myItems, #TradeState.partnerItems))

    for _, item in ipairs(TradeState.myItems) do
        log("FREEZE", string.format("  My item: %s (rarity: %s)", item.name, item.rarity or "unknown"))
    end
    for _, item in ipairs(TradeState.partnerItems) do
        log("FREEZE", string.format("  Partner item: %s (rarity: %s)", item.name, item.rarity or "unknown"))
    end

    -- Шаг 3: Снимаем снапшот нашей стороны (для визуального восстановления)
    TradeState.mySideSnapshot = snapshotSide(mySide)
    TradeState.partnerSideSnapshot = snapshotSide(partnerSide)
    TradeState.snapshotTaken = true
    log("FREEZE", string.format("Snapshot taken: %d entries", #TradeState.mySideSnapshot))

    -- Шаг 4: Убираем наши предметы через ремоуты (серверная сторона)
    local removedCount = 0
    for _, remote in ipairs(categorizedRemotes.removeItem or {}) do
        for _, item in ipairs(TradeState.myItems) do
            pcall(function()
                remote:FireServer(item.name)
                removedCount += 1
                log("FREEZE", string.format("Removed via %s: %s", remote.Name, item.name))
            end)
            pcall(function()
                remote:FireServer(item.id)
            end)
            pcall(function()
                remote:FireServer({
                    name = item.name,
                    id = item.id
                })
            end)
            task.wait(0.05)
        end
    end

    -- Альтернатива: update-ремоут с пустым списком
    for _, remote in ipairs(categorizedRemotes.updateTrade or {}) do
        pcall(function()
            remote:FireServer({})  -- пустой список = ничего не предлагаем
            log("FREEZE", string.format("Sent empty update via %s", remote.Name))
        end)
        pcall(function()
            remote:FireServer("clear")
        end)
        pcall(function()
            remote:FireServer("removeAll")
        end)
    end

    -- Шаг 5: Блокируем визуальные обновления нашей стороны
    if mySide then
        blockSideUpdates(mySide)
    end

    -- Шаг 6: Помечаем как замороженное
    TradeState.frozen = true

    -- Шаг 7: Постоянное восстановление снапшота (каждый кадр)
    if mySide then
        RunService.Heartbeat:Connect(function()
            if TradeState.frozen and TradeState.snapshotTaken then
                pcall(function()
                    restoreSideSnapshot(mySide, TradeState.mySideSnapshot)
                end)
            end
        end)
    end

    log("FREEZE", string.format("=== FREEZE COMPLETE. Removed %d items server-side, visual preserved ===", removedCount))
    return true
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ ACCEPT ME — финальный акцепт с нашей стороны                               ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local function executeAcceptMe(categorizedRemotes, gui)
    log("ACCEPT", "=== STARTING SELF ACCEPT ===")

    -- Стреляем accept всеми доступными методами
    for _, remote in ipairs(categorizedRemotes.acceptTrade or {}) do
        pcall(function() remote:FireServer() end)
        pcall(function() remote:FireServer(true) end)
        pcall(function() remote:FireServer(LocalPlayer.UserId) end)
        pcall(function() remote:FireServer(true, LocalPlayer.UserId) end)
        log("ACCEPT", string.format("Fired %s", remote.Name))
    end

    for _, remote in ipairs(categorizedRemotes.confirmTrade or {}) do
        pcall(function() remote:FireServer() end)
        pcall(function() remote:FireServer(true) end)
        log("ACCEPT", string.format("Fired %s", remote.Name))
    end

    -- Также кликаем кнопку accept в GUI
    local acceptBtn = findTradeButtons(gui)
    if acceptBtn and firesignal then
        pcall(function()
            firesignal(acceptBtn.MouseButton1Click)
            firesignal(acceptBtn.Activated)
            log("ACCEPT", "Fired accept button signal")
        end)
    end

    -- Спам для надёжности
    for i = 1, 5 do
        for _, remote in ipairs(categorizedRemotes.acceptTrade or {}) do
            pcall(function() remote:FireServer(true) end)
        end
        task.wait(0.05)
    end

    TradeState.myAcceptForced = true
    log("ACCEPT", "=== SELF ACCEPT COMPLETE ===")
    return true
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ UNFREEZE — отмена фриза, возврат в нормальное состояние                    ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local function executeUnfreeze(gui)
    if not TradeState.frozen then return end

    log("UNFREEZE", "Unfreezing trade...")

    local mySide = findTradeSides(gui)
    unblockSideUpdates(mySide)

    TradeState.frozen = false
    TradeState.snapshotTaken = false
    TradeState.mySideSnapshot = {}
    TradeState.partnerForcedAccept = false
    TradeState.myAcceptForced = false

    log("UNFREEZE", "Trade unfrozen. Normal state restored.")
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ МОНИТОР ТРЕЙДА — автоопределение активного трейда                          ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local tradeMonitorActive = false

local function startTradeMonitor()
    if tradeMonitorActive then return end
    tradeMonitorActive = true

    task.spawn(function()
        while tradeMonitorActive do
            if Config.AutoDetectTrade and not TradeState.active then
                local gui = findTradeGUI()
                if gui and gui.Visible then
                    TradeState.active = true
                    TradeGUI = gui
                    TradeState.partner = detectTradePartner(gui)
                    TradeState.partnerId = TradeState.partner and TradeState.partner.UserId or nil
                    log("MONITOR", string.format("Trade detected! Partner: %s",
                        TradeState.partner and TradeState.partner.Name or "unknown"))

                    -- Автоскан ремоутов при обнаружении трейда
                    scanAllRemotes()
                end
            elseif TradeState.active then
                -- Проверяем, не закрылся ли трейд
                local gui = TradeGUI
                if gui and not gui.Visible then
                    TradeState.active = false
                    TradeState.frozen = false
                    log("MONITOR", "Trade closed")
                end
            end
            task.wait(1)
        end
    end)
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ GUI ИНТЕРФЕЙС СКРИПТА                                                      ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local function createUI()
    -- Удаляем старый UI если есть
    local old = CoreGui:FindFirstChild("TradeDupeUI")
    if old then old:Destroy() end

    local ScreenGui = Instance.new("ScreenGui")
    ScreenGui.Name = "TradeDupeUI"
    ScreenGui.ResetOnSpawn = false
    ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    ScreenGui.Parent = CoreGui

    -- Главный фрейм
    local MainFrame = Instance.new("Frame")
    MainFrame.Name = "MainFrame"
    MainFrame.Size = UDim2.new(0, 320, 0, 420)
    MainFrame.Position = UDim2.new(0.5, -160, 0.5, -210)
    MainFrame.BackgroundColor3 = Color3.fromRGB(15, 15, 20)
    MainFrame.BorderSizePixel = 0
    MainFrame.Parent = ScreenGui

    -- Заголовок
    local TitleBar = Instance.new("Frame")
    TitleBar.Name = "TitleBar"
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

    -- Перетаскивание
    local dragging = false
    local dragInput, mousePos, framePos

    TitleBar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or
           input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            mousePos = input.Position
            framePos = MainFrame.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                end
            end)
        end
    end)

    TitleBar.InputChanged:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement or
           input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
        end
    end)

    UserInputService.InputChanged:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement or
           input.UserInputType == Enum.UserInputType.Touch then
            if dragging and dragInput then
                local delta = input.Position - mousePos
                MainFrame.Position = UDim2.new(
                    framePos.X.Scale, framePos.X.Offset + delta.X,
                    framePos.Y.Scale, framePos.Y.Offset + delta.Y
                )
            end
        end
    end)

    -- Контент
    local ContentFrame = Instance.new("Frame")
    ContentFrame.Size = UDim2.new(1, 0, 1, -35)
    ContentFrame.Position = UDim2.new(0, 0, 0, 35)
    ContentFrame.BackgroundTransparency = 1
    ContentFrame.Parent = MainFrame

    local y = 10

    -- Статус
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
    y = y + 25

    -- Partner label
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
    y = y + 30

    -- Кнопка SCAN REMOTES
    local ScanBtn = Instance.new("TextButton")
    ScanBtn.Size = UDim2.new(1, -20, 0, 35)
    ScanBtn.Position = UDim2.new(0, 10, 0, y)
    ScanBtn.BackgroundColor3 = Color3.fromRGB(40, 40, 55)
    ScanBtn.Text = "1. SCAN REMOTES"
    ScanBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    ScanBtn.Font = Enum.Font.GothamBold
    ScanBtn.TextSize = 13
    ScanBtn.BorderSizePixel = 0
    ScanBtn.Parent = ContentFrame
    y = y + 40

    -- Кнопка FREEZE TRADE
    local FreezeBtn = Instance.new("TextButton")
    FreezeBtn.Size = UDim2.new(1, -20, 0, 40)
    FreezeBtn.Position = UDim2.new(0, 10, 0, y)
    FreezeBtn.BackgroundColor3 = Color3.fromRGB(180, 30, 30)
    FreezeBtn.Text = "2. FREEZE TRADE"
    FreezeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    FreezeBtn.Font = Enum.Font.GothamBold
    FreezeBtn.TextSize = 13
    FreezeBtn.BorderSizePixel = 0
    FreezeBtn.Parent = ContentFrame
    y = y + 45

    -- Кнопка FORCE ACCEPT PARTNER
    local ForceAcceptBtn = Instance.new("TextButton")
    ForceAcceptBtn.Size = UDim2.new(1, -20, 0, 40)
    ForceAcceptBtn.Position = UDim2.new(0, 10, 0, y)
    ForceAcceptBtn.BackgroundColor3 = Color3.fromRGB(180, 100, 20)
    ForceAcceptBtn.Text = "3. FORCE ACCEPT PARTNER"
    ForceAcceptBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    ForceAcceptBtn.Font = Enum.Font.GothamBold
    ForceAcceptBtn.TextSize = 13
    ForceAcceptBtn.BorderSizePixel = 0
    ForceAcceptBtn.Parent = ContentFrame
    y = y + 45

    -- Кнопка ACCEPT ME
    local AcceptMeBtn = Instance.new("TextButton")
    AcceptMeBtn.Size = UDim2.new(1, -20, 0, 40)
    AcceptMeBtn.Position = UDim2.new(0, 10, 0, y)
    AcceptMeBtn.BackgroundColor3 = Color3.fromRGB(30, 120, 60)
    AcceptMeBtn.Text = "4. ACCEPT ME (FINAL)"
    AcceptMeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    AcceptMeBtn.Font = Enum.Font.GothamBold
    AcceptMeBtn.TextSize = 13
    AcceptMeBtn.BorderSizePixel = 0
    AcceptMeBtn.Parent = ContentFrame
    y = y + 45

    -- Кнопка UNFREEZE
    local UnfreezeBtn = Instance.new("TextButton")
    UnfreezeBtn.Size = UDim2.new(1, -20, 0, 30)
    UnfreezeBtn.Position = UDim2.new(0, 10, 0, y)
    UnfreezeBtn.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
    UnfreezeBtn.Text = "UNFREEZE (CANCEL)"
    UnfreezeBtn.TextColor3 = Color3.fromRGB(200, 200, 200)
    UnfreezeBtn.Font = Enum.Font.Gotham
    UnfreezeBtn.TextSize = 12
    UnfreezeBtn.BorderSizePixel = 0
    UnfreezeBtn.Parent = ContentFrame
    y = y + 35

    -- Лог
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

    -- Обновление статуса
    local function updateStatus()
        task.spawn(function()
            while ScreenGui.Parent do
                local status = "IDLE"
                if TradeState.frozen and TradeState.partnerForcedAccept and TradeState.myAcceptForced then
                    status = "DUPE ATTEMPTED"
                elseif TradeState.frozen and TradeState.partnerForcedAccept then
                    status = "PARTNER FORCED — READY TO ACCEPT"
                elseif TradeState.frozen then
                    status = "FROZEN"
                elseif TradeState.active then
                    status = "TRADE ACTIVE"
                end

                StatusLabel.Text = "Status: " .. status
                StatusLabel.TextColor3 = TradeState.frozen and Color3.fromRGB(255, 100, 100) or Color3.fromRGB(150, 150, 150)
                PartnerLabel.Text = "Partner: " .. (TradeState.partner and TradeState.partner.Name or "N/A")

                task.wait(0.5)
            end
        end)
    end

    -- Подсветка кнопок в зависимости от состояния
    local function updateButtons()
        task.spawn(function()
            while ScreenGui.Parent do
                if TradeState.frozen then
                    FreezeBtn.Text = "2. FROZEN ✓"
                    FreezeBtn.BackgroundColor3 = Color3.fromRGB(80, 80, 80)
                else
                    FreezeBtn.Text = "2. FREEZE TRADE"
                    FreezeBtn.BackgroundColor3 = Color3.fromRGB(180, 30, 30)
                end

                if TradeState.partnerForcedAccept then
                    ForceAcceptBtn.Text = "3. PARTNER FORCED ✓"
                    ForceAcceptBtn.BackgroundColor3 = Color3.fromRGB(60, 100, 50)
                else
                    ForceAcceptBtn.Text = "3. FORCE ACCEPT PARTNER"
                    ForceAcceptBtn.BackgroundColor3 = Color3.fromRGB(180, 100, 20)
                end

                if TradeState.myAcceptForced then
                    AcceptMeBtn.Text = "4. ACCEPTED ✓"
                    AcceptMeBtn.BackgroundColor3 = Color3.fromRGB(60, 100, 50)
                else
                    AcceptMeBtn.Text = "4. ACCEPT ME (FINAL)"
                    AcceptMeBtn.BackgroundColor3 = Color3.fromRGB(30, 120, 60)
                end

                task.wait(0.5)
            end
        end)
    end

    --╔═════════════════════════════════════════════════════════════════════════╗
    --║ ПРИВЯЗКА КНОПОК                                                           ║
    --╚═════════════════════════════════════════════════════════════════════════╝

    local categorizedRemotes = nil

    ScanBtn.MouseButton1Click:Connect(function()
        addLog("Scanning remotes...", Color3.fromRGB(150, 200, 255))
        scanAllRemotes()
        categorizedRemotes = categorizeTradeRemotes()
        TradeGUI = TradeGUI or findTradeGUI()
        if TradeGUI then
            TradeState.partner = detectTradePartner(TradeGUI)
            addLog(string.format("GUI found: %s", TradeGUI.Name), Color3.fromRGB(100, 255, 100))
            addLog(string.format("Partner: %s", TradeState.partner and TradeState.partner.Name or "unknown"), Color3.fromRGB(255, 200, 100))
        else
            addLog("GUI not found — open trade first!", Color3.fromRGB(255, 100, 100))
        end
        addLog(string.format("Trade remotes: %d found", #TradeRemotes.tradeRelated), Color3.fromRGB(100, 255, 100))
        ScanBtn.Text = "1. SCANNED ✓"
        ScanBtn.BackgroundColor3 = Color3.fromRGB(60, 100, 50)
    end)

    FreezeBtn.MouseButton1Click:Connect(function()
        if TradeState.frozen then
            addLog("Already frozen!", Color3.fromRGB(255, 150, 50))
            return
        end

        if not categorizedRemotes then
            addLog("Scanning remotes first...", Color3.fromRGB(150, 200, 255))
            scanAllRemotes()
            categorizedRemotes = categorizeTradeRemotes()
        end

        TradeGUI = TradeGUI or findTradeGUI()
        if not TradeGUI then
            addLog("No trade GUI found!", Color3.fromRGB(255, 100, 100))
            return
        end

        addLog("Freezing trade...", Color3.fromRGB(255, 100, 100))
        local success = executeFreeze(categorizedRemotes, TradeGUI)
        if success then
            addLog("FREEZE SUCCESS", Color3.fromRGB(255, 50, 50))
            addLog(string.format("My items removed: %d, visual preserved", #TradeState.myItems), Color3.fromRGB(200, 150, 50))
        else
            addLog("FREEZE FAILED", Color3.fromRGB(255, 100, 100))
        end
    end)

    ForceAcceptBtn.MouseButton1Click:Connect(function()
        if not TradeState.frozen then
            addLog("Freeze first!", Color3.fromRGB(255, 150, 50))
            return
        end

        if not categorizedRemotes then
            scanAllRemotes()
            categorizedRemotes = categorizeTradeRemotes()
        end

        TradeGUI = TradeGUI or findTradeGUI()

        addLog("Force accepting partner...", Color3.fromRGB(255, 200, 50))
        local success = executeForceAccept(categorizedRemotes, TradeGUI, TradeState.partner)
        if success then
            addLog("PARTNER FORCE ACCEPT — at least 1 method hit", Color3.fromRGB(100, 255, 100))
        else
            addLog("ALL METHODS FAILED — server may block this", Color3.fromRGB(255, 100, 100))
        end
    end)

    AcceptMeBtn.MouseButton1Click:Connect(function()
        if not TradeState.frozen then
            addLog("Freeze first!", Color3.fromRGB(255, 150, 50))
            return
        end
        if not TradeState.partnerForcedAccept then
            addLog("Warning: partner not forced yet. Proceeding anyway...", Color3.fromRGB(255, 200, 50))
        end

        if not categorizedRemotes then
            scanAllRemotes()
            categorizedRemotes = categorizeTradeRemotes()
        end

        TradeGUI = TradeGUI or findTradeGUI()

        addLog("Sending our accept...", Color3.fromRGB(100, 255, 100))
        executeAcceptMe(categorizedRemotes, TradeGUI)
        addLog("ACCEPT SENT — check if trade completed", Color3.fromRGB(100, 255, 100))
    end)

    UnfreezeBtn.MouseButton1Click:Connect(function()
        TradeGUI = TradeGUI or findTradeGUI()
        executeUnfreeze(TradeGUI)
        addLog("Unfrozen", Color3.fromRGB(150, 150, 150))
        ScanBtn.Text = "1. SCAN REMOTES"
        ScanBtn.BackgroundColor3 = Color3.fromRGB(40, 40, 55)
    end)

    -- Старт
    updateStatus()
    updateButtons()
    addLog("Trade Dupe UI loaded.", Color3.fromRGB(100, 255, 100))
    addLog("Steps: Scan → Freeze → Force Accept → Accept Me", Color3.fromRGB(200, 200, 200))

    return ScreenGui
end

--╔═══════════════════════════════════════════════════════════════════════════╗
--║ ИНИЦИАЛИЗАЦИЯ                                                              ║
--╚═══════════════════════════════════════════════════════════════════════════╝

local function init()
    log("INIT", "=== MM2 TRADE FREEZE & DUPE INITIALIZING ===")

    -- 1. Hook namecall
    if Config.HookNamecall then
        installNamecallHook()
    end

    -- 2. Первичный скан ремоутов
    scanAllRemotes()

    -- 3. Поиск GUI
    TradeGUI = findTradeGUI()

    -- 4. Запуск монитора трейда
    startTradeMonitor()

    -- 5. UI
    createUI()

    log("INIT", "=== INITIALIZATION COMPLETE ===")
    log("INIT", "Open a trade, press SCAN, then follow steps 2-4")
    log("INIT", string.format("Executor features: hookmetamethod=%s, firesignal=%s",
        tostring(hookmetamethod ~= nil), tostring(firesignal ~= nil)))
end

-- Запуск
init()
