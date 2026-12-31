local cfg = require("config")
local C, K = cfg.CONFIG, cfg.CONST
local UI = require("ui_config")
local computer = require("computer")
local machine = require("machine")
local fluid = require("fluid")
local net = require("net")
local report = require("report")
local sync = require("sync")
local persistence = require("persistence")
local policies = C.SETTINGS
local controller = {}

local labels = {plant = "净水厂主机", energy = "能源仓", requester = "ME 维护器", me = "库存接口", modem = "网卡"}
local bounds = {percent = {1,100}, powerPercent = {1,100}, timeout = {10,3600}, retry = {0,10}, pause = {10,86400},
    goal = {1,1e15}, threshold = {1,100}, parallel = {0,K.MAX_SINGLE_PARALLEL}}
local function valid(k, v)
    local r = bounds[k]
    return r and type(v) == "number" and v % 1 == 0 and v >= r[1] and v <= r[2]
end

local function log(msg)
    local now = math.floor(computer.uptime())
    local line = string.format("[%02d:%02d:%02d] %s", math.floor(now / 3600), math.floor(now / 60) % 60, now % 60, msg)
    local lines = UI.logLines
    lines[#lines+1] = line
    if #lines > 50 then table.remove(lines, 1) end
end

function controller.new()
    local self = {}
    local alerts = require("alert").new()
    local scheduler = require("scheduler").new(alerts, log)
    local lastScan, lastPoll, lastSave, lastSend = -math.huge, -math.huge, 0, 0
    local seq, requesters, plant, me = 0, {}, false, false
    local devices, nextSave = {}, 0
    local function save()
        local ok, err = persistence.save()
        alerts.set("SAVE", not ok and ("保存失败：" .. tostring(err)), "error")
        if ok then scheduler.dirty, lastSave = false, computer.uptime() end
        nextSave = computer.uptime() + 10
        return ok
    end

    local function mergeTargets()
        local saved, err = machine.readRequesters()
        if saved then requesters = saved end
        local hasAuto = false
        C.CACHED_LEVELS = {}
        for i, p in ipairs(policies.levels) do
            local raw = requesters[i]
            local target = {enabled = false, threshold = 0, fluidId = K.FLUID_NAMES[i]}
            if p.source == "manual" then
                target.enabled, target.threshold = p.enabled, p.goal
            elseif raw then
                target.enabled, target.threshold = raw.enabled, raw.threshold
                target.fluidId = raw.fluidId or target.fluidId
            end
            if p.source == "auto" then hasAuto = true end
            C.CACHED_CONFIG[i] = target
            if target.enabled then C.CACHED_LEVELS[#C.CACHED_LEVELS+1] = i end
        end
        alerts.set("MAINTAINER", not saved and ("维护器读取失败：" .. tostring(err)), "error")
        return saved or not hasAuto
    end

    local function collectDevices()
        devices = {}
        for _, d in ipairs(machine.devices()) do
            local label = labels[d.kind] or ("T" .. d.level .. " " .. K.STAGES[d.level])
            devices[#devices+1] = {label = label, kind = d.kind, name = d.name, level = d.level, address = d.address,
                active = d.active, allowed = d.allowed, parallel = d.parallel, success = d.success, power = d.power,
                estimate = d.kind == "unit" and C.CALCULATED.SINGLE_MACHINE_POWER[d.level] or nil,
                progress = d.progress, duration = d.duration, reason = d.reason}
        end
        local function add(kind, addr, active)
            if addr then devices[#devices+1] = {kind = kind, label = labels[kind], address = addr, active = active, name = labels[kind]} end
        end
        add("me", fluid.address(), me)
        local card = net.getModem()
        if card then add("modem", card.address, C.SYNC.BROADCAST_ENABLED) end
    end

    function self.snapshot()
        return {time = computer.uptime(), running = UI.systemRunning, full = UI.fullPowerMode, locked = C.SYSTEM_EMERGENCY_STOPPED,
            plant = plant, me = me, wireless = C.SYNC.BROADCAST_ENABLED, modem = net.isReady(), readonly = false,
            power = C.TOTAL_POWER, budget = scheduler.budget, used = scheduler.used, percent = policies.percent,
            powerPercent = policies.powerPercent, timeout = policies.timeout, retry = policies.retry, pause = policies.pause,
            reason = scheduler.reason, levels = scheduler.levels, devices = devices, alerts = alerts.list, logs = UI.logLines,
            history = {recent = UI.historyData, hour = C.REPORT.HOUR_DATA, day = C.REPORT.DAY_DATA}}
    end

    local function send(now)
        if not C.SYNC.BROADCAST_ENABLED or not net.isReady() or now - lastSend < C.SYNC.BROADCAST_INTERVAL then return end
        seq, lastSend = seq + 1, now
        local s = self.snapshot()
        s.logs, s.history = nil, nil
        local data = sync.collectSnapshot({plantRunning = plant, scanResult = machine.getScanResult(), fluidCache = fluid.dumpCache(), water = s})
        local ok = net.broadcast(seq, sync.serialize(data))
        alerts.set("SYNC", not ok and "同步发送失败，请检查网卡", "warn")
    end

    function self.tick(now, force, rescan)
        if rescan or now - lastScan >= C.RESCAN_SECONDS then
            lastScan, force = now, true
            local ok, msg = machine.initializeMachinesAndPower()
            scheduler.rescan()
            fluid.initialize()
            net.initialize()
            if rescan then log(msg or "完成设备扫描") end
            local scan = machine.getScanResult()
            local missing = scan.host == 0 and "未找到净水厂主机" or C.TOTAL_POWER <= 0 and "未检测到可用能源仓" or
                scan.total == scan.host and "未找到净水单元" or not ok and (msg or "设备不完整")
            alerts.set("SCAN", missing, "error")
        end
        if force or now - lastPoll >= C.POLL_SECONDS then
            lastPoll = now
            machine.poll(now, force)
            local ready = mergeTargets()
            local stockOK, err = fluid.prefetch()
            me = stockOK == true
            plant = machine.isWaterPlantRunning() == true
            C.LAST_PLANT_STATUS = plant
            C.IS_PLANT_SHUTDOWN_FROM_RUNNING = not plant
            alerts.set("ME", not me and ("库存不可读：" .. tostring(err or "检查接口")), "error")
            alerts.set("HOST", UI.systemRunning and not plant and "净水主机未运行，已暂停调度", "error")
            alerts.set("MODEM", C.SYNC.BROADCAST_ENABLED and not net.isReady() and "广播已开启，等待网卡", "warn")
            local blocked = not plant and "主机未运行" or not me and "库存不可读" or not ready and "维护器异常" or
                C.TOTAL_POWER <= 0 and "缺少可用功率" or nil
            scheduler.tick(now, blocked)
            collectDevices()
            if me then
                report.sampleFluidHistory(#UI.historyData == 0)
                report.aggregateReportData()
            end
            if now >= nextSave and (scheduler.dirty or now - lastSave >= C.PERSIST_SAVE_INTERVAL) then save() end
        end
        scheduler.probe(now)
        local ok, err = pcall(send, now)
        if not ok then alerts.set("SYNC", "同步异常：" .. tostring(err), "warn") end
    end

    function self.boot()
        local loaded, msg = persistence.load()
        if not loaded then report.initTimeBase() end
        log(tostring(msg or "初始化存档"))
        lastSave = computer.uptime()
        self.tick(lastSave, true, true)
        log("净水总控 v" .. C.VERSION .. "  已就绪，请核对目标后启动")
    end

    local function configure(action, key, value)
        local row, changes, title
        if action == "wireless" then
            row, changes, title = C.SYNC, {BROADCAST_ENABLED = not C.SYNC.BROADCAST_ENABLED}, "无线广播"
        elseif action == "config" then
            if not valid(key, value) or type(policies[key]) ~= "number" then return false, "全局参数超出范围" end
            row, changes, title = policies, {[key] = value}, "全局参数"
        else
            row = policies.levels[key]
            if not row then return false, "目标不存在" end
            local t = scheduler.levels[key]
            title = "T" .. key .. " 设置"
            if action == "auto" then
                changes = {source = "auto", holding = false}
            elseif action == "enable" then
                if not t.enabled and t.goal <= 0 then return false, "请先填写目标量" end
                changes = {source = "manual", enabled = not t.enabled, goal = t.goal, holding = false}
            elseif action == "goal" and valid(action,value) then
                changes = {source = "manual", goal = value, enabled = t.enabled, holding = row.holding and t.goal == value}
            elseif action == "threshold" and (value == false or valid(action,value)) then
                changes = {custom = value}
            elseif action == "parallel" and valid(action,value) then
                changes = {limit = value}
            else return false, "请输入范围内的整数" end
        end
        local old = {}
        for k, v in pairs(changes) do
            old[k] = row[k]
            if k == "custom" and v == false then row[k] = nil else row[k] = v end
        end
        if not save() then
            for k in pairs(changes) do row[k] = old[k] end
            return false, "写盘失败，已撤销修改"
        end
        log(title .. "已保存")
        if action == "goal" and not row.enabled then return true, "已设置本地目标量，点击启用后参与调度" end
        return true, title .. "已保存"
    end

    function self.command(action, key, value)
        local now = computer.uptime()
        if action == "ackAll" or action == "ack" then
            if action == "ack" and not key then return false, "请选择告警" end
            alerts.ack(action == "ack" and key or nil)
            return true, "已确认告警"
        end
        if action == "scan" then self.tick(now, true, true); return true, "已重新扫描" end
        if action == "stop" or action == "estop" then
            scheduler.shutdownAll(now, action == "estop")
        elseif action == "start" then
            self.tick(now, true, true)
            if not plant then return false, "请先启动净水厂主机" end
            if machine.getScanResult().total <= machine.getScanResult().host then return false, "请先接入净水单元" end
            if not me or C.TOTAL_POWER <= 0 then return false, "请检查库存接口和能源仓" end
            if not UI.fullPowerMode and #C.CACHED_LEVELS == 0 then return false, "请先启用净水目标" end
            C.SYSTEM_EMERGENCY_STOPPED, UI.systemRunning = false, true
            alerts.set("EMERGENCY")
            log("已启动自动调度")
        elseif action == "mode" then
            UI.fullPowerMode = not UI.fullPowerMode
            log(UI.fullPowerMode and "已切换为全力模式，忽略目标量" or "已恢复库存模式")
        elseif action == "resume" then
            scheduler.resume(key)
            log("T" .. key .. " 已解除挂起")
        else
            local ok, msg = configure(action, key, value)
            if ok then self.tick(now, true) end
            return ok, msg
        end
        self.tick(now, true)
        return true, UI.logLines[#UI.logLines]
    end

    function self.shutdown()
        if UI.systemRunning or C.SYSTEM_EMERGENCY_STOPPED then scheduler.shutdownAll(computer.uptime(), false) end
        return save()
    end
    return self
end

return controller
