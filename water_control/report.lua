-- report.lua
-- 高频历史与定时快照：近 24 小时每 10 分钟，近 7 天每 6 小时。
local computer = require("computer")
local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG
local CONST = cfgModule.CONST
local fluid = require("fluid")
local UI = require("ui_config")
local report = {}

local function readLevels()
    local levels = {}
    for i = 1, 8 do
        local cfg = CONFIG.CACHED_CONFIG[i]
        local name = cfg and cfg.fluidId or CONST.FLUID_NAMES[i]
        local ok, value = pcall(fluid.getAmount, name)
        if not ok or type(value) ~= "number" or not (value >= 0 and value < math.huge) then
            return nil, "T" .. i .. " 流体缓存不可用，已跳过本次采样"
        end
        levels[i] = value
    end
    return levels
end

local function append(points, now, levels, limit, interval)
    local last = points[#points]
    if last and last.time == now then
        last.levels = levels
        return
    end
    points[#points + 1] = {time = now, levels = levels}
    while #points > limit or points[1].time < now - limit * interval do
        table.remove(points, 1)
    end
end

function report.sampleFluidHistory(force)
    local now = computer.uptime()
    if not force and #UI.historyData > 0 and now - UI.lastSampleTime < UI.SAMPLE_INTERVAL then return true end
    local levels, err = readLevels()
    if not levels then return false, err end
    append(UI.historyData, now, levels, UI.MAX_HISTORY_POINTS, UI.SAMPLE_INTERVAL)
    UI.lastSampleTime = now
    return true
end

function report.aggregateReportData()
    local now = computer.uptime()
    local data, limits = CONFIG.REPORT, CONST.REPORT_CONST
    local hourDue = now - data.lastHourAggTime >= limits.HOUR_INTERVAL
    local dayDue = now - data.lastDayAggTime >= limits.DAY_INTERVAL
    if not hourDue and not dayDue then return true end

    -- 聚合也要检查当前缓存，避免把断网前的最后一个点复制成新数据。
    local levels, err = readLevels()
    if not levels then return false, err end
    if hourDue then
        append(data.HOUR_DATA, now, levels, limits.MAX_HOUR_POINTS, limits.HOUR_INTERVAL)
        data.lastHourAggTime = now
    end
    if dayDue then
        if hourDue then levels = {table.unpack(levels)} end
        append(data.DAY_DATA, now, levels, limits.MAX_DAY_POINTS, limits.DAY_INTERVAL)
        data.lastDayAggTime = now
    end
    return true
end

function report.getFluid1hAgo(level)
    if #UI.historyData < 2 then return nil end
    return UI.historyData[1].levels[level]
end

function report.initTimeBase()
    local now = computer.uptime()
    CONFIG.REPORT.lastHourAggTime = now
    CONFIG.REPORT.lastDayAggTime = now
end

return report
