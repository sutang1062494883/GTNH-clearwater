local unpack = table.unpack or unpack
-- theme.lua
-- 16 色深色调色板、状态三重编码（颜色 + 符号 + 文字）、文本宽度/数字格式化工具。
-- 前端自包含：不 require config / backend / component。

local Theme = {}

-- 调色板槽位（OC 调色板编号 0..15）
Theme.C = {
    BG = 0,        -- 深背景
    PANEL = 1,     -- 面板/边框底色
    DIM = 2,       -- 弱化文字/边框
    TEXT = 3,      -- 主文字
    CYAN = 4,      -- 主强调色
    GREEN = 5,     -- 正常/在线
    YELLOW = 6,    -- 警告/降级
    RED = 7,       -- 错误/离线
    PURPLE = 8,    -- 物品/辅助强调
    BTN = 9,       -- 按钮底
    DANGER = 10,   -- 危险按钮/严重告警底
    OK_BG = 11,    -- 成功底
    WARN_BG = 12,  -- 警告底
    SEL = 13,      -- 选中底
    BRIGHT = 14,   -- 高亮标题
    WHITE = 14,
    ROW = 11,
    LINE = 15,
}

-- PALETTE[i] 对应调色板编号 i-1
Theme.PALETTE = {
    0x080F18, 0x101E2D, 0x94ACC1, 0xD4E4EF,
    0x4DE0D1, 0x86E6A7, 0xFFCA72, 0xFF858C,
    0xB9ACFF, 0x203549, 0xA82E42, 0x162838,
    0x492F22, 0x143F49, 0xF3FBFF, 0x3E5B72,
}

-- unicode 库获取（OC 全局或 require；兜底为内建 UTF-8 宽度估算）
local uni = nil
do
    local ok, m = pcall(require, "unicode")
    if ok and type(m) == "table" then uni = m end
    if not uni and type(_G.unicode) == "table" then uni = _G.unicode end
end

-- 内建兜底：不依赖 utf8 库的码点步进
local function nextCp(s, i)
    local b = string.byte(s, i)
    if not b then return nil, i end
    if b < 0x80 then return b, i + 1 end
    if b >= 0xC0 and b < 0xE0 then
        local b2 = string.byte(s, i + 1) or 0x80
        return (b - 0xC0) * 64 + (b2 - 0x80), i + 2
    elseif b >= 0xE0 and b < 0xF0 then
        local b2 = string.byte(s, i + 1) or 0x80
        local b3 = string.byte(s, i + 2) or 0x80
        return (b - 0xE0) * 4096 + (b2 - 0x80) * 64 + (b3 - 0x80), i + 3
    elseif b >= 0xF0 then
        local b2 = string.byte(s, i + 1) or 0x80
        local b3 = string.byte(s, i + 2) or 0x80
        local b4 = string.byte(s, i + 3) or 0x80
        return (b - 0xF0) * 262144 + (b2 - 0x80) * 4096 + (b3 - 0x80) * 64 + (b4 - 0x80), i + 4
    end
    return b, i + 1
end

local function fallbackWidth(cp)
    if cp >= 0x1100 and (cp <= 0x115F or cp == 0x2329 or cp == 0x232A
        or (cp >= 0x2E80 and cp <= 0xA4CF and cp ~= 0x303F)
        or (cp >= 0xAC00 and cp <= 0xD7A3)
        or (cp >= 0xF900 and cp <= 0xFAFF)
        or (cp >= 0xFE30 and cp <= 0xFE6F)
        or (cp >= 0xFF00 and cp <= 0xFF60)
        or (cp >= 0xFFE0 and cp <= 0xFFE6)) then
        return 2
    end
    return 1
end

function Theme.wlen(s)
    s = tostring(s or "")
    if s == "" then return 0 end
    if uni and type(uni.wlen) == "function" then
        local ok, n = pcall(uni.wlen, s)
        if ok and type(n) == "number" then return n end
    end
    local n, i = 0, 1
    while i <= #s do
        local cp, ni = nextCp(s, i)
        n = n + fallbackWidth(cp or 0)
        i = ni
    end
    return n
end

function Theme.ulen(s)
    s = tostring(s or "")
    if uni and type(uni.len) == "function" then
        local ok, n = pcall(uni.len, s)
        if ok and type(n) == "number" then return n end
    end
    local n, i = 0, 1
    while i <= #s do
        local _, ni = nextCp(s, i)
        n = n + 1
        i = ni
    end
    return n
end

function Theme.usub(s, i, j)
    s = tostring(s or "")
    if uni and type(uni.sub) == "function" then
        local ok, r = pcall(uni.sub, s, i, j)
        if ok and type(r) == "string" then return r end
    end
    local chars, pos = {}, 1
    local idx = 0
    while pos <= #s do
        local _, npos = nextCp(s, pos)
        idx = idx + 1
        chars[idx] = string.sub(s, pos, npos - 1)
        pos = npos
    end
    local n = #chars
    local a = i or 1
    local b = j or -1
    if a < 0 then a = n + a + 1 end
    if b < 0 then b = n + b + 1 end
    if a < 1 then a = 1 end
    if b > n then b = n end
    if a > b then return "" end
    return table.concat(chars, "", a, b)
end

-- 按显示宽度截断并补省略号（返回严格不超过 w 列的字符串）
function Theme.fit(s, w)
    s = tostring(s or "")
    w = math.floor(tonumber(w) or 0)
    if w <= 0 then return "" end
    if Theme.wlen(s) <= w then return s end
    if w == 1 then return "~" end
    local out, used = {}, 0
    local i = 1
    while i <= #s do
        local cp, ni = nextCp(s, i)
        local cw = fallbackWidth(cp or 0)
        if used + cw > w - 1 then break end
        out[#out + 1] = string.sub(s, i, ni - 1)
        used = used + cw
        i = ni
    end
    return table.concat(out) .. "~"
end

-- 填充至固定显示宽度（左对齐）
function Theme.pad(s, w)
    s = Theme.fit(s, w)
    local pad = w - Theme.wlen(s)
    if pad > 0 then return s .. string.rep(" ", pad) end
    return s
end

-- 短数字：1.25K / 2.50M 等；非数字安全回退
function Theme.shortNum(n)
    n = tonumber(n)
    if not n then return "-" end
    local a = math.abs(n)
    local function trim(v)
        return (string.format("%.1f", v):gsub("%.0$", ""))
    end
    if a >= 1e12 then return string.format("%.2fT", n / 1e12) end
    if a >= 1e9 then return string.format("%.2fG", n / 1e9) end
    if a >= 1e6 then return string.format("%.2fM", n / 1e6) end
    if a >= 1e4 then return trim(n / 1e3) .. "K" end
    if n == math.floor(n) then return tostring(n) end
    return (string.format("%.2f", n):gsub("0$", ""):gsub("%.0$", ""))
end

function Theme.comma(n)
    n = tonumber(n)
    if not n then return "-" end
    local neg = n < 0
    local s = tostring(math.floor(math.abs(n)))
    local rev = string.reverse(s)
    local out = string.gsub(rev, "(%d%d%d)", "%1,")
    out = string.reverse(out):gsub("^,", "")
    return (neg and "-" or "") .. out
end

-- 解析数量输入（支持 k/m/g/t 后缀与 .5 形式小数），返回 number 或 nil, err
function Theme.parseAmount(text)
    text = tostring(text or ""):gsub("%s+", "")
    if text == "" then return nil, "数量不能为空" end
    local body, suffix = text:match("^(%d*%.?%d+)([kKmMgGtT]?)$")
    if not body then return nil, "无效数量格式（示例 250k / 2.5m / 1000）" end
    local num = tonumber(body)
    if not num or num < 0 or num ~= num or num > 1e15 then return nil, "数量超出范围" end
    local mult = 1
    local s = suffix:lower()
    if s == "k" then mult = 1e3
    elseif s == "m" then mult = 1e6
    elseif s == "g" then mult = 1e9
    elseif s == "t" then mult = 1e12 end
    num = num * mult
    return num, nil
end

-- 状态三重编码：颜色 + 方括号符号 + 中文文字（1 位屏/色盲均可辨）
local STATE_CODES = {
    online = { tag = "[+]", text = "在线", fg = Theme.C.GREEN },
    degraded = { tag = "[!]", text = "降级", fg = Theme.C.YELLOW },
    offline = { tag = "[x]", text = "离线", fg = Theme.C.RED },
}
function Theme.stateCode(state)
    local s = STATE_CODES[state]
    if s then return s.tag, s.text, s.fg end
    return "[?]", tostring(state or "未知"), Theme.C.DIM
end

local SEV_CODES = {
    info = { tag = "[i]", text = "提示", fg = Theme.C.CYAN, bg = Theme.C.PANEL },
    warn = { tag = "[!]", text = "警告", fg = Theme.C.YELLOW, bg = Theme.C.WARN_BG },
    error = { tag = "[X]", text = "错误", fg = Theme.C.RED, bg = Theme.C.PANEL },
    critical = { tag = "[!!]", text = "严重", fg = Theme.C.WHITE, bg = Theme.C.DANGER },
}
function Theme.sevCode(sev)
    local s = SEV_CODES[sev]
    if s then return s.tag, s.text, s.fg, s.bg end
    return "[i]", tostring(sev or "提示"), Theme.C.CYAN, Theme.C.PANEL
end

function Theme.runCode(running)
    if running then return "[*]", "运行中", Theme.C.GREEN end
    return "[ ]", "已停止", Theme.C.YELLOW
end

function Theme.progressPercent(ratio)
    if ratio >= 0.995 and ratio < 1 then return string.format("%.1f%%", math.min(99.9, ratio * 100)) end
    return string.format("%.0f%%", ratio * 100)
end

-- 秒数格式化为 mm:ss 或 hh:mm:ss（uptime 相对秒，不依赖 os 时钟）
function Theme.fmtTime(sec)
    sec = math.max(0, math.floor(tonumber(sec) or 0))
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = sec % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%02d:%02d", m, s)
end

return Theme
