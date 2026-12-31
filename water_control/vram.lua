local Theme = require("theme")
local unpack = table.unpack or unpack
local Vram = {}
Vram.__index = Vram

local function call(gpu, name, ...)
    local fn = gpu and gpu[name]
    if not fn then return nil, "missing gpu." .. name end
    local ok, a, b = pcall(fn, ...)
    if not ok then return nil, tostring(a) end
    return a, b
end

local function selectBuffer(gpu, id)
    if id == 0 and not gpu.setActiveBuffer then return true end
    local old, err = call(gpu, "setActiveBuffer", id)
    if not old then return nil, err end
    if gpu.getActiveBuffer then
        local actual, why = call(gpu, "getActiveBuffer")
        if actual ~= id then return nil, why or "active buffer mismatch" end
    end
    return true
end

function Vram.new(gpu)
    return setmetatable({gpu = gpu, slots = {}, direct = {id = 0}, serial = 0,
        hits = 0, misses = 0, warmed = 0, faults = 0, retryAt = 0}, Vram)
end

function Vram:release()
    if self.gpu then
        call(self.gpu, "setActiveBuffer", 0)
        for _, slot in ipairs(self.slots) do call(self.gpu, "freeBuffer", slot.id) end
    end
    self.slots, self.direct = {}, {id = 0}
    self.visible, self.visibleKey, self.job, self.retryAt = nil, nil, nil, 0
end

function Vram:memory()
    local gpu = self.gpu
    self.total = tonumber((call(gpu, "totalMemory")))
    self.free = tonumber((call(gpu, "freeMemory")))
end

function Vram:allocate(dc, now)
    local gpu = self.gpu
    self.retryAt = now + 10
    self:memory()
    if not (gpu.allocateBuffer and gpu.bitblt and gpu.setActiveBuffer and gpu.freeBuffer) then
        self.warning = "VRAM API unavailable"
        return
    end
    local size = dc.w * dc.h
    local limit = self.free and math.min(3, #self.slots + math.floor(self.free / size)) or 1
    if limit == 0 then self.warning = "not enough video memory" end
    while #self.slots < limit do
        local id, err = call(gpu, "allocateBuffer", dc.w, dc.h)
        if type(id) ~= "number" or id <= 0 then self.warning = tostring(err or "allocation failed"); break end
        local ok, why = selectBuffer(gpu, id)
        if ok and gpu.getBufferSize then
            local w, h = call(gpu, "getBufferSize", id)
            if w ~= dc.w or h ~= dc.h then ok, why = false, "buffer size mismatch" end
        end
        if ok then
            if call(gpu, "getDepth") ~= dc.depth then call(gpu, "setDepth", dc.depth) end
            if dc.palette then
                for i, color in ipairs(Theme.PALETTE) do
                    local prev, reason = call(gpu, "setPaletteColor", i - 1, color)
                    if prev == nil and reason then ok, why = false, reason; break end
                end
            end
        end
        call(gpu, "setActiveBuffer", 0)
        if not ok then
            call(gpu, "freeBuffer", id)
            self.warning = tostring(why or "buffer initialization failed")
            break
        end
        self.slots[#self.slots + 1] = {id = id}
        self.warning = nil
    end
    self:memory()
end

local function findSlot(self, key, protect, idle)
    if #self.slots == 0 then return self.direct end
    local empty, oldest, other
    for _, slot in ipairs(self.slots) do
        if slot.key == key then return slot end
        if not slot.key and not empty then empty = slot end
        if slot.key ~= protect then
            if not other or (slot.used or 0) < (other.used or 0) then other = slot end
            if slot.key ~= "overview" and (not oldest or (slot.used or 0) < (oldest.used or 0)) then oldest = slot end
        end
    end
    if idle then return empty end
    return empty or oldest or other or self.slots[1]
end

-- 每行只存字符和颜色两个字符串，避免每个显存页再占用两张 8000 格 Lua 表。
local function spans(dc, y, old, rows)
    local chars, styles = dc.curCh[y], dc.curStyle[y]
    local text = table.concat(chars, "\0") .. "\0"
    local colors = string.char(unpack(styles, 1, dc.w))
    if old and old[1] == text and old[2] == colors then rows[y] = old; return end
    rows[y] = {text, colors}
    if not old then return {1, dc.w} end
    local out, start, pos = {}, nil, 1
    for x = 1, dc.w do
        local stop = old[1]:find("\0", pos, true)
        local dirty = styles[x] ~= old[2]:byte(x) or chars[x] ~= old[1]:sub(pos, stop - 1)
        local tail = chars[x] == "" or stop == pos
        if dirty and not start then start = tail and x - 1 or x end
        if start and not dirty and not tail then
            out[#out + 1] = start
            out[#out + 1] = x - 1
            start = nil
        end
        pos = stop + 1
    end
    if start then out[#out + 1] = start; out[#out + 1] = dc.w end
    return out
end

local function segment(plan, dc, y, x, right)
    local chars, styles = dc.curCh[y], dc.curStyle[y]
    while x <= right do
        local first, bg, fg = x, styles[x] % 16, nil
        repeat
            if chars[x] ~= " " then
                local color = math.floor(styles[x] / 16)
                if fg and color ~= fg then break end
                fg = color
            end
            x = x + 1
        until x > right or (dc.palette and styles[x] % 16 ~= bg) or not dc.palette
        if not dc.palette then x = right + 1; fg, bg = 0, 0 end
        local key = bg * 16 + (fg or Theme.C.TEXT)
        local group = plan.groups[key]
        if not group then
            group = {}
            plan.groups[key] = group
            plan.keys[#plan.keys + 1] = key
        end
        group[#group + 1] = first
        group[#group + 1] = y
        group[#group + 1] = table.concat(chars, "", first, x - 1)
    end
end

local function prepare(dc, slot, key)
    local plan = {key = key, slot = slot, rows = {}, groups = {}, keys = {}, rects = {}, group = 1, index = 1}
    for y = 1, dc.h do
        local sections = spans(dc, y, slot.rows and slot.rows[y], plan.rows)
        if sections then
            for i = 1, #sections, 2 do
                local left, right = sections[i], sections[i + 1]
                segment(plan, dc, y, left, right)
                local last = plan.rects[#plan.rects]
                if last and last.x == left and last.w == right - left + 1 and last.y + last.h == y then
                    last.h = last.h + 1
                else
                    plan.rects[#plan.rects + 1] = {x = left, y = y, w = right - left + 1, h = 1}
                end
            end
        end
    end
    table.sort(plan.keys)
    return plan
end

local function write(dc, plan, stats, budget)
    if #plan.keys == 0 then return true end
    local gpu, id = dc.gpu, plan.slot.id
    local ok, err = selectBuffer(gpu, id)
    if not ok then return nil, err or "buffer selection failed" end
    local fg, bg
    while plan.group <= #plan.keys do
        local key = plan.keys[plan.group]
        local group = plan.groups[key]
        local f = dc.palette and key % 16 or 0xFFFFFF
        local b = dc.palette and math.floor(key / 16) or 0
        if f ~= fg then
            local old, why = call(gpu, "setForeground", f, dc.palette)
            if old == nil and why then return nil, why end
            fg, stats.colors = f, stats.colors + 1
        end
        if b ~= bg then
            local old, why = call(gpu, "setBackground", b, dc.palette)
            if old == nil and why then return nil, why end
            bg, stats.colors = b, stats.colors + 1
        end
        while plan.index <= #group do
            local i = plan.index
            local written, why = call(gpu, "set", group[i], group[i + 1], group[i + 2])
            if not written then return nil, why or "gpu.set failed" end
            plan.index, stats.writes = i + 3, stats.writes + 1
            if budget and stats.writes >= budget then return false end
        end
        plan.group, plan.index = plan.group + 1, 1
    end
    return true
end

function Vram:failed(dc, slot, why)
    self.faults, self.lastError = self.faults + 1, tostring(why)
    slot.key, slot.rows = nil, nil
    dc.forceFull = true
    if self.lastError:find("no screen") or self.lastError:find("disconnected") then
        dc.hasScreen, dc.headless = false, true
    elseif slot.id > 0 and (self.lastError:find("buffer") or self.lastError:find("page")) then
        call(dc.gpu, "freeBuffer", slot.id)
        for i, s in ipairs(self.slots) do if s == slot then table.remove(self.slots, i); break end end
        self.retryAt = 0
    end
end

function Vram:present(dc, key, protect, now)
    local stats = {writes = 0, colors = 0, bitblts = 0, blitArea = 0, dirtyRects = 0, headless = dc.headless}
    dc.stats = stats
    if dc.headless then return end
    if now >= self.retryAt and #self.slots < 3 then self:allocate(dc, now) end
    local slot = findSlot(self, key, protect)
    if self.job and self.job.slot == slot then self.job = nil end
    local changed = self.visibleKey ~= key or self.visible ~= slot or dc.forceFull
    stats.switch, stats.hit, stats.buffer = changed, slot.id > 0 and slot.key == key, slot.id
    dc.buf = slot.id > 0 and slot.id or nil
    local plan = prepare(dc, slot, key)
    local ok, why = write(dc, plan, stats)
    if slot.id > 0 and #plan.keys > 0 then call(dc.gpu, "setActiveBuffer", 0) end
    stats.dirtyRects = #plan.rects
    if ok and slot.id > 0 then
        local rects = plan.rects
        if changed then
            rects = {{x = 1, y = 1, w = dc.w, h = dc.h}}
        elseif #rects > 6 then
            local bands = {}
            for _, r in ipairs(rects) do
                local last = bands[#bands]
                local bottom = r.y + r.h
                if last and r.y <= last.y + last.h + 2 then
                    last.h = bottom - last.y
                else
                    bands[#bands + 1] = {x = 1, y = r.y, w = dc.w, h = r.h}
                end
            end
            if #bands <= 3 then
                rects = bands
            else
                local first, last = bands[1].y, bands[#bands]
                rects = {{x = 1, y = first, w = dc.w, h = last.y + last.h - first}}
            end
        end
        for _, r in ipairs(rects) do
            ok, why = call(dc.gpu, "bitblt", 0, r.x, r.y, r.w, r.h, slot.id, r.x, r.y)
            if not ok then break end
            stats.bitblts = stats.bitblts + 1
            stats.blitArea = stats.blitArea + r.w * r.h
        end
    end
    if not ok then
        self:failed(dc, slot, why or "bitblt failed")
        stats.error = self.lastError
        return
    end
    if changed then
        if stats.hit then self.hits = self.hits + 1 else self.misses = self.misses + 1 end
    end
    self.serial = self.serial + 1
    slot.key, slot.rows, slot.used = key, plan.rows, self.serial
    self.visible, self.visibleKey, dc.forceFull = slot, key, false
end

function Vram:pending(key)
    if self.job or #self.slots < 2 then return false end
    local slot = findSlot(self, key, nil, true)
    return slot and not slot.key
end

function Vram:stage(dc, key)
    local slot = findSlot(self, key, nil, true)
    if slot and not slot.key then self.job = prepare(dc, slot, key) end
end

function Vram:advance(dc)
    local plan = self.job
    if not plan then return end
    local ok, why = write(dc, plan, {writes = 0, colors = 0}, 32)
    call(dc.gpu, "setActiveBuffer", 0)
    if ok == false then return end
    self.job = nil
    if not ok then self:failed(dc, plan.slot, why); return end
    plan.slot.key, plan.slot.rows, plan.slot.used = plan.key, plan.rows, 0
    self.warmed = self.warmed + 1
end

return Vram
