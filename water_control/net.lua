-- net.lua
-- 无线网卡封装：广播发送（自动分片）/ 监听接收（自动重组）

local component = require("component")
local computer = require("computer")
local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG

local net = {}

local modem = nil

function net.initialize()
    modem = nil
    local ok, card = pcall(function()
        for addr in component.list("modem", true) do
            local dev = component.proxy(addr)
            if dev then return dev end
        end
    end)
    if not ok or not card then return false, "[网络] 未检测到网卡" end
    local opened, result = pcall(card.open, CONFIG.SYNC.PORT)
    if not opened or result == false then
        local read, active = pcall(card.isOpen, CONFIG.SYNC.PORT)
        if not read or not active then return false, "[网络] 无法打开同步端口" end
    end
    modem = card
    pcall(function()
        if modem.isWireless() then modem.setStrength(modem.maxStrength and modem.maxStrength() or 400) end
    end)
    return true, "[网络] 无线网卡就绪，频道 " .. tostring(CONFIG.SYNC.PORT)
end

function net.getModem() return modem end
function net.isReady() return modem ~= nil end

function net.broadcast(seq, payload)
    if not modem then return false end
    local magic = CONFIG.SYNC.PROTOCOL_MAGIC
    local ver = CONFIG.SYNC.VERSION
    local fragSize = CONFIG.SYNC.FRAG_PAYLOAD
    local chunks, first = {}, 1
    repeat
        local last = math.min(#payload, first + fragSize - 1)
        while last > first and last < #payload and payload:byte(last + 1) >= 128 and payload:byte(last + 1) < 192 do
            last = last - 1
        end
        chunks[#chunks + 1] = payload:sub(first, last)
        first = last + 1
    until first > #payload
    local total = #chunks
    if total > 128 then return false end
    for idx, chunk in ipairs(chunks) do
        local ok, sent = pcall(modem.broadcast, CONFIG.SYNC.PORT, magic, seq, idx, total, ver, chunk)
        if not ok or sent == false then return false end
    end
    return true
end

local reassembly = {}

function net.feedMessage(magic, seq, idx, total, ver, chunk, sender)
    if magic ~= CONFIG.SYNC.PROTOCOL_MAGIC then return nil end
    if ver ~= CONFIG.SYNC.VERSION then return nil end
    seq = tonumber(seq); idx = tonumber(idx); total = tonumber(total)
    if not (seq and idx and total) or idx % 1 ~= 0 or total % 1 ~= 0 or idx < 1 or idx > total
        or total > 128 or type(chunk) ~= "string" or #chunk > CONFIG.SYNC.FRAG_PAYLOAD then return nil end
    seq = tostring(sender or "") .. ":" .. tostring(seq)

    local now = computer.uptime()
    local bucket = reassembly[seq]
    if not bucket or bucket.total ~= total then
        bucket = { total = total, got = {}, lastTime = now }
        reassembly[seq] = bucket
    end
    bucket.got[idx] = chunk
    bucket.lastTime = now

    if bucket.got[total] then
        local complete = true
        for i = 1, total do
            if not bucket.got[i] then complete = false; break end
        end
        if complete then
            local parts = {}
            for i = 1, total do parts[i] = bucket.got[i] end
            reassembly[seq] = nil
            return table.concat(parts)
        end
    end
    return nil
end

function net.gcReassembly()
    local now = computer.uptime()
    local timeout = CONFIG.SYNC.FRAG_TIMEOUT
    for seq, bucket in pairs(reassembly) do
        if now - bucket.lastTime > timeout then
            reassembly[seq] = nil
        end
    end
end

return net