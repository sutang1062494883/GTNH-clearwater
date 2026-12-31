local cfg = require("config")
local C, K = cfg.CONFIG, cfg.CONST
local machine = require("machine")
local fluid = require("fluid")
local UI = require("ui_config")
local scheduler = {}

local function mark(t, status, severity, reason)
    t.status, t.severity, t.reason = status, severity, reason
end

local function demand(t, policy)
    if t.cur == nil then return false end
    local was = policy.holding
    if t.target <= 0 then
        policy.holding = false
    elseif t.cur >= t.target then
        policy.holding = true
    elseif policy.heldTarget ~= t.target or t.cur < t.min or t.cur / t.target <= t.restart / 100 then
        policy.holding = false
    end
    local held = policy.holding and t.target or nil
    local changed = was ~= policy.holding or policy.heldTarget ~= held
    policy.heldTarget, t.holding = held, policy.holding
    return changed
end

function scheduler.new(alerts, log)
    local self = {levels = {}, used = 0, budget = 0, reason = "调度停止"}
    local policy, calc = C.SETTINGS, C.CALCULATED
    local nodes, paused, missing = {}, {}, {}
    local function node(d)
        local n = nodes[d.address]
        if not n then n = {level = d.level, tries = 0}; nodes[d.address] = n end
        return n
    end

    function self.rescan()
        local found = {}
        for _, d in ipairs(machine.devices()) do
            if d.kind == "unit" then
                found[d.address] = true
                missing[d.address] = nil
                alerts.set("LOST:" .. d.address)
            end
        end
        for addr, n in pairs(nodes) do
            if not found[addr] then
                if n.start or n.stop then
                    missing[addr] = true
                    alerts.set("LOST:" .. addr, "T" .. n.level .. " 受控单元失联，请检查后重新扫描", "critical", n.level, addr)
                end
                nodes[addr] = nil
            end
        end
    end

    local function write(d, on)
        local result, reason = fluid.oc.call(d.proxy, "setWorkAllowed", on)
        return result ~= false and not reason
    end

    local function clearProgress(d, n)
        n.progress, n.since, n.probe, n.stalled = nil, nil, nil, nil
        alerts.set("STALL:" .. d.address)
    end

    local function progress(d, n, now)
        if d.progress == nil or n.progress ~= d.progress or n.duration ~= d.duration then
            clearProgress(d, n)
            n.progress, n.duration, n.since = d.progress, d.duration, now
        elseif now - n.since >= math.max(15, policy.timeout) and not n.stalled then
            n.probe = n.probe or now + 0.65
        end
    end

    -- 周期性采样可能总是落在相同的工作刻，错峰复查后才告警。
    function self.probe(now)
        for _, d in ipairs(machine.devices()) do
            local n = nodes[d.address]
            if n and n.probe and now >= n.probe then
                n.probe = nil
                local current = fluid.oc.call(d.proxy, "getWorkProgress")
                if current == n.progress and fluid.oc.call(d.proxy, "isMachineActive") == true then
                    n.stalled = true
                    alerts.set("STALL:" .. d.address, "T" .. d.level .. " 运行进度持续不变，请检查供电与原料", "error", d.level, d.address)
                else clearProgress(d, n) end
            end
        end
    end

    local function off(d, n, now)
        local addr = d.address
        n.start, n.idle = nil, nil
        clearProgress(d, n)
        if d.allowed == false and d.active == false then
            n.stop = nil
            alerts.set("STOP:" .. addr)
            return true
        end
        n.stop = n.stop or now
        if d.allowed ~= false then
            if not write(d, false) then
                alerts.set("STOP:" .. addr, "T" .. d.level .. " 停机指令失败，请检查工作许可", "critical", d.level, addr)
            end
        end
        if now - n.stop >= C.STOP_TIMEOUT then
            alerts.set("STOP:" .. addr, "T" .. d.level .. " 停机超时，等待许可与运行反馈", "critical", d.level, addr)
        end
        return false
    end

    function self.shutdownAll(now, emergency)
        UI.systemRunning, UI.fullPowerMode = false, false
        if emergency then C.SYSTEM_EMERGENCY_STOPPED = true end
        for _, d in ipairs(machine.devices()) do
            if d.kind == "unit" then
                local n = node(d)
                n.start, n.idle, n.tries, n.cool, n.stop = nil, nil, 0, nil, now
                clearProgress(d, n)
                if not write(d, false) then
                    alerts.set("STOP:" .. d.address, "T" .. d.level .. " 停机指令失败", "critical", d.level, d.address)
                end
            end
        end
        C.LAST_ACTIVE_LEVEL = {}
        if emergency then alerts.set("EMERGENCY", "已急停，需手动确认启动", "critical") end
        log(emergency and "紧急停机：已请求关闭所有净水单元" or "调度停止，已请求关闭所有净水单元")
    end

    function self.resume(level)
        paused[level] = nil
        for _, n in pairs(nodes) do
            if n.level == level then n.tries, n.cool = 0, nil end
        end
        alerts.set("PAUSE:" .. level)
    end

    local function failed(d, n, reason, now)
        local i, addr = d.level, d.address
        off(d, n, now)
        if n.tries >= policy.retry then
            n.cool = now + policy.pause
            reason = reason .. "，暂停 " .. policy.pause .. " 秒"
        else
            n.tries = n.tries + 1
            reason = reason .. "，重试 " .. n.tries .. "/" .. policy.retry
        end
        alerts.set("START:" .. addr, "T" .. i .. " " .. reason, "error", i, addr, true)
        log("T" .. i .. " " .. addr:sub(1, 8) .. " " .. reason)
    end

    local function collect(now)
        local rows, groups = {}, {}
        self.budget = math.floor(C.TOTAL_POWER * (policy.powerPercent / 100))
        for i = 1, 8 do
            local p, target = policy.levels[i], C.CACHED_CONFIG[i]
            local enabled = target.enabled and target.threshold > 0
            rows[i] = {level = i, name = K.STAGES[i], enabled = enabled, source = p.source,
                goal = target.threshold, cur = fluid.getAmount(target.fluidId), limit = p.limit,
                custom = p.custom, restart = p.custom or policy.percent, holding = p.holding,
                count = 0, active = 0, allowed = 0, remaining = 0, unknown = 0, cooling = 0}
            groups[i] = {}
        end
        for _, d in ipairs(machine.devices()) do
            if d.kind == "unit" then
                local i, n = d.level, node(d)
                local t = rows[i]
                local group = groups[i]
                group[#group + 1] = d
                if d.parallel and d.parallel > 0 then n.peak = math.max(n.peak or 0, d.parallel) end
                t.peak = math.max(t.peak or 0, n.peak or 0)
                t.count = t.count + 1
                if d.active then t.active = t.active + 1 end
                if d.allowed then t.allowed = t.allowed + 1 end
                if d.active == nil or d.allowed == nil then t.unknown = t.unknown + 1 end
                if n.cool and now >= n.cool then n.cool, n.tries = nil, 0 end
                if n.cool then
                    t.cooling = t.cooling + 1
                    t.untilTime = math.min(t.untilTime or math.huge, n.cool)
                end
            end
        end
        local highest = 0
        for i, t in ipairs(rows) do
            t.success, t.actual = machine.getMachineStats(i)
            local cost = K.POWER_LEVELS[i]
            local maxP = math.min(K.MAX_SINGLE_PARALLEL, math.floor(C.TOTAL_POWER / cost / math.max(1, t.count)))
            -- 净水单元没有并行写入 API。未知配置按整级独占估算；实测峰值只能上调预留。
            local requested = t.limit > 0 and t.limit or math.max(1, maxP)
            t.parallel = t.count == 0 and 0 or math.max(requested, t.peak or 0)
            t.power = t.count * t.parallel * cost
            t.input = t.count * t.parallel * K.STOCK_PER_PARALLEL
            calc.SUGGEST_SINGLE_PARALLEL[i] = t.parallel
            calc.SINGLE_MACHINE_POWER[i] = t.parallel * cost
            calc.LEVEL_TOTAL_PARALLEL[i] = t.count * t.parallel
            calc.LEVEL_TOTAL_POWER[i] = t.power
            if t.enabled then highest = i end
            if t.cooling > 0 and t.cooling == t.count then
                paused[i] = t.untilTime
                t.remaining = math.max(1, math.ceil(paused[i] - now))
            else paused[i] = nil end
            alerts.set("PAUSE:" .. i, paused[i] and ("T" .. i .. " 全组挂起，期满自动重试"), "error", i)
            alerts.set("PARALLEL:" .. i, t.parallel > requested and ("T" .. i .. " 实测并行超出设置，已上调预算占用"), "warn", i)
        end
        for i, t in ipairs(rows) do
            t.min = i < highest and rows[i+1].input * K.MIN_STOCK_MULTIPLIER or 0
            calc.MINIMUM_STOCK[i] = t.min
            t.target = math.max(t.enabled and t.goal or 0, t.min)
            if demand(t, policy.levels[i]) then self.dirty = true end
            local low = t.enabled and t.cur and t.cur <= t.target * C.ALERT.STOCK_WARNING_RATIO
            local critical = low and t.cur <= t.target * C.ALERT.STOCK_CRITICAL_RATIO
            alerts.set("STOCK:" .. i, low and ("T" .. i .. (critical and " 库存严重不足（≤10%）" or " 库存偏低（≤30%）")), critical and "error" or "warn", i)
        end
        self.levels = rows
        return rows, groups
    end

    local function plan(rows, blocked)
        local desired, left = {}, self.budget
        for _, i in ipairs(UI.fullPowerMode and C.FULL_POWER_PRIORITY or C.PRIORITY_ORDER) do
            local t = rows[i]
            local need = UI.fullPowerMode or (t.target > 0 and not t.holding)
            if t.count == 0 then mark(t, "未部署", need and "warn" or "idle", "未检测到本级净水单元")
            elseif not t.cur then mark(t, "库存未知", "error", "等待 ME 库存有效读数")
            elseif paused[i] then mark(t, "挂起", "error", "连续失败，剩余 " .. t.remaining .. " 秒")
            elseif not need then
                if t.target == 0 then mark(t, "停用", "idle", "本级没有直接目标或上游保底需求")
                elseif t.cur >= t.target then mark(t, "达标", "ok", "库存已达目标，暂停补充")
                else mark(t, "待机", "idle", "降至重启线或低于保底量时补充") end
            elseif blocked then mark(t, "暂停", "warn", blocked)
            elseif not UI.systemRunning then mark(t, "待补充", "idle", "启动调度后按供水顺序补充")
            elseif i > 1 and (not rows[i-1].cur or rows[i-1].cur < t.input) then
                mark(t, "等原料", "warn", "需要 T" .. (i-1) .. " 原水 " .. t.input .. " L")
            elseif t.power > left then
                mark(t, "等功率", "warn", t.power > self.budget and "本级超出预算，请核对单机并行和功率上限" or "其他等级已占用功率，等待释放")
            else
                desired[i], left = true, left - t.power
                mark(t, "待启动", "idle", "正在检查工作许可")
            end
        end
        return desired
    end

    function self.tick(now, blocked)
        if next(missing) then blocked = "受控单元失联" end
        if C.SYSTEM_EMERGENCY_STOPPED then blocked = "急停锁定" end
        local rows, groups = collect(now)
        local desired = plan(rows, blocked)
        local draining, used, actual = false, 0, {}
        for i, group in ipairs(groups) do
            for _, d in ipairs(group) do
                local n = node(d)
                local want = desired[i] and not n.cool
                if not want or n.stop or not n.start then
                    if (UI.systemRunning or n.stop or n.start) and not off(d, n, now) then draining = true end
                    if not want and not n.cool then
                        n.tries = 0
                        alerts.set("START:" .. d.address)
                    end
                elseif d.active == nil or d.allowed == nil then
                    failed(d, n, "状态不可读", now)
                    draining = true
                elseif not d.allowed then
                    failed(d, n, "许可未生效", now)
                    draining = true
                elseif d.active then
                    progress(d, n, now)
                    n.idle, n.tries = nil, 0
                    alerts.set("START:" .. d.address)
                else
                    clearProgress(d, n)
                    n.idle = n.idle or now
                    if now - n.idle >= policy.timeout then
                        failed(d, n, "启动或停转超时", now)
                        draining = true
                    end
                end
                if n.stop then draining = true end
            end
        end
        if not draining then
            for i, group in ipairs(groups) do
                if desired[i] then
                    for _, d in ipairs(group) do
                        local n = node(d)
                        if not n.start and not n.cool then
                            if not write(d, true) then
                                failed(d, n, "启动写入失败", now)
                            else
                                n.start, n.idle = now, now
                                log("T" .. i .. " " .. d.address:sub(1,8) .. " 已请求启动")
                            end
                        end
                    end
                end
            end
        end
        for i, group in ipairs(groups) do
            local t, starting, stopping = rows[i], 0, false
            for _, d in ipairs(group) do
                local n = node(d)
                if n.start then starting = starting + 1 end
                if n.stop then stopping = true end
                d.reason = n.cool and "重试挂起" or n.stop and "等待停机确认" or n.stalled and "运行进度停滞" or n.start and not d.active and "等待启动反馈" or nil
                if n.stalled then t.stalled = true end
                local unknown = d.allowed == nil or d.active == nil
                alerts.set("STATE:" .. d.address, unknown and ("T" .. i .. " 运行状态或许可不可读"), "error", i, d.address)
            end
            if starting > 0 or stopping or t.active > 0 or t.allowed > 0 then used = used + t.power end
            if starting > 0 then actual[i] = true end
            if stopping then mark(t, "停机中", "warn", "等待设备关闭工作许可并完成当前周期")
            elseif desired[i] then
                if t.stalled then mark(t, "进度停滞", "error", "设备反馈运行中，但工作进度持续不变")
                elseif t.active == t.count then mark(t, "生产中", "ok", "运行反馈正常")
                elseif t.active > 0 then mark(t, "部分运行", "warn", "部分单元尚未运行，请查看设备反馈")
                elseif starting > 0 then mark(t, "启动中", "idle", "许可已下发，等待运行反馈")
                elseif draining then mark(t, "切换中", "idle", "等待上一组停机确认")
                else mark(t, "重试中", "warn", "请查看告警记录") end
            elseif not UI.systemRunning and (t.active > 0 or t.allowed > 0) then
                mark(t, "外部控制", "warn", "尚未接管，本级有运行或允许工作的单元")
            end
        end
        self.used, C.LAST_ACTIVE_LEVEL = used, actual
        self.reason = blocked or (draining and "等待停机") or (not UI.systemRunning and "调度停止") or
            (next(actual) and "调度运行" or "自动待机")
        alerts.set("POWER", used > 0 and used >= self.budget * C.ALERT.POWER_HIGH_LOAD_RATIO and
            (used > self.budget and "计划功率超过预算，检查运行反馈" or "已分配功率达到预算的 80% 或以上"), used > self.budget and "critical" or "warn")
    end
    return self
end

return scheduler
