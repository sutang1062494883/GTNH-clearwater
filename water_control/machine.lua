-- machine.lua
-- 设备扫描与实测状态；建议并行只保存在 CONFIG.CALCULATED。
local component = require("component")
local computer = require("computer")
local cfgModule = require("config")
local CONFIG, CONST = cfgModule.CONFIG, cfgModule.CONST
local utils = require("utils")
local fluid = require("fluid")
local oc = fluid.oc

local machine = {}
local machines, devices = {}, {}
for level = 0, 8 do machines[level] = { proxies = {} } end
local scanResult = { total = 0, host = 0, units = {} }
local STATS_INTERVAL = 10
local lastStats, polled

function machine.devices() return devices end
function machine.getMachines() return machines end
function machine.getScanResult() return scanResult end
function machine.getMEInterfaceStatus() return fluid.isConnected() end

function machine.invalidateStatsCache()
    lastStats, polled = nil, false
    for _, device in ipairs(devices) do
        device.parallel, device.success = nil, nil
    end
end

local function readBoolean(proxy, method)
    local value, reason = oc.call(proxy, method)
    if type(value) == "boolean" then return value end
    return nil, tostring(reason or (method .. " 未返回布尔值"))
end

local function parseParallel(line)
    local start = line:find("parallel") or line:find("并行") or line:find("并联")
    if not start then return nil end
    local prefix = line:sub(1, start - 1)
    if prefix:find("max") or prefix:find("最大") or prefix:find("上限") or prefix:find("建议")
        or prefix:find("suggest") or prefix:find("limit") then return nil end
    local suffix = line:sub(start):gsub("^parallels?", ""):gsub("^并行", ""):gsub("^并联", "")
    suffix = suffix:gsub("^%s*count", ""):gsub("^数量", ""):gsub("^数", "")
    local text, rest = suffix:match("^%s*[:=]?%s*x?%s*([%d,%.]+)%s*(.*)")
    if not text or rest:sub(1, 1) == "%" then return nil end
    local n = tonumber((text:gsub(",", "")))
    if n and n >= 1 and n <= CONST.MAX_SINGLE_PARALLEL and n == math.floor(n) then return n end
end

local function parseSuccess(line)
    local suffix = line:match("success(.*)") or line:match("成功(.*)")
    if not suffix then return nil end
    suffix = suffix:gsub("^%s*rate", ""):gsub("^%s*chance", ""):gsub("^率", ""):gsub("^概率", "")
    local text = suffix:match("^%s*[:=]?%s*([+-]?%d+%.?%d*)")
    local n = tonumber(text)
    if n and n >= 0 and n <= 100 then return n end
end

local function readStats(proxy)
    local lines, state, first = oc.call(proxy, "getSensorInformation")
    if not lines then return nil, nil end
    local success, parallel
    local ok = oc.each(lines, function(key, line)
        if line == nil then line = key end
        if type(line) ~= "string" then return end
        local clean = line:gsub("§.", ""):gsub("：", ":"):gsub("％", "%%"):lower()
        success = success or parseSuccess(clean)
        parallel = parallel or parseParallel(clean)
    end, state, first)
    if ok then return success, parallel end
    return nil, nil
end

local function refreshStats(now, force)
    if not force and lastStats and now >= lastStats and now - lastStats < STATS_INTERVAL then return end
    for _, device in ipairs(devices) do
        if device.level ~= nil then device.success, device.parallel = readStats(device.proxy) end
    end
    lastStats = now
end

function machine.poll(now, forceStats)
    for _, device in ipairs(devices) do
        local proxy = device.proxy
        if device.kind == "requester" then
            device.active = readBoolean(proxy, "active")
        else
            device.active = readBoolean(proxy, "isMachineActive")
            device.allowed = readBoolean(proxy, "isWorkAllowed")
            device.progress, device.duration = nil, nil
            if device.kind == "unit" and device.active then
                local duration = oc.call(proxy, "getWorkMaxProgress")
                local progress = oc.call(proxy, "getWorkProgress")
                if type(duration) == "number" and duration > 0 and type(progress) == "number" then
                    device.progress, device.duration = progress, duration
                end
            end
        end
    end
    refreshStats(now or computer.uptime(), forceStats)
    polled = true
    return devices
end

function machine.getMachineStats(level)
    if not polled then refreshStats(computer.uptime()) end
    for _, device in ipairs(devices) do
        if device.level == level and (device.success ~= nil or device.parallel ~= nil) then
            return device.success, device.parallel
        end
    end
    return nil, nil
end

function machine.isWaterPlantRunning()
    local found, failure = false, nil
    for _, device in ipairs(devices) do
        if device.kind == "plant" then
            found = true
            local active, reason = readBoolean(device.proxy, "isMachineActive")
            device.active = active
            if active == true then return true end
            if reason then failure = device.address .. ": " .. reason end
        end
    end
    if not found then return false, "未检测到净水厂主机" end
    return false, failure
end

local MAX_POWER = 9007199254740991

local function positive(value)
    return type(value) == "number" and value > 0 and value < math.huge
end

local function energyPower(proxy, name)
    local divisor
    if name:find("hatch.energytunnel", 1, true) then
        divisor = 24
    elseif name:find("hatch.energywirelesstunnel", 1, true) then
        local tier = tonumber(name:match("tunnel(%d+)"))
        local voltage = oc.call(proxy, "getInputVoltage")
        if positive(tier) and positive(voltage) then
            return 256 * 4 ^ (tier - 1) * voltage
        end
        divisor = 4000
    elseif name:find("hatch.energymulti", 1, true) or name:find("hatch.energywirelessmulti", 1, true) then
        local amps = tonumber(name:match("multi(%d+)") or name:match("tier%.(%d+)"))
        local voltage = oc.call(proxy, "getInputVoltage")
        if positive(amps) and positive(voltage) then return 1.0 * amps * voltage end
    end
    if divisor then
        local capacity = oc.call(proxy, "getEUCapacity")
        if positive(capacity) then return math.floor(capacity / divisor) end
    end
end

local function scanGT(register)
    local total, skipped = 0, 0
    local addresses, reason = oc.addresses("gt_machine")
    for _, address in ipairs(addresses or {}) do
        local proxy = oc.call(component, "proxy", address)
        local name = proxy and oc.call(proxy, "getName")
        if type(name) ~= "string" then
            skipped = skipped + 1
        else
            local level = CONST.MACHINE_NAMES[name]
            local kind, power
            if level ~= nil then
                kind = level == 0 and "plant" or "unit"
            elseif name:find("hatch.energy", 1, true) then
                kind = "energy"
                power = energyPower(proxy, name)
                if positive(power) and power <= MAX_POWER - total and power == math.floor(power) then
                    power = math.floor(power)
                    total = total + power
                else
                    power = nil
                    skipped = skipped + 1
                end
            end
            if kind and register then
                register({kind = kind, level = level, address = address, proxy = proxy, name = name, power = power})
            end
        end
    end
    CONFIG.TOTAL_POWER = total
    return total, skipped, reason
end

function machine.scanAndCalculateTotalPower()
    local total = scanGT()
    return total > 0, total
end

local function registerDevice(device)
    devices[#devices + 1] = device
    local level = device.level
    if level ~= nil then
        local proxies = machines[level].proxies
        proxies[#proxies + 1] = device.proxy
        scanResult.total = scanResult.total + 1
        scanResult.units[level] = (scanResult.units[level] or 0) + 1
        if level == 0 then scanResult.host = scanResult.host + 1 end
    end
end

function machine.initializeMachinesAndPower()
    for level = 0, 8 do machines[level].proxies = {} end
    devices, lastStats, polled = {}, nil, false
    scanResult = { total = 0, host = 0, units = {} }
    local total, skipped, gtError = scanGT(registerDevice)
    local addresses, requesterError = oc.addresses("level_maintainer")
    for _, address in ipairs(addresses or {}) do
        local proxy = oc.call(component, "proxy", address)
        if proxy then
            registerDevice({kind = "requester", address = address, proxy = proxy, name = "level_maintainer"})
        else
            skipped = skipped + 1
        end
    end
    table.sort(devices, function(a, b) return a.address < b.address end)
    local message = string.format("[扫描] 净水机器 %d 台，主机 %d 台，扫描总功率 %s EU/t",
        scanResult.total, scanResult.host, utils.formatNumber(total))
    if skipped > 0 then message = message .. "，读取异常 " .. skipped .. " 台" end
    if gtError or requesterError then message = message .. "，" .. tostring(gtError or requesterError) end
    return true, message
end

local function parseSlot(data)
    if data.isEnable ~= true or data.isFluid ~= true then return end
    local name = type(data.fluid) == "table" and data.fluid.name or data.name
    if type(name) ~= "string" then return end
    local clean = name:lower():gsub("^.-:", "")
    local level = tonumber(clean:match("^grade([1-8])%s*[_-]?%s*purifiedwater$"))
    local quantity = tonumber(data.quantity)
    if level and positive(quantity) and quantity >= 1 then
        return level, {threshold = math.floor(quantity), enabled = true, fluidId = name}
    end
end

function machine.readRequesters()
    local addresses, reason = oc.addresses("level_maintainer")
    if not addresses then return nil, reason end
    local result = {}
    for _, address in ipairs(addresses) do
        local proxy, err = oc.call(component, "proxy", address)
        if not proxy then return nil, tostring(err or "无法连接维护器 " .. address) end
        for slot = 1, 5 do
            local data, why = oc.call(proxy, "getSlot", slot)
            if data ~= nil or why then
                if type(data) ~= "table" then
                    return nil, string.format("维护器 %s 槽位 %d: %s", address, slot, tostring(why or "返回异常"))
                end
                local ok, level, entry = pcall(parseSlot, data)
                if not ok then return nil, tostring(level) end
                if level then result[level] = entry end
            end
        end
    end
    return result
end

function machine.loadCacheConfigFromRequesters()
    local entries, reason = machine.readRequesters()
    if not entries then return false, reason end
    CONFIG.CACHED_LEVELS = {}
    for level = 1, 8 do
        local entry = entries[level]
        if entry then
            CONFIG.CACHED_CONFIG[level] = entry
            table.insert(CONFIG.CACHED_LEVELS, level)
        else
            CONFIG.CACHED_CONFIG[level] = { threshold = 0, enabled = false, fluidId = CONST.FLUID_NAMES[level] }
        end
    end
    return true
end

function machine.calculateAndSaveLevelParams()
    for level = 1, 8 do
        local deployedCount = #machines[level].proxies
        local powerPerParallel = CONST.POWER_LEVELS[level] or 0
        if deployedCount > 0 and powerPerParallel > 0 then
            local systemMaxTotalParallel = math.floor(CONFIG.TOTAL_POWER / powerPerParallel)
            local suggestSingleParallel = math.min(
                math.floor(systemMaxTotalParallel / deployedCount), CONST.MAX_SINGLE_PARALLEL)
            CONFIG.CALCULATED.SUGGEST_SINGLE_PARALLEL[level] = suggestSingleParallel
            CONFIG.CALCULATED.SINGLE_MACHINE_POWER[level] = powerPerParallel * suggestSingleParallel
            CONFIG.CALCULATED.LEVEL_TOTAL_POWER[level] = deployedCount * CONFIG.CALCULATED.SINGLE_MACHINE_POWER[level]
            CONFIG.CALCULATED.LEVEL_TOTAL_PARALLEL[level] = deployedCount * suggestSingleParallel
        else
            CONFIG.CALCULATED.SUGGEST_SINGLE_PARALLEL[level] = 0
            CONFIG.CALCULATED.SINGLE_MACHINE_POWER[level] = 0
            CONFIG.CALCULATED.LEVEL_TOTAL_POWER[level] = 0
            CONFIG.CALCULATED.LEVEL_TOTAL_PARALLEL[level] = 0
        end
    end
end

function machine.updateMinimumStocks()
    CONFIG.CALCULATED.MINIMUM_STOCK = {}
    local maxEnabledLevel = 0
    for level = 1, 8 do
        local cfg = CONFIG.CACHED_CONFIG[level]
        if cfg and cfg.enabled then
            maxEnabledLevel = math.max(maxEnabledLevel, level)
        end
    end
    for level = 1, maxEnabledLevel - 1 do
        local nextLevelParallel = CONFIG.CALCULATED.LEVEL_TOTAL_PARALLEL[level + 1]
        if nextLevelParallel and nextLevelParallel > 0 then
            CONFIG.CALCULATED.MINIMUM_STOCK[level] =
                nextLevelParallel * CONST.MIN_STOCK_MULTIPLIER * CONST.STOCK_PER_PARALLEL
        end
    end
end

return machine
