-- Only the table authority consumes time. Key budgets by actual decisions,
-- not animation snapshots or board revisions (a peek can change both).
local M={}
local function decision(v)
    if v.winner~=nil or v.actor<0 then return end
    local e=v.special_event
    if e then
        if e.kind=="coin_result" then return end
        return "event",e.id,20
    end
    if v.normal_pick or v.selecting then
        local count=0
        for _,c in ipairs(v.glasses) do
            if c.on_board and c.selectable and not c.hidden and c.selected_by<0 then count=count+1 end
        end
        if count>0 then return "glass",v.sequence.."/"..(v.picks or 0),20 end
    elseif not v.skill_busy and not v.skill_visual then
        if v.discard then return "discard",v.sequence,30 end
        if v.phase:find("SelectTrickCard") or v.phase:find("ChoiseSkillItem") then
            local uses=v.card_uses or {0,0}
            return "end_phase",uses[1]+uses[2],30
        end
    end
end
local function auto(v,kind,handSize,random)
    if kind=="glass" then
        local indices={}
        for i,c in ipairs(v.glasses) do
            if c.on_board and c.selectable and not c.hidden and c.selected_by<0 then indices[#indices+1]=i end
        end
        local index=indices[random(#indices)]
        return {kind=kind,glass=index-1,cup_id=v.glasses[index].cup_id,board_revision=v.board_revision}
    elseif kind=="event" then
        local e=v.special_event
        -- Leave paid rerolls alone. Stop the coin on the current native frame.
        local choice=0
        if e.kind=="pair" then
            local left=e.money and e.cost or 0
            local right=e.money_right and e.cost_right or 0
            choice=right<=left and 1 or 0
        end
        return {kind=kind,event_id=e.id,choice=choice}
    elseif kind=="discard" then
        if #v.discard_selected>=v.discard_required then return {kind="end_phase"} end
        local chosen={}
        for _,i in ipairs(v.discard_selected) do chosen[i]=true end
        for i=0,handSize-1 do if not chosen[i] then return {kind="discard",card=i} end end
    else return {kind=kind} end
end
function M.pause(t)
    t.last=nil
end
function M.step(t,v,now,handSize,random)
    if t.turn~=v.turn then t.turn=v.turn;t.budgets={};t.last=nil end
    local kind,id,duration=decision(v)
    if not kind then M.pause(t);return end
    if kind=="glass" then duration=t.pick_time or duration
    elseif kind~="event" then duration=t.card_time or duration end
    if duration==0 then M.pause(t);return end
    local key=table.concat({kind,v.actor,id},":")
    local left=t.budgets[key] or duration
    if t.last and t.key==key then left=math.max(0,left-(now-t.last)) end
    t.last=now;t.key=key;t.budgets[key]=left
    v.seconds=math.ceil(left)
    if left>0 or (t.retry or 0)>now then return end
    t.retry=now+0.85
    return auto(v,kind,handSize,random or math.random)
end
return M
