-- Short, non-interactive cues on the far side of the original table.
-- Compare committed actions and drink counts, never hover/peek targets.
local M={}
local duel=require("duel")
function M.observe(s,v)
    if not v then s.last=nil;return end
    local r=v.report
    if not r then return end
    local last=s.last
    s.last={cards=r.cards[1]+r.cards[2],turn=v.turn,picks=v.picks or 0,winner=v.winner}
    if v.glasses and not v.settlement then
        local active,amp=0,0
        for _,cup in ipairs(v.glasses) do
            if cup.on_board and not cup.hidden then
                active=active+1
                amp=amp+(cup.multiplier or 1)
            end
        end
        s.last.active=active;s.last.amp=amp
    end
    if not last then return end
    if v.winner~=nil then return end
    local moves=v.moves or {}
    local move=moves[#moves]
    if s.last.cards>last.cards and move and move.card>0 and move.actor~=s.seat then
        return duel.describe(move,s),move.actor,move.card
    end
    if last.turn==v.turn and s.last.picks>last.picks then
        local actor=v.last_picker
        if actor~=nil and actor~=s.seat then
            local who=s.seat==2 and (s.players[actor+1]+1).."号" or "对方"
            return who.." · 已选杯",actor
        end
    end
    if last.turn==v.turn and not v.normal_pick and v.phase and v.phase:find("SelectTrickCard")
       and last.active and s.last.active then
        if s.last.active<last.active then return "酒杯碎裂",1 end
        if s.last.active==last.active and s.last.amp~=last.amp then return "酒杯倍率变化",1 end
    end
    if v.settlement and v.settlement.drinking and s.cheerTurn~=v.turn then
        s.cheerTurn=v.turn
        return "饮酒结算",0
    end
end
function M.update(hud,session,v)
    local label,actor,card=M.observe(session,v)
    if not v or v.winner~=nil or hud.opened then
        hud.cue=nil;hud.cueText:SetVisibility(1);hud.cueIcon:SetVisibility(1)
    elseif label then
        hud.cueText:SetText(FText(label))
        hud.cueText:SetVisibility(3)
        hud.cueIcon:SetVisibility(1)
        if card then
            local name=string.format("DA_SkillItemV2_%04d",card)
            local item,found,loaded=LoadAsset("/Game/Bacchus/Gameplay/MainGame/SkillItem/"..name.."."..name)
            if found and loaded and item:IsValid() and item.Icon:IsValid() then
                hud.cueIcon:SetBrushFromTexture(item.Icon,false)
                hud.cueIcon:SetVisibility(3)
            end
        end
        hud.cue={at=os.clock(),direction=actor==0 and -1 or 1,card=card}
        M.tick(hud)
    end
end
function M.tick(h)
    local cue=h.cue
    if not cue then return end
    local t=(os.clock()-cue.at)/1.5
    if t>=1 then
        h.cue=nil;h.cueText:SetVisibility(1);h.cueIcon:SetVisibility(1);return
    end
    local fly=math.max(0,1-4*t)^2
    local fade=math.min(1,(1-t)*4)
    local x=cue.direction*(265+(cue.card and -220 or 110)*fly)
    local y=-145*fly+14*t+18*math.sin(math.pi*math.min(1,4*t))
    h.cueText:SetRenderTranslation({X=x,Y=y})
    h.cueText:SetRenderOpacity(fade)
    if cue.card then
        local scale=1-.5*fly+.08*math.sin(math.pi*t)
        h.cueIcon:SetRenderScale({X=scale*(.1+.9*math.abs(math.cos(fly*math.pi))),Y=scale})
        h.cueIcon:SetRenderTransformAngle(cue.direction*(6+20*fly))
        h.cueIcon:SetRenderTranslation({X=x,Y=y})
        h.cueIcon:SetRenderOpacity(fade)
    end
end
return M
