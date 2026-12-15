-- Original Player-only skip effects belong to the human who cast the card.
local M={skipped={false,false}}
-- The host's native turn cleanup only ages cards in the live hand. Record
-- guest instances before settlement so replacement cards keep their full life.
function M.beforeDrinks(session,turn,items)
    if session.expiryTurn==turn then return end
    session.expiryTurn=turn
    session.timedCards={}
    for _,item in ipairs(items) do
        if item.bAutoRemove and item.AutoRemoveRemainTurn>0 then
            session.timedCards[item:GetAddress()]=item.AutoRemoveRemainTurn
        end
    end
end
function M.beforeDraw(session,guest,items)
    local timed=session.timedCards
    if not timed then return end
    session.timedCards=nil
    for _,item in ipairs(items) do
        local previous=timed[item:GetAddress()]
        if previous and item.bAutoRemove then
            local left=math.min(previous-1,item.AutoRemoveRemainTurn)
            if left<=0 then guest:RemoveCurrentSkillItem(item)
            else item.AutoRemoveRemainTurn=left end
        end
    end
end
-- Card 9 attaches to vanilla Player. After a seat swap the guest drinks as
-- Bartender, where the native after-cheer transfer does not run. Reconcile
-- actual positive deltas once, including doubles, before the bust decision.
function M.prepareKiss(s,turn,moves,statuses,counts,progress)
    s.kiss=nil
    for _,move in ipairs(moves or {}) do
        if move.turn==turn and move.card==9 then
            local seat=move.actor+1
            s.kiss=s.kiss or {before={statuses[1].AlcoholCurrent,statuses[2].AlcoholCurrent},
                seen={counts[1]==0,counts[2]==0},ranks={}}
            s.kiss.ranks[seat]=progress[seat]:GetSkillRank(9)
        end
    end
end
function M.beforeDrink(s,seat,status)
    local k=s.kiss
    if not k or k.resolved or not k.ranks[seat] or k.seen[seat] then return end
    -- The engine branches on bust inside Drink, before the other drinker
    -- resolves. Defer that check only for this call, without a HUD update.
    k.limit=status.AlcoholMax
    status.AlcoholMax=math.max(k.limit,10000)
end
function M.afterDrink(s,seat,statuses)
    local k=s.kiss
    if not k or k.resolved then return end
    if k.limit then statuses[seat].AlcoholMax=k.limit;k.limit=nil end
    k.seen[seat]=true
    if not k.seen[1] or not k.seen[2] then return end
    k.resolved=true
    local shift=0
    for i=1,2 do
        if k.ranks[i]~=nil then
            local gain=math.max(0,statuses[i].AlcoholCurrent-k.before[i])
            shift=shift+(i==1 and -gain or gain)
        end
    end
    if shift~=0 then
        local a,b=statuses[1].AlcoholCurrent+shift,statuses[2].AlcoholCurrent-shift
        statuses[1]:SetCurrentAlcohol(a,false)
        statuses[2]:SetCurrentAlcohol(b,false)
        -- Drink latches bBusted before returning. SetCurrentAlcohol alone
        -- does not clear that latch, even after dropping below the cap.
        for _,status in ipairs(statuses) do
            if status.AlcoholCurrent<status.AlcoholMax then status.bBusted=false
            elseif not status.bFamDefeatSealedOnCheer then status.bBusted=true end
        end
    end
    return shift
end
function M.finishDraw(s,seat,progress)
    local rank=s.kiss and s.kiss.ranks[seat]
    if rank==nil then return end
    local items={}
    if rank>0 then
        local asset=LoadAsset("/Game/Bacchus/Gameplay/MainGame/SkillItem/DA_SkillItemV2_0001.DA_SkillItemV2_0001")
        for i=1,math.min(rank,3) do items[i]=progress:MakeSkillItemInstance(asset,nil) end
    end
    progress.CurrentSkillItems=items
    s.kiss.ranks[seat]=nil
end
function M.reset()M.skipped={false,false};M.breakOwner=nil end
function M.noteBreak(seat)M.breakOwner=seat end
function M.finishBreak(tagged,clearNativePlayerSkip)
    if tagged and M.breakOwner then
        M.skipped[M.breakOwner]=true
        if M.breakOwner==2 then clearNativePlayerSkip() end
    end
    M.breakOwner=nil
end
return M
