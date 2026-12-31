-- alert.lua
-- 告警状态判断：库存告警、功率负载告警

local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG
local CONST = cfgModule.CONST
local fluid = require("fluid")

local alert = {}

function alert.getLevelStockAlert(level)
    local cfg = CONFIG.CACHED_CONFIG[level]
    if not cfg or not cfg.enabled then return "normal" end
    local fluidName = cfg.fluidId or CONST.FLUID_NAMES[level]
    local current = fluid.getAmount(fluidName)
    if current == nil then return "normal" end
    local target = math.max(cfg.threshold or 0, CONFIG.CALCULATED.MINIMUM_STOCK[level] or 0)
    if target <= 0 then return "normal" end
    local ratio = current / target
    if ratio <= CONFIG.ALERT.STOCK_CRITICAL_RATIO then
        return "critical"
    elseif ratio <= CONFIG.ALERT.STOCK_WARNING_RATIO then
        return "warning"
    end
    return "normal"
end

function alert.getPowerAlertStatus()
    local usedPower = 0
    if CONFIG.LAST_ACTIVE_LEVEL then
        for level = 1, 8 do
            if CONFIG.LAST_ACTIVE_LEVEL[level] then
                usedPower = usedPower + (CONFIG.CALCULATED.LEVEL_TOTAL_POWER[level] or 0)
            end
        end
    end
    if CONFIG.TOTAL_POWER <= 0 then return "normal" end
    local ratio = usedPower / CONFIG.TOTAL_POWER
    if ratio >= CONFIG.ALERT.POWER_HIGH_LOAD_RATIO then
        return "warning"
    end
    return "normal"
end

function alert.new()
    local list, current, seq = {}, {}, 0
    local self = {list = list}
    function self.set(key, msg, sev, level, address, repeatEvent)
        local a = current[key]
        if not msg then
            if a then a.active, current[key] = false, nil end
            return
        end
        if a and not repeatEvent and a.msg == msg and a.sev == sev then return end
        seq = seq + 1
        if a then
            for i, row in ipairs(list) do if row == a then table.remove(list, i); break end end
        end
        a = {id = seq, time = require("computer").uptime(), code = key:match("^[^:]+"), msg = msg,
            level = level, address = address, count = a and a.count + 1 or 1, active = true, acked = false, sev = sev or "warn"}
        current[key] = a
        table.insert(list, 1, a)
        if #list > 80 then
            local old = table.remove(list)
            if old.active then
                for k, v in pairs(current) do if v == old then current[k] = nil; break end end
            end
        end
    end
    function self.ack(id)
        for _, row in ipairs(list) do if not id or row.id == id then row.acked = true end end
    end
    return self
end

return alert