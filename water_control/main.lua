local opts = ...
if type(opts) ~= "table" then opts = {} end
local dir = opts.dir or debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/main%.lua$") or "."
local original, loaded = package.path, {}
local modules = {"config", "utils", "ui_config", "report", "persistence", "machine", "fluid", "net", "sync",
    "alert", "scheduler", "controller", "water_pages", "water_analysis", "dashboard", "render", "vram", "layout", "theme", "widgets"}
for _, name in ipairs(modules) do
    loaded[name], package.loaded[name] = package.loaded[name], nil
end
package.path = dir .. "/?.lua;" .. original

local computer, event, component = require("computer"), require("event"), require("component")
local app, backend, gpu
local function receiver()
    local net, sync = require("net"), require("sync")
    local cfg = require("config")
    local port = cfg.CONFIG.SYNC.PORT
    local current, last, source
    local self = {}
    function self.boot() net.initialize() end
    function self.command() return false, "只读监控端" end
    function self.message(ev)
        if ev[4] ~= port then return false end
        local now = computer.uptime()
        if last and now-last<15 and source~=ev[3] then return false end
        local packet = net.feedMessage(ev[6],ev[7],ev[8],ev[9],ev[10],ev[11],ev[3])
        if not packet then return false end
        local data = sync.unserialize(packet)
        if not data or type(data.water) ~= "table" or type(data.water.levels) ~= "table" or #data.water.levels ~= 8 then return false end
        if type(data.REPORT) ~= "table" or type(data.water.devices) ~= "table" or type(data.water.alerts) ~= "table" then return false end
        current, last, source = data.water, now, ev[3]
        current.readonly, current.logs, current.stale = true, data.logLines or {}, false
        current.history = {recent=data.historyData or {}, hour=data.REPORT.HOUR_DATA, day=data.REPORT.DAY_DATA}
        return true
    end
    function self.snapshot()
        if current then
            current.stale = computer.uptime() - last >= 15
            return current
        end
        local empty = {time=0, readonly=true, reason="等待同步", levels={}, alerts={}, devices={}, history={recent={},hour={},day={}},
            logs={net.isReady() and ("等待 v2.0 主控广播 / 端口 " .. port) or "请接入网卡并开启主控广播"},
            power=0, budget=0, used=0, percent=90, powerPercent=100, timeout=300, retry=3, pause=300}
        for i,name in ipairs(cfg.CONST.STAGES) do
            empty.levels[i]={level=i, name=name, goal=0, target=0, min=0, source="auto", restart=90, status="等待", reason="等待同步",
                count=0, active=0, allowed=0, parallel=0, power=0, limit=0, remaining=0, severity="idle"}
        end
        empty.waiting = true
        return empty
    end
    function self.tick(_,_,rescan)
        if rescan then net.initialize() end
        net.gcReassembly()
    end
    function self.shutdown() return true end
    return self
end

local function run()
    gpu = component.gpu
    if not gpu.getScreen() and component.isAvailable("screen") then gpu.bind(component.screen.address) end
    backend = opts.readonly and receiver() or require("controller").new()
    backend.boot()
    app = require("dashboard").new(gpu,backend.command)
    local lastDraw, dirty, lastIdle = -math.huge, true, 0
    while true do
        local now = computer.uptime()
        if dirty or now-lastDraw >= 1 then
            local ok, err = pcall(app.render,backend.snapshot())
            if not ok then
                app.lastError = tostring(err)
                app.dc:safeScreen(app.lastError)
            end
            lastDraw, dirty = now, false
        elseif now-lastIdle>=0.1 and not app.lastError then
            lastIdle = now
            local ok,err = pcall(app.idle)
            if not ok then app.lastError=tostring(err) end
        end
        local ev = {event.pull(app.dc.cache.job and 0.1 or 0.4)}
        local name, typ = ev[1], ev[3]
        if name == "interrupted" then return end
        local rescan = (name == "component_added" or name == "component_removed") and
            (typ == "gt_machine" or typ == "modem" or typ == "level_maintainer" or typ == "fluid_interface" or typ == "me_dual_interface" or typ == "me_interface")
        if name == "modem_message" and opts.readonly then
            dirty = backend.message(ev)
        elseif name == "touch" or name == "key_down" or name == "clipboard" then
            dirty = app.input(name,ev[2],ev[3],ev[4])
        end
        backend.tick(computer.uptime(),false,rescan)
        dirty = dirty or rescan
    end
end

local ok,why = xpcall(run, debug.traceback)
local closed, saved = true, true
if backend then closed, saved = pcall(backend.shutdown) end
if app then app.dc:shutdown() end
package.path = original
for _, name in ipairs(modules) do package.loaded[name] = loaded[name] end
if gpu then
    pcall(function()
        gpu.setBackground(0x000000)
        gpu.setForeground(0xffffff)
        local w,h=gpu.getResolution()
        gpu.fill(1,1,w,h," ")
        gpu.set(1,1,opts.readonly and "净水监控端已退出" or "净水总控已退出")
    end)
end
if not ok then error(why,0) end
if not closed or not saved then error("退出时保存或停机异常，请检查设备及存档",0) end
