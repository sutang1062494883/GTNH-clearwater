-- fluid.lua
-- machine 复用这里的 OC 只读调用和枚举，代理方法已经绑定组件地址。
local component = require("component")
local cfgModule = require("config")
local CONFIG, CONST = cfgModule.CONFIG, cfgModule.CONST

local oc = {}
local fluid = { oc = oc }

local function invoke(proxy, method, ...)
    local fn = proxy[method]
    if fn == nil then return nil, "缺少方法 " .. method end
    return fn(...)
end

function oc.call(proxy, method, ...)
    local ok, value, reason, first = pcall(invoke, proxy, method, ...)
    if not ok then return nil, tostring(value) end
    return value, reason, first
end

local function iterate(source, visit, state, first)
    local mt = getmetatable(source)
    if type(source) == "table" and not (type(mt) == "table" and mt.__call) then
        for k, v in pairs(source) do visit(k, v) end
    else
        local key = first
        while true do
            local value
            key, value = source(state, key)
            if key == nil then
                if value then error(tostring(value), 0) end
                break
            end
            visit(key, value)
        end
    end
end

function oc.each(source, visit, state, first)
    return pcall(iterate, source, visit, state, first)
end

function oc.addresses(kind)
    local source, state, first = oc.call(component, "list", kind, true)
    if not source then return nil, state or "无法枚举 " .. kind end
    local result, seen = {}, {}
    local ok, reason = oc.each(source, function(k, v)
        if k == "n" and type(v) == "number" then return end
        local address = k
        if type(k) == "number" or type(k) == "table" then
            local item = type(k) == "table" and k or v
            address = item
            if type(item) == "table" then address = item.address or item[1] end
        elseif type(v) == "string" and v ~= kind then
            return
        end
        if type(address) == "string" and address ~= "" and not seen[address] then
            seen[address] = true
            result[#result + 1] = address
        end
    end, state, first)
    if not ok then return nil, tostring(reason) end
    table.sort(result)
    return result
end

local interface, address, bulk
local cache, failure = {}, "尚未读取流体库存"
local connected = false

local function normalize(name)
    if type(name) ~= "string" or name == "" then return nil end
    local clean = name:lower():gsub("^.-:", "")
    return (clean:gsub("^grade([1-8])%s*[_-]?%s*purifiedwater$", "grade%1purifiedwater"))
end

local function amount(value)
    if type(value) == "table" then value = value.size or value.amount end
    local n = tonumber(value)
    if n and n >= 0 and n < math.huge then return n end
end

local function hasMethod(proxy, method)
    local fn = proxy[method]
    if type(fn) ~= "table" then return type(fn) == "function" end
    local mt = getmetatable(fn)
    return mt ~= nil and (type(mt) ~= "table" or mt.__call ~= nil)
end

local function checkNetwork(proxy)
    for _, method in ipairs({"isConnected", "getNetworkState", "getNetworkStatus"}) do
        if hasMethod(proxy, method) then
            local status, reason = oc.call(proxy, method)
            if type(status) == "table" then status = status.connected end
            if status == false then return false, "ME 网络未连接" end
            if status == nil then return false, tostring(reason or "无法获取 ME 网络状态") end
            break
        end
    end
    return true
end

local function inspect(proxy)
    local batch = hasMethod(proxy, "getFluidsInNetwork")
    if not batch and not hasMethod(proxy, "getFluidInNetwork") then return nil end
    return batch, checkNetwork(proxy)
end

function fluid.initialize()
    interface, address, bulk, connected = nil, nil, nil, false
    cache, failure = {}, "尚未读取流体库存"
    local best, lastError = 0, nil
    for _, kind in ipairs({"fluid_interface", "me_dual_interface", "me_interface"}) do
        local list, err = oc.addresses(kind)
        lastError = err or lastError
        for _, addr in ipairs(list or {}) do
            local proxy, reason = oc.call(component, "proxy", addr)
            if proxy then
                local ok, batch, online, why = pcall(inspect, proxy)
                if ok and batch ~= nil then
                    local score = (online and 3 or 1) + (batch and 1 or 0)
                    if score > best then
                        best, interface, address, bulk, connected = score, proxy, addr, batch, online
                        failure = why or "尚未读取流体库存"
                    end
                elseif not ok then lastError = tostring(batch) end
            else lastError = reason or lastError end
        end
    end
    if connected then return true, "[系统] 成功连接流体接口 " .. address end
    if not interface then failure = lastError or "未找到可读取流体的 ME 接口" end
    return false, "[警告] " .. tostring(failure)
end

function fluid.getProxy() return interface end
function fluid.address() return address end
function fluid.isConnected() return connected end

function fluid.putCache(name, value)
    local clean = normalize(name)
    if clean then cache[clean] = amount(value) end
end

local function readBatch(snapshot)
    local data, state, first = oc.call(interface, "getFluidsInNetwork")
    if not data then return false, state or "流体批量查询无返回值" end
    return oc.each(data, function(key, item)
        if item == nil then item = key end
        if key == "n" and type(item) == "number" then return end
        local name = type(item) == "table" and item.name or nil
        local clean = normalize(name or key)
        if not clean or clean == "" then error("流体记录缺少名称", 0) end
        local n = amount(item)
        if n == nil then error("无效的流体数量: " .. clean, 0) end
        if snapshot[clean] ~= nil then snapshot[clean] = n end
    end, state, first)
end

local function readOne(name)
    local raw = name:find(":", 1, true) and name or "gregtech:" .. name
    local detail, reason = oc.call(interface, "getFluidInNetwork", raw)
    if detail == nil and not reason then
        detail, reason = oc.call(interface, "getFluidInNetwork", (raw:gsub("^.-:", "")))
    end
    if detail == nil and not reason then return 0 end  -- OC 单查未命中返回裸 nil
    if type(detail) ~= "table" then return nil, reason or "流体单查返回异常" end
    if detail.name and normalize(detail.name) ~= normalize(name) then return nil, "流体单查名称不符" end
    local value = amount(detail)
    if value == nil then return nil, "无效的流体数量: " .. name end
    return value
end

local function readSnapshot(levels)
    if not interface then return nil, failure or "未连接流体接口" end
    local online, reason = checkNetwork(interface)
    if not online then return nil, reason end
    local snapshot = {}
    for _, level in ipairs(levels) do
        local cfg = CONFIG.CACHED_CONFIG and CONFIG.CACHED_CONFIG[level]
        local name = cfg and cfg.fluidId or CONST.FLUID_NAMES[level]
        local clean = normalize(name)
        if not clean then return nil, "无效的流体名" end
        if bulk then
            snapshot[clean] = 0
        else
            local value, err = readOne(name)
            if value == nil then return nil, err end
            snapshot[clean] = value
        end
    end
    if bulk then
        local ok, err = readBatch(snapshot)
        if not ok then return nil, err end
    end
    return snapshot
end

function fluid.prefetch(levels)
    local ok, snapshot, err = pcall(readSnapshot, levels or {1, 2, 3, 4, 5, 6, 7, 8})
    if not ok or not snapshot then
        cache, connected = {}, false
        failure = tostring(err or snapshot or "读取流体库存失败")
        return false, failure
    end
    if not levels then cache = {} end
    for name, value in pairs(snapshot) do cache[name] = value end
    connected, failure = true, nil
    return true
end

-- 保留旧帧接口；快照仅由 prefetch 整批更新。
function fluid.beginFrame() end
function fluid.endFrame() end

function fluid.getAmount(name)
    local clean = normalize(name)
    if not clean then return nil, "无效的流体名" end
    if cache[clean] == nil then return nil, failure or "未采集此流体" end
    return cache[clean]
end

function fluid.dumpCache()
    local copy = {}
    for name, value in pairs(cache) do copy[name] = value end
    return copy
end

return fluid
