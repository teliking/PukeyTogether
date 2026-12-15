-- Private bonus choices resolve before the public bottle offer. Only the
-- active guest receives their options; target slots never enter public logs.
local M={}
M.names={"偷梁换柱","强制干杯","暗中下药","酒量交换","反制","偷窃","封口令","瞒天过海","洗牌","最后一搏"}
M.help={"交换两杯内容","指定对方首杯","指定杯暗加 3 点","互换当前醉酒度","抵消对方本轮秘牌","偷一张手牌","对方跳过首次出牌","下次查验显示假酒","打乱各杯内容","酒效翻倍，存活减 5"}
M.events={"停电 · 禁止查验","酒精过敏 · 度数翻倍","幸运之夜 · 一杯变水","强制交换 · 互换手牌",
    "禁酒令 · 禁用主动牌","一饮而尽 · 双方双杯","命运轮盘 · 重抽先手","最后的晚宴 · 每轮降上限"}
local weights={5,3,5,1,4,3,3,3,4,2}
local function offer(c,random)
    local pool,result={},{}
    for i,weight in ipairs(weights) do
        if c.ban_mask&(1<<(9+i))==0 then
            for _=1,weight do pool[#pool+1]=i end
        end
    end
    while #result<2 and #pool>0 do
        local card=pool[random(#pool)]
        result[#result+1]=card
        for j=#pool,1,-1 do if pool[j]==card then table.remove(pool,j) end end
    end
    return result
end
function M.new(config,turn,first,random)
    random=random or math.random
    local r={turn=turn,actor=first,first=first,serial=1,choices={},deals={},events={},log={},force={},poison={},last={},blocked={},trick={}}
    if config.event_interval>0 and turn%config.event_interval==0 then
        local ids={1,2,3,4,5,6,7,8}
        for _=1,(config.double_events==1 and random(3)==1) and 2 or 1 do
            local id=table.remove(ids,random(#ids))
            r.events[id]=true
            if id==5 then break end
        end
        if r.events[5] then r.events[1]=nil end
        if r.events[7] then r.first=random(2)-1 end
    end
    if config.bonus==1 and not r.events[5] then
        r.deals={offer(config,random),offer(config,random)}
    end
    if not r.deals[1] or #r.deals[1]==0 then r.done=true end
    return r
end
function M.prompt(r,viewer)
    if not r or r.done then return end
    local e={kind="bonus",actor=r.actor,id="bonus-"..r.turn.."-"..r.serial}
    if viewer==r.actor then
        e.labels={"跳过秘牌"}
        if r.pending then
            local pairs=r.pending==1 and {"左杯与中杯","中杯与右杯","左杯与右杯"} or {"左杯","中杯","右杯"}
            for _,label in ipairs(pairs) do e.labels[#e.labels+1]=M.names[r.pending].." · "..label end
        else
            for _,card in ipairs(r.deals[viewer+1]) do e.labels[#e.labels+1]=M.names[card].." · "..M.help[card] end
        end
    end
    return e
end
function M.choose(r,a)
    local e=M.prompt(r,r.actor)
    assert(e and a.event_id==e.id and type(a.choice)=="number" and a.choice%1==0 and a.choice>=0 and a.choice<#e.labels,"秘牌选择已变化")
    r.serial=r.serial+1
    local actor=r.actor+1
    local card=a.choice>0 and (r.pending or r.deals[actor][a.choice]) or 0
    if card>=1 and card<=3 and not r.pending then r.pending=card;return end
    r.choices[actor]={card=card,slot=r.pending and a.choice or nil}
    r.pending=nil
    if not r.choices[3-actor] then r.actor=1-r.actor;return end
    r.done=true
    for i,c in ipairs(r.choices) do
        local other=r.choices[3-i]
        c.cancelled=other.card==5 and c.card>0
        if c.card>0 then r.log[#r.log+1]=(i==1 and "甲 · " or "乙 · ")..M.names[c.card]..(c.cancelled and "（被反制）" or "") end
    end
end
function M.title(r)
    if not r then return "" end
    local labels={}
    for i,label in ipairs(M.events) do if r.events[i] then labels[#labels+1]=label end end
    if r.shrink and not r.events[8] then labels[#labels+1]="晚宴 · 上限递减" end
    if #r.log>0 then labels[#labels+1]=table.concat(r.log,"  ") end
    return table.concat(labels,"  /  ")
end
-- Predict a slot in the next shuffle. Slot 2 is the middle of the actual
-- table, even if a native rule produces more than three glasses.
function M.slot(cups,n)
    if n==1 then return cups[1] elseif n==2 then return cups[math.ceil(#cups/2)] else return cups[#cups] end
end
function M.allowed(s,seat,id)
    local r=s.party
    return not r or not (r.events[5] or r.events[1] and id==1 or r.blocked[seat])
end
function M.menu(session,v,send)
    local room=require("room")
    local event=v and v.special_event
    if not event or event.kind~="bonus" or event.actor~=session.seat or v.winner~=nil then
        if session.bonusMenu and session.bonusMenu==room.focus() then room.close() end
        session.bonusMenu=nil;session.bonusKey=nil
        return
    end
    if session.seat==0 then event=M.prompt(require("contexts").session.party,0) end
    if session.paused or require("pvp_hud").opened or not event or not event.labels then return end
    if session.bonusKey==event.id and (session.bonusMenu==room.focus() or os.clock()<(session.bonusSent or 0)) then return end
    if room.focus() and session.bonusMenu~=room.focus() then return end
    local entries={}
    for i,label in ipairs(event.labels) do
        entries[i]={label,function()
            if require("runtime").session~=session then return end
            session.bonusSent=os.clock()+.9
            send({type="action",action={kind="event",event_id=event.id,choice=i-1,turn=v.sequence,
                room_id=session.roomId,id=event.id.."-"..i.."-"..tostring(os.clock())}})
        end}
    end
    room.options(nil,entries)
    session.bonusMenu=room.focus();session.bonusKey=event.id
end
return M
