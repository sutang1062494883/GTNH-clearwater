-- persistence.lua
local serialization = require("serialization")
local filesystem = require("filesystem")
local computer = require("computer")
local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG
local CONST = cfgModule.CONST
local UI = require("ui_config")
local persistence = {}

local SAVE_FILE = "/water_control_v2.dat"
local BACKUP = SAVE_FILE .. ".bak"
local TEMP = SAVE_FILE .. ".tmp"
local PREVIOUS = SAVE_FILE .. ".prev"
local LEGACY = "/water_control_history.dat"
local MAX_BYTES = 64 * 1024

local function integer(value, low, high, default)
    if type(value) == "number" and value >= low and value <= high and value % 1 == 0 then
        return math.floor(value)
    end
    return default
end

local function copySettings(src, dst)
    dst.percent = integer(src.percent, 1, 100, 90)
    dst.powerPercent = integer(src.powerPercent, 1, 100, 100)
    dst.timeout = integer(src.timeout, 10, 3600, 300)
    dst.retry = integer(src.retry, 0, 10, 3)
    dst.pause = integer(src.pause, 10, 86400, 300)
    local levels = type(src.levels) == "table" and src.levels or {}
    for i = 1, 8 do
        local from = type(levels[i]) == "table" and levels[i] or {}
        local to = dst.levels[i] or {}
        to.source = from.source == "manual" and "manual" or "auto"
        to.enabled = from.enabled == true
        to.goal = integer(from.goal, 0, 1e15, 0)
        to.custom = integer(from.custom, 1, 100)
        to.limit = integer(from.limit, 0, CONST.MAX_SINGLE_PARALLEL, 0)
        to.holding = from.holding == true
        to.heldTarget = integer(from.heldTarget, 0, 1e15)
        dst.levels[i] = to
    end
    return dst
end

local function cleanCache(src)
    local result = {}
    if type(src) ~= "table" then return result end
    for i = 1, 8 do
        local entry = src[i]
        local threshold = type(entry) == "table" and integer(entry.threshold, 0, 1e15)
        if threshold then
            local name = entry.fluidId
            if type(name) ~= "string" or #name > 128 or not name:match("^[%w_:%.%-]+$") then
                name = CONST.FLUID_NAMES[i]
            end
            result[i] = {threshold = threshold, enabled = entry.enabled == true, fluidId = name}
        end
    end
    return result
end

local function validTime(value)
    return type(value) == "number" and value >= -1e12 and value <= 1e12
end

local function cleanPoint(point, upper)
    if type(point) ~= "table" or not validTime(point.time) or point.time > upper
        or type(point.levels) ~= "table" then return end
    local levels = {}
    for i = 1, 8 do
        local value = point.levels[i]
        if type(value) ~= "number" or not (value >= 0 and value < math.huge) then return end
        levels[i] = value
    end
    return {time = point.time, levels = levels}
end

local function cleanHistory(src, limit, upper)
    local result = {}
    if type(src) ~= "table" then return result end
    -- 损坏的数组可能有空洞或乱序，只保留最新的 limit 个完整快照。
    for key, raw in pairs(src) do
        if type(key) == "number" and key > 0 and key % 1 == 0 then
            local point = cleanPoint(raw, upper)
            if point and (#result < limit or point.time >= result[1].time) then
                local i = #result
                while i > 0 and result[i].time > point.time do i = i - 1 end
                if i > 0 and result[i].time == point.time then
                    result[i] = point
                else
                    table.insert(result, i + 1, point)
                    if #result > limit then table.remove(result, 1) end
                end
            end
        end
    end
    return result
end

local function snapshot()
    local now = computer.uptime()
    local report, limits = CONFIG.REPORT, CONST.REPORT_CONST
    return {
        version = 2,
        saveUptime = now,
        settings = copySettings(CONFIG.SETTINGS, {levels = {}}),
        broadcastEnabled = CONFIG.SYNC.BROADCAST_ENABLED == true,
        cachedConfig = cleanCache(CONFIG.CACHED_CONFIG),
        historyData = cleanHistory(UI.historyData, UI.MAX_HISTORY_POINTS, now),
        hourData = cleanHistory(report.HOUR_DATA, limits.MAX_HOUR_POINTS, now),
        dayData = cleanHistory(report.DAY_DATA, limits.MAX_DAY_POINTS, now),
        lastSampleTime = validTime(UI.lastSampleTime) and UI.lastSampleTime or nil,
        lastHourAggTime = validTime(report.lastHourAggTime) and report.lastHourAggTime or nil,
        lastDayAggTime = validTime(report.lastDayAggTime) and report.lastDayAggTime or nil
    }
end

local function exists(path)
    local found, err = filesystem.exists(path)
    if not found and err then error(err, 0) end
    return found
end

local function withFile(path, mode, action)
    local file, err = io.open(path, mode)
    if not file then error("无法打开文件：" .. tostring(err), 0) end
    local ok, value, reason = pcall(action, file)
    local closed, status, closeErr = pcall(file.close, file)
    if not ok then error(value, 0) end
    if reason or value == false then error(reason or "读写失败", 0) end
    if not closed or status == false or closeErr then error("文件关闭失败", 0) end
    return value
end

local function readFile(path)
    return withFile(path, "rb", function(file) return file:read(MAX_BYTES + 1) end)
end

local function decode(path)
    local text = readFile(path)
    if not text or #text > MAX_BYTES or text:find("[()]") then return end
    local ok, data = pcall(serialization.unserialize, text)
    if not ok or type(data) ~= "table" then return end
    if path == LEGACY then
        if type(data.historyData) == "table" or type(data.hourData) == "table"
            or type(data.dayData) == "table" or type(data.cachedConfig) == "table"
            or type(data.broadcastEnabled) == "boolean" then return data end
    elseif data.version == 2 and type(data.settings) == "table" and type(data.settings.levels) == "table" then
        return data
    end
end

local function writeTemp()
    local text = serialization.serialize(snapshot())
    if type(text) ~= "string" or #text == 0 or #text > MAX_BYTES then error("存档大小异常", 0) end
    withFile(TEMP, "wb", function(file)
        local written, err = file:write(text)
        if not written then error(err or "临时文件写入失败", 0) end
        if file.flush then return file:flush() end
        return true
    end)
    if readFile(TEMP) ~= text then error("临时文件回读校验失败", 0) end
end

local function move(from, to)
    local ok, moved = pcall(filesystem.rename, from, to)
    return ok and moved
end

local function save()
    writeTemp()
    local movedMain, movedBackup
    if exists(SAVE_FILE) then
        -- 损坏的主档只暂存，不能覆盖上次可用的备份。
        local target = decode(SAVE_FILE) and BACKUP or PREVIOUS
        if exists(PREVIOUS) and not filesystem.remove(PREVIOUS) then
            error("无法清理上次暂存文件", 0)
        end
        if target == BACKUP and exists(BACKUP) then
            if not move(BACKUP, PREVIOUS) then error("无法暂存原备份", 0) end
            movedBackup = true
        end
        if move(SAVE_FILE, target) then movedMain = target end
        if not movedMain then
            if movedBackup then move(PREVIOUS, BACKUP) end
            error("无法备份主档", 0)
        end
    end
    if not move(TEMP, SAVE_FILE) then
        if movedMain and not move(movedMain, SAVE_FILE) then error("替换失败，原文件保留在 " .. movedMain, 0) end
        if movedBackup and not move(PREVIOUS, BACKUP) then error("替换失败，原备份保留在 " .. PREVIOUS, 0) end
        error("替换失败，已回滚", 0)
    end
    if movedBackup or movedMain == PREVIOUS then pcall(filesystem.remove, PREVIOUS) end
end

function persistence.save()
    local ok, err = pcall(save)
    if not ok then
        pcall(filesystem.remove, TEMP)
        return false, "保存失败：" .. tostring(err)
    end
    return true
end

local function latest(points)
    return points[#points] and points[#points].time
end

local function restoreSeries(dst, points, last, base, now)
    local newest = latest(points)
    if not validTime(last) or last > base or (newest and last < newest) then last = newest or base end
    for i = #dst, 1, -1 do dst[i] = nil end
    for i, point in ipairs(points) do
        point.time = now - (base - point.time)
        dst[i] = point
    end
    return now - (base - last)
end

local function restore(data, legacy)
    local now = computer.uptime()
    local report, limits = CONFIG.REPORT, CONST.REPORT_CONST
    local base = validTime(data.saveUptime) and data.saveUptime >= 0 and data.saveUptime
    local history = cleanHistory(data.historyData, UI.MAX_HISTORY_POINTS, base or math.huge)
    local hours = cleanHistory(data.hourData, limits.MAX_HOUR_POINTS, base or math.huge)
    local days = cleanHistory(data.dayData, limits.MAX_DAY_POINTS, base or math.huge)
    -- uptime 重启后归零；所有曲线与定时器共用同一偏移，允许旧点落在负时间。
    base = base or math.max(latest(history) or 0, latest(hours) or 0, latest(days) or 0)
    UI.lastSampleTime = restoreSeries(UI.historyData, history, data.lastSampleTime, base, now)
    report.lastHourAggTime = restoreSeries(report.HOUR_DATA, hours, data.lastHourAggTime, base, now)
    report.lastDayAggTime = restoreSeries(report.DAY_DATA, days, data.lastDayAggTime, base, now)
    if type(data.broadcastEnabled) == "boolean" then CONFIG.SYNC.BROADCAST_ENABLED = data.broadcastEnabled end
    copySettings(legacy and {} or data.settings, CONFIG.SETTINGS)
    local cached = cleanCache(data.cachedConfig)
    for i = #CONFIG.CACHED_LEVELS, 1, -1 do CONFIG.CACHED_LEVELS[i] = nil end
    for i = 1, 8 do
        CONFIG.CACHED_CONFIG[i] = cached[i]
        if cached[i] and cached[i].enabled then table.insert(CONFIG.CACHED_LEVELS, i) end
    end
end

local function load()
    local failure
    for _, path in ipairs({SAVE_FILE, BACKUP, LEGACY}) do
        local ok, found = pcall(exists, path)
        if not ok then
            failure = "无法检查存档：" .. path
        elseif found then
            local read, data = pcall(decode, path)
            if read and data then
                restore(data, path == LEGACY)
                if path == BACKUP then return true, "已从备份恢复历史与设置" end
                if path == LEGACY then return true, "已导入旧版历史，八级使用自动来源，下次保存写入 v2" end
                return true, "历史与设置加载完成"
            end
            failure = failure or ("存档损坏或无法读取：" .. path)
        end
    end
    if failure then return false, failure end
    local now = computer.uptime()
    CONFIG.REPORT.lastHourAggTime, CONFIG.REPORT.lastDayAggTime = now, now
    return true, "首次运行，已初始化报表"
end

function persistence.load()
    local ok, result, msg = pcall(load)
    if not ok then return false, "加载失败：" .. tostring(result) end
    return result, msg
end

return persistence
