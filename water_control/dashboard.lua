local computer = require("computer")
local Theme = require("theme")
local W = require("widgets")
local Layout = require("layout")
local Render = require("render")
local pages = require("water_pages")
local analysis = require("water_analysis")
local C, rect = Theme.C, W.rect
local Dashboard = {}
local fields = {percent = "默认重启百分比 1~100", powerPercent = "功率预算百分比 1~100",
    timeout = "启动等待 10~3600 秒", retry = "自动重试 0~10 次", pause = "挂起时间 10~86400 秒"}
local function state()
    return {tab = "overview", pages = {}, level = 1, device = 1, dim = "recent", detail = false,
        logView = false, unread = false, settings = false, hits = {}}
end

local function chrome(dc, ctx)
    local s, st, L = ctx.snap, ctx.state, ctx.L
    local y = L.full and 2 or 1
    dc:fill(1,1,L.W,L.title.h," ",C.TEXT,C.PANEL)
    dc:fill(1,1,1,L.title.h,"▌",C.CYAN,C.PANEL)
    W.text(dc,3,y,23,L.tiny and "净水总控" or "净水总控   v5.0",C.BRIGHT,C.PANEL)
    local text = s.readonly and (s.waiting and "等待广播" or s.stale and "连接中断" or "只读镜像") or s.locked and "急停锁定" or s.running and "调度运行" or "调度停止"
    local fg = (s.locked or s.stale) and C.RED or s.running and C.GREEN or C.YELLOW
    W.text(dc,L.estop.x-13,y,11,text,fg,C.PANEL,"right")
    if not L.tiny then
        W.text(dc,21,y,13,s.full and "全力模式" or "库存模式",s.full and C.YELLOW or C.CYAN,C.PANEL)
        if L.full then
            W.text(dc,40,y,16,s.plant and "主机在线" or "主机未运行",s.plant and C.GREEN or C.YELLOW,C.PANEL)
            W.text(dc,58,y,16,s.me and "ME 已连接" or "ME 异常",s.me and C.GREEN or C.RED,C.PANEL)
            W.text(dc,L.estop.x-27,y,12,Theme.fmtTime(s.time),C.DIM,C.PANEL,"right")
        end
    end
    if s.readonly then
        W.text(dc,L.estop.x,y,L.estop.w,s.waiting and "等待" or s.stale and "离线" or "同步",s.stale and C.RED or C.CYAN,C.PANEL,"center")
    else ctx.button(L.estop,L.tiny and "急停 E" or "紧急停机 E","estop",nil,{danger=true}) end
    local unread, top = 0, nil
    local rank = {info=1,warn=2,error=3,critical=4}
    for _,a in ipairs(s.alerts) do
        if not a.acked then
            unread = unread + 1
            if a.active and (not top or rank[a.sev] > rank[top.sev]) then top = a end
        end
    end
    for i, t in ipairs(L.tabs) do
        local badge = t.id == "alerts" and unread > 0 and (" " .. unread) or ""
        ctx.button(t, i .. " " .. t.name .. badge, "tab", t.id, {selected = st.tab==t.id, bg=C.BG, fg=badge~="" and C.YELLOW or C.DIM})
        if L.full and st.tab == t.id then dc:fill(t.x,t.y+t.h-1,t.w,1,"▄",C.CYAN,C.SEL) end
    end
    local r = L.footer
    local bg = top and (top.sev == "warn" and C.WARN_BG or C.DANGER) or C.PANEL
    local line = top and top.msg or s.logs[#s.logs] or "等待数据"
    if s.stale then line, bg = "无线同步中断，当前显示上次收到的快照", C.DANGER end
    dc:fill(1,r.y,r.w,r.h," ",C.TEXT,bg)
    local offset = L.full and 16 or 2
    if L.full then
        W.text(dc,4,r.y+1,12,top and "活动告警" or "运行记录",top and C.WHITE or C.CYAN,bg)
        ctx.button(rect(r.w-16,r.y,16,r.h),"P  性能诊断","diag",nil,{bg=bg,fg=C.DIM})
    end
    W.text(dc,offset,r.y+(L.full and 1 or 0),L.full and r.w-35 or r.w-2,line,C.BRIGHT,bg)
    ctx.addHit(rect(1,r.y,r.w-(L.full and 17 or 0),r.h),"footer",not top)
end

local function modal(dc, ctx, m)
    local function box(w,h) return W.modalBox(dc,ctx,w,h,m.title,m) end
    if m.type == "confirm" then W.confirmBody(dc,ctx,box(64,10),m)
    elseif m.type == "number" then W.numpadBody(dc,ctx,box(46,20),m)
    elseif m.type == "threshold" then
        local r = box(62,15)
        local x,y,w = r.x+2,r.y+2,r.w-4
        local t = ctx.snap.levels[m.key]
        W.text(dc,x,y,w,"当前  " .. t.restart .. "%   " .. (t.custom and "本级独立" or "跟随全局"), C.CYAN)
        W.text(dc,x,y+2,w,"库存低于上游保底量时优先补充",C.DIM)
        local step = math.floor(w/4)
        for i,v in ipairs({80,90,95,100}) do
            ctx.button(rect(x+(i-1)*step,y+4,step-1,3),v.."%","pct",v,{selected=t.custom==v})
        end
        ctx.button(rect(x,y+8,step*2-1,3),"跟随全局 "..ctx.snap.percent.."%","pct",false,{selected=not t.custom})
        ctx.button(rect(x+step*2,y+8,w-2*step,3),"自定义","pct","edit",{primary=true})
    else
        local r = box(72,15)
        local x,y,w = r.x+2,r.y+1,r.w-4
        for i,line in ipairs(m.lines) do W.text(dc,x,y+i-1,w,line,i%2==1 and C.DIM or C.BRIGHT) end
        ctx.button(rect(x,r.y+r.h-3,w,2),"关闭  Enter","modal.close",nil,{primary=true})
    end
end

function Dashboard.new(gpu, command)
    local dc, st = Render.new(gpu), state()
    local self = {dc=dc, state=st}
    assert(dc:init())
    local function compose(s, view)
        local L = Layout.compute(dc.w,dc.h)
        local hits = {}
        local ctx = {snap=s,state=view,L=L,W=dc.w,H=dc.h}
        function ctx.addHit(r,action,data,opts)
            if action then hits[#hits+1] = {x=r.x,y=r.y,w=r.w,h=r.h,action=action,data=data,label=opts and opts.label} end
        end
        function ctx.button(r,label,action,data,opts)
            W.button(dc,r,label,opts)
            if not (opts and opts.disabled) then ctx.addHit(r,action,data,{label=label}) end
        end
        dc:beginFrame()
        chrome(dc,ctx)
        dc:setClip(1,L.content.y,dc.w,L.content.y+L.content.h-1)
        local render = pages[view.tab] or analysis[view.tab]
        render(dc,ctx)
        dc:clearClip()
        if view.dialog then
            hits = {}
            dc:dim()
            modal(dc,ctx,view.dialog)
        end
        if view.toast and computer.uptime() < view.toast.untilTime then W.toast(dc,L,view.toast) end
        return hits
    end
    function self.render(s)
        self.snap = s
        dc.now = computer.uptime()
        dc:probe()
        st.hits = {}
        if dc.headless then return end
        local hits = compose(s,st)
        local ok, stats = dc:present(st.dialog and "modal" or st.tab,st.tab)
        if ok then st.hits = hits else self.lastError = stats.error end
    end
    function self.idle()
        if dc.headless or st.dialog or not self.snap then return end
        if dc.cache.job then dc.cache:advance(dc); return end
        for _,id in ipairs({"overview","targets","charts"}) do
            if id ~= st.tab and dc.cache:pending(id) then
                local view = state()
                view.tab = id
                compose(self.snap,view)
                dc.cache:stage(dc,id)
                return
            end
        end
    end
    local function tab(id)
        st.tab, st.detail, st.settings, st.logView = id, false, false, false
    end
    local function toast(text,sev)
        st.toast = {text=text,sev=sev,untilTime=computer.uptime()+4}
    end
    local function submit(action,key,value)
        if self.snap.readonly then return end
        local ok, msg = command(action,key,value)
        if ok then st.dialog = nil elseif st.dialog and st.dialog.type=="number" then st.dialog.err=msg end
        toast(msg or (ok and "操作成功" or "操作失败"),ok and "ok" or "error")
    end
    local function confirm(action,title,line,danger,key)
        st.dialog = {type="confirm",title=title,lines={line,"请确认操作"},action=action,key=key,accept=title,danger=danger}
    end
    local function number(action,key,title,current)
        st.dialog = {type="number",title=title,text="",hint=tostring(current),action=action,key=key}
    end
    local function edit(text)
        local m=st.dialog
        if not m or m.type~="number" then return end
        if text=="back" then m.text=m.text:sub(1,-2)
        elseif text=="clear" then m.text=""
        else
            text=text:upper():gsub("[, ]","")
            if text:match("^[%d%.KMGT]+$") and #m.text+#text<=19 then m.text=m.text..text end
        end
        m.err=nil
    end
    local function action(a,k)
        local s,m = self.snap,st.dialog
        local t = s.levels[st.level]
        if a=="modal.close" or a=="confirm.cancel" or a=="numpad.cancel" then st.dialog=nil
        elseif a=="confirm.ok" then submit(m.action,m.key)
        elseif a=="numpad.key" then edit(k)
        elseif a=="numpad.ok" then
            local n,why=Theme.parseAmount(m.text)
            if not n then m.err=why else submit(m.action,m.key,n) end
        elseif a=="pct" then
            if k=="edit" then number("threshold",m.key,"本级重启百分比 1~100",t.restart)
            else submit("threshold",m.key,k) end
        elseif a=="tab" then tab(k)
        elseif a=="footer" then tab("alerts");st.logView=k
        elseif a=="back" then st.detail=false
        elseif a=="settings" then st.settings,st.detail=k,false
        elseif a=="target" or a=="chart" or a=="select" then
            if a~="select" then tab(a=="chart" and "charts" or "targets") end
            st.level,st.detail=k,true
        elseif a=="dim" then st.dim=k
        elseif a=="device" then st.device,st.detail=k,true
        elseif a=="alert" then st.alertId,st.detail=k,true
        elseif a=="unread" then st.unread,st.detail,st.alertId=not st.unread,false,nil;st.pages.alerts=1
        elseif a=="logs" then st.logView,st.detail=not st.logView,false
        elseif a=="page.next" or a=="page.prev" then
            local name=type(k)=="table" and k.key or k
            st.pages[name]=math.max(1,(st.pages[name] or 1)+(a=="page.next" and 1 or -1))
        elseif a=="address" then
            local d=s.devices[k]
            local function read(fn) local ok,v=pcall(fn); return ok and v or "未知" end
            st.dialog={type="info",title="组件地址 / "..d.label,lines={d.name or d.label,d.address,"本机 OC",read(computer.address),"当前屏幕",read(gpu.getScreen),"OpenOS 命令行","components"}}
        elseif a=="diag" then
            local cache=dc.cache
            st.dialog={type="info",title="显示诊断",lines={"分辨率与色深",dc.w.." x "..dc.h.."   "..dc.depth.." bit", "显存缓存 / 预绘次数",#cache.slots.." 页   /   "..cache.warmed.." 次", "命中 / 未命中", cache.hits.." / "..cache.misses,"上帧写入 / 上屏",(dc.stats.writes or 0).." / "..(dc.stats.bitblts or 0),"最近异常",self.lastError or cache.lastError or cache.warning or "无"}}
        elseif s.readonly then return
        elseif a=="start" then
            if s.running then confirm("stop","停止调度","关闭所有净水单元的工作许可。",true)
            else confirm("start","启动调度",s.full and "全力模式将忽略库存目标，优先高级水。" or "接管所有净水单元，按库存与保底量调度。",s.full) end
        elseif a=="estop" then confirm(a,"紧急停机","锁定调度并关闭所有净水单元。",true)
        elseif a=="mode" then confirm(a,s.full and "库存模式" or "全力模式",s.full and "按目标量与保底量补货。" or "忽略目标量和停用设置，高级水优先。",not s.full)
        elseif a=="goal" then number(a,k,"T"..k.." 本地目标量 L / K M G",s.levels[k].goal)
        elseif a=="parallel" then number(a,k,"T"..k.." 填实际并行上限 / 仅预算",s.levels[k].limit)
        elseif a=="config" then number(a,k,fields[k],s[k])
        elseif a=="threshold" then st.dialog={type="threshold",key=k,title="T"..k.." 重启线"}
        elseif a=="auto" then confirm(a,"跟随维护器","本级目标改用 ME 维护器实时设置。",false,k)
        elseif a=="enable" and s.levels[k].enabled then confirm(a,"停用目标","停用本地需求，仍会为下游补充保底量。",true,k)
        elseif a=="ackAll" then confirm(a,"全部确认","标记告警已读，保留故障记录。",false)
        elseif a=="ack" then submit(a,k); if st.unread then st.detail=false end
        elseif a~="modal.block" then submit(a,k) end
    end
    function self.input(ev,addr,x,y)
        if not self.snap then return false end
        local m=st.dialog
        if ev=="touch" then
            if addr and dc.screenAddr and addr~=dc.screenAddr then return false end
            for i=#st.hits,1,-1 do
                local h=st.hits[i]
                if x>=h.x and x<h.x+h.w and y>=h.y and y<h.y+h.h then action(h.action,h.data);return true end
            end
        elseif ev=="clipboard" and m and m.type=="number" and type(x)=="string" then edit(x);return true
        elseif ev=="key_down" then
            local ch=type(x)=="number" and x>0 and x<128 and string.char(x):lower() or ""
            if y==1 or x==27 then
                if m then st.dialog=nil elseif st.detail then st.detail=false elseif st.settings then st.settings=false else tab("overview") end
            elseif m then
                if y==28 or x==13 then
                    if m.type=="number" then action("numpad.ok") elseif m.type=="confirm" then action("confirm.ok")
                    elseif m.type=="threshold" then action("pct","edit") else st.dialog=nil end
                elseif m.type=="number" then edit((y==14 or x==8) and "back" or ch) end
            elseif ch:match("^[1-5]$") then tab(Layout.TABS[tonumber(ch)].id)
            elseif ch=="s" then action("start") elseif ch=="e" then action("estop")
            elseif ch=="p" or y==61 then action("diag") elseif ch=="r" then action("scan")
            elseif y==200 or y==208 then st.level=(st.level-1+(y==200 and -1 or 1))%8+1
            else return false end
            return true
        end
        return false
    end
    return self
end
return Dashboard
