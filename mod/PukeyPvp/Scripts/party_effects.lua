-- Effects run only on the authority. Every modified drink is a private
-- instance so changes cannot carry over to another table or single player.
local party=require("party")
local contexts=require("contexts")
local M={}
local function valid(o) return o and o:IsValid() end
local function ordered(g)
    local cups={}
    for _,cup in ipairs(contexts.array(g.GlassPlacementHandler.GlassesOnBoard)) do
        if valid(cup) and not cup.bHidden and not valid(cup.SelectedBy) then cups[#cups+1]=cup end
    end
    table.sort(cups,function(a,b) return a:K2_GetActorLocation().X<b:K2_GetActorLocation().X end)
    return cups
end
local function hands(a,b)
    local first,second=contexts.array(a.CurrentSkillItems),contexts.array(b.CurrentSkillItems)
    a.CurrentSkillItems=second;b.CurrentSkillItems=first
end
local function steal(a,b)
    local first,second=contexts.array(a.CurrentSkillItems),contexts.array(b.CurrentSkillItems)
    if #second==0 or #first>=a.BaseHandLimit then return false end
    first[#first+1]=table.remove(second,math.random(#second))
    a.CurrentSkillItems=first;b.CurrentSkillItems=second
    return true
end
local function change(g,cup,delta,factor)
    local d=g:MakeDuplicatedDrinkDataAsset(cup.DrinkData)
    d.Alcohol=d.Alcohol*factor+delta
    d.DefaultAlcohol=d.Alcohol;d.FinalAlcohol=d.Alcohol
    cup.DrinkData=d
end
function M.prepare(g,s,load)
    local r=s.party
    if not r or r.prepared or not r.done then return end
    local p={s.original,s.seats[2]}
    local a,b=g.Player.DrinkerStatus,g.Bartender.DrinkerStatus
    if r.events[4] then hands(p[1],p[2]) end
    if r.events[8] then s.shrink=true end
    if s.shrink then
        r.shrink=true
        for _,st in ipairs({a,b}) do
            st:SetAlcoholMax(math.max(st.AlcoholCurrent+1,st.AlcoholMax-2))
        end
    end
    for _,i in ipairs({r.actor+1,2-r.actor}) do
        local c=r.choices[i]
        if c and not c.cancelled then
            if c.card==2 then r.force[3-i]=c.slot
            elseif c.card==3 then r.poison[#r.poison+1]=c.slot
            elseif c.card==4 then
                if b.AlcoholCurrent<a.AlcoholMax and a.AlcoholCurrent<b.AlcoholMax then
                    local old=a.AlcoholCurrent
                    a:SetCurrentAlcohol(b.AlcoholCurrent,false);b:SetCurrentAlcohol(old,false)
                else r.log[#r.log+1]="交换会超限，失效" end
            elseif c.card==6 then
                if not steal(p[i],p[3-i]) then r.log[#r.log+1]="无可偷取手牌或手牌已满" end
            elseif c.card==7 then r.blocked[3-i]=true
            elseif c.card==8 then r.trick[3-i]=true
            elseif c.card==10 then r.last[i]=true end
        end
    end
    if r.events[3] then r.water=load("drink",30) end
    if next(r.trick) then r.decoy={load("drink",10),load("drink",20)} end
    r.prepared=true
end
local function swap(a,b)
    local d=a.DrinkData
    a.DrinkData=b.DrinkData;b.DrinkData=d
end
function M.shuffle(g,s,turns)
    local r=s.party
    if not r or r.turn~=g.CurrentTurn or r.shuffled then return end
    r.shuffled=true
    local cups=ordered(g)
    if #cups==0 then return end
    if r.events[6] then
        if #cups==3 then
            g:AddGlassToBoard(g:MakeDuplicatedDrinkDataAsset(cups[math.random(3)].DrinkData),g.Player)
            cups=ordered(g)
        end
        if #cups>=4 then
            turns.hostDouble=true;turns.remoteDouble=true
        else
            r.events[6]=nil;r.log[#r.log+1]="杯数不足，正常选杯"
        end
    end
    if r.events[3] and valid(r.water) then
        cups[math.random(#cups)].DrinkData=g:MakeDuplicatedDrinkDataAsset(r.water)
    end
    if r.events[2] then for _,cup in ipairs(cups) do change(g,cup,0,2) end end
    for _,cup in ipairs(cups) do cup["Update Text"](cup) end
end
function M.lockPositions(g,s)
    local r=s.party
    if not r or not r.shuffled or r.locked then return end
    -- Resolve against the final, visible order once, before either player
    -- can inspect a drink or remove a glass with a skill.
    local cups=ordered(g)
    if #cups==0 then return end
    r.locked=true
    local changed=false
    for _,c in ipairs(r.choices) do
        if not c.cancelled and c.card==1 then
            changed=true
            local pair=({{1,2},{2,3},{1,3}})[c.slot]
            swap(party.slot(cups,pair[1]),party.slot(cups,pair[2]))
        elseif not c.cancelled and c.card==9 then
            changed=true
            for i=#cups,2,-1 do swap(cups[i],cups[math.random(i)]) end
        end
    end
    if changed then
        for _,cup in ipairs(cups) do cup["Update Text"](cup) end
    end
    r.spiked={}
    for _,n in ipairs(r.poison) do
        local cup=party.slot(cups,n)
        if cup then
            local id=cup:GetAddress()
            r.spiked[id]=(r.spiked[id] or 0)+3
        end
    end
    for seat,n in pairs(r.force) do
        local cup=party.slot(cups,n)
        if cup then r.force[seat]=cup:GetAddress() end
    end
end
function M.limitPicks(g,s,seat,counts)
    local r=s.party
    if not r or not r.locked or not seat then return end
    local target=r.force[seat]
    if not target or counts[seat]>0 then return end
    local cups=ordered(g)
    local found=false
    for _,cup in ipairs(cups) do if cup:GetAddress()==target then found=true end end
    if not found then return end
    for _,cup in ipairs(cups) do
        if cup:GetAddress()~=target then cup.bSelectableByScript=false end
    end
    return true
end
function M.settle(g,s,cups,owners)
    local r=s.party
    if not r or r.settled then return end
    r.settled=true
    for _,cup in ipairs(cups or {}) do
        if valid(cup) then
            local id=cup:GetAddress()
            local extra=r.spiked and r.spiked[id] or 0
            local seat=owners[id]
            if seat and (extra>0 or r.last[seat]) then change(g,cup,extra,r.last[seat] and 2 or 1) end
        end
    end
end
function M.recover(s,status,seat)
    local r=s.party
    if r and r.last[seat] and r.settled then
        r.last[seat]=nil
        if status.AlcoholCurrent<status.AlcoholMax and not status.bBusted then
            status:SetCurrentAlcohol(math.max(0,status.AlcoholCurrent-5),false)
        end
    end
end
-- Substitute presentation only, keeping the actual drink for abilities and settlement.
function M.decoy(s,cup,seat,peek)
    local r=s.party
    if not r or not r.decoy or r.settled then return end
    local id=cup:GetAddress()
    if peek and r.trick[seat] then
        r.trick[seat]=nil
        r.disguise=r.disguise or {}
        r.disguise[seat]=id
    end
    if r.disguise and r.disguise[seat]==id then
        return r.decoy[cup.DrinkData.DrinkID==10 and 2 or 1]
    end
end
return M
