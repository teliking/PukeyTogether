-- Routes original abilities through two native progress contexts. The game's
-- own card abilities, draw effects, glasses and drink settlement remain in use.
local M={enabled=false,active=1,waitingGlass=nil,firstPlayer=0,picked={false,false},pickCounts={0,0},pickOwners={}}
local contexts=require("contexts")
local bytecode=require("bytecode")
local duel=require("duel")
local log
local aiPath="/Game/Bacchus/Gameplay/Character/Fam/Ability/GA_Fam_SelectGlass.GA_Fam_SelectGlass_C"
local completePath="/Script/Bacchus.BCS_GlassPlacementHandler:IsSelectedByPlayerAndBartender"
local stateRoot="/Game/Bacchus/Gameplay/MainGame/State/"
local statusFields={"bBusted","bFamDefeatSealedOnCheer","AlcoholCurrent","AlcoholPrevious","AlcoholMax",
    "AlcoholCurrentPercent","DrinkHistory","Level","LevelUpThreshold","LevelUpThresholdOffset","TotalTP",
    "TotalAlcoholConsumed","AlcoholState","LastDrinkAlcoholPower","DrinkResultEffects","DrawCardEffects"}
local function copyStatus(target,source,silent)
    for _,name in ipairs(statusFields) do target:SetPropertyValue(name,source:GetPropertyValue(name)) end
    if silent then return end
    local actor=target:GetOwner()
    if actor and actor:IsValid() then
        target.OnUpdatedAlcoholMax:Broadcast(actor)
        target.OnUpdatedAlcohol:Broadcast(actor)
    end
end
local function game()
    return StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(
        FindFirstOf("PlayerController"),StaticFindObject("/Script/Bacchus.BCS_MainGameSubsystem"))
end
local function abilityClass(name)
    local path=stateRoot..name.."."..name.."_C"
    local _,found,loaded=LoadAsset(path);assert(found and loaded,"Original state unavailable: "..name)
    return StaticFindObject(path)
end
function M.restoreMasks()
    for _,entry in pairs(M.masks or {}) do
        if entry.component:IsValid() then entry.component:SetVisibility(entry.visible,false) end
    end
    M.masks={}
end
function M.maskHostGlass(glass)
    if not M.enabled or M.active~=2 or not glass:IsValid() or not glass.bIsKnownToPlayer or glass.bIsKnownToBartender then return end
    M.masks=M.masks or {}
    for _,name in ipairs({"SM_DrinkPlane0","SM_DrinkPlane1","WideNumberTensPlane","LabelWidget"}) do
        local component=glass[name]
        if component and component:IsValid() then
            local address=component:GetAddress()
            if not M.masks[address] then M.masks[address]={component=component,visible=component:IsVisible()} end
            component:SetVisibility(false,false)
        end
    end
end
function M.refreshMasks(g)
    if not M.enabled or M.active~=2 then return end
    for _,glass in ipairs(contexts.array(g.GlassPlacementHandler.GlassesOnBoard)) do M.maskHostGlass(glass) end
end
function M.hasPicked(seat)
    if M.picked[seat] or require("seat_effects").skipped[seat] then return true end
    local g=game();local actor=seat==1 and g.Player or g.Bartender
    for _,glass in ipairs(M.roundGlasses or {}) do
        if glass:IsValid() and glass.SelectedBy:IsValid() and glass.SelectedBy:GetAddress()==actor:GetAddress() then return true end
    end
    return false
end
function M.recordPick(glass,seat,phase)
    -- Skills (including private peeks) reuse the native selection callbacks.
    -- A target is never a drink, even when another player later picks that cup.
    if phase~=(seat==1 and "GA_MainGameState_SelectGlassPlayer_C" or "GA_MainGameState_SelectGlassBartender_C") then return end
    local key=glass:GetAddress()
    if M.pickOwners[key] then return end
    M.lastPicker=seat-1
    M.pickOwners[key]=seat;M.picked[seat]=true;M.pickCounts[seat]=M.pickCounts[seat]+1
end
function M.ownerOf(glass,g)
    local seat=M.pickOwners[glass:GetAddress()]
    if seat then return seat-1 end
    local actor=glass.SelectedBy
    if actor and actor:IsValid() then
        if actor:GetAddress()==g.Player:GetAddress() then return 0 end
        if actor:GetAddress()==g.Bartender:GetAddress() then return 1 end
    end
    return -1
end
-- The second hand can request a second double on a three-cup board. Reserve
-- the already committed picks before enabling another forced choice.
function M.cardFits(cardId,seat,available)
    if cardId~=2 and cardId~=5 and cardId~=6 then return true end
    local skipped=require("seat_effects").skipped
    local need={M.hostDouble and 2 or 1,M.remoteDouble and 2 or 1}
    for i=1,2 do if skipped[i] then need[i]=0 end end
    if cardId==6 then
        need[seat]=0
        available=available-1
    else
        local target=cardId==2 and seat or 3-seat
        if need[target]~=1 then return false end
        need[target]=2
    end
    return need[1]+need[2]>0 and need[1]+need[2]<=available
end
function M.nextPick()
    local skip=require("seat_effects").skipped
    return duel.nextPick((M.roundFirst or 0)+1,M.pickCounts,
        {duel.required(M.hostDouble,skip[1]),duel.required(M.remoteDouble,skip[2])})
end
function M.selectionsComplete()
    return not M.nextPick()
end
function M.startRound(g)
    if M.resetTurn==g.CurrentTurn then return end
    M.resetTurn=g.CurrentTurn;M.lastPicker=nil
    M.duel=nil;M.roundFirst=nil;M.roundGlasses=nil;M.roundTurn=nil
    g.bIsReverseGlassSelect=false
    M.picked={false,false};M.pickCounts={0,0};M.pickOwners={}
    M.remoteDouble=false;M.hostDouble=false;M.remoteSkipAbility=nil
    require("seat_effects").reset()
    for _,glass in ipairs(contexts.array(g.GlassPlacementHandler.GlassesOnBoard)) do glass.bIsKnownToBartender=false end
end
local function enterHand(g,seat)
    M.switch(seat)
    require("match_rules").filter(contexts.session,contexts.session.original)
    if seat==2 and not M.overtime then
        local ok,err=pcall(require("rules").applyGuestHand,g)
        if not ok then log("Guest hand rule failed: "..tostring(err)) end
    end
end
function M.played(id)
    if M.enabled and M.duel and not M.duel.done then
        duel.commit(M.duel,id)
        log("Trick used by seat "..M.active.." card="..tostring(id))
    end
end
function M.onAbility(object)
    if not M.enabled then return end
    local name=object:GetClass():GetFName():ToString()
    -- A hand with no usable cards can auto-pass before the activation
    -- callback returns. Install its owner during the preceding shuffle.
    if name=="GA_MainGameState_ShuffleDrinksOnBoard_C" then
        local g=game()
        M.startRound(g)
        if not M.duel or M.duel.turn~=g.CurrentTurn then
            if M.overtime then
                local s=contexts.session
                s.original.CurrentSkillItems={}
                s.seats[2].CurrentSkillItems={}
            end
            local config=contexts.session.config
            local s=contexts.session
            local r=s.party
            if r and r.turn~=g.CurrentTurn then s.party=nil;r=nil end
            if r then require("party_effects").shuffle(g,s,M) end
            local opening=r and (r.first+g.CurrentTurn)%2 or M.firstPlayer
            M.duel=duel.new(opening,g.CurrentTurn,M.history,config and config.play_limit)
            M.duel.opening=opening
            enterHand(g,M.duel.seat)
        end
    end
    if name=="GA_SkillEffect_SelectGlass_RemoveGlass_C" then require("seat_effects").noteBreak(M.active) end
    if name=="GA_SkillEffect_SkipSelectGlass_C" and M.active==2 then M.remoteSkipAbility=object end
    if name=="GA_MainGameState_SelectGlassPlayer_C" and require("seat_effects").skipped[2] and not require("seat_effects").skipped[1] then
        local tag={TagName=FName("Bacchus.SkillEffect.Drink.Skip.Player")}
        local asc=game().MainGameDirector.AbilitySystem
        local before=asc:GetGameplayTagCount(tag)
        if before>0 and M.remoteSkipAbility and M.remoteSkipAbility:IsValid() then
            M.remoteSkipAbility:K2_CancelAbility()
        end
        log("Remote breakthrough skip tag remapped "..before.." -> "..asc:GetGameplayTagCount(tag))
    end
    local target=name=="GA_SkillEffect_SelectGlassTwice_C" and M.active or name=="GA_SkillEffect_SelectGlassTwice_Fam_C" and 3-M.active
    if target then
        if target==1 then M.hostDouble=true else M.remoteDouble=true end
        -- Count both seats here, without the native consecutive Player-only tag.
        local round=M.duel
        ExecuteInGameThreadWithDelay(1,function()
            if M.enabled and M.duel==round and object:IsValid() then object:K2_CancelAbility() end
        end)
    end
end
function M.refreshStatusViews(g)
    M.modelRoles=M.modelRoles or {}
    for _,model in ipairs(FindAllOf("BCS_ViewModel_MainGameDrinkerStatus") or {}) do
        local component=model.StatusComponent
        if component and component:IsValid() then
            local address=model:GetAddress();local role=M.modelRoles[address]
            if not role then
                if component:GetAddress()==g.Player.DrinkerStatus:GetAddress() then role=1
                elseif component:GetAddress()==g.Bartender.DrinkerStatus:GetAddress() then role=2 end
                if role then M.modelRoles[address]=role end
            end
            if role then
                local actor=role==M.active and g.Player or g.Bartender
                if component:GetAddress()~=actor.DrinkerStatus:GetAddress() then
                    model:Initialize(actor.DrinkerStatus)
                    model:OnUpdateAlcohol(actor)
                end
            end
        end
    end
end
function M.switch(seat)
    if M.active==seat then return end
    M.restoreMasks()
    local s=assert(contexts.session,"No PvP progress session")
    local g=game()
    contexts.copy(s.seats[M.active],s.original)
    copyStatus(M.statuses[M.active],g.Player.DrinkerStatus)
    copyStatus(M.statuses[3-M.active],g.Bartender.DrinkerStatus)
    contexts.copy(s.original,s.seats[seat])
    -- Don't animate a reversed scoreboard while installing the guest hand.
    copyStatus(g.Player.DrinkerStatus,M.statuses[seat],seat==2)
    copyStatus(g.Bartender.DrinkerStatus,M.statuses[3-seat],seat==2)
    for _,glass in ipairs(contexts.array(g.GlassPlacementHandler.GlassesOnBoard)) do
        local known=glass.bIsKnownToPlayer
        glass.bIsKnownToPlayer=glass.bIsKnownToBartender
        glass.bIsKnownToBartender=known
    end
    M.active=seat;s.active=seat
    M.refreshStatusViews(g)
    if seat==1 then
        for _,glass in ipairs(contexts.array(g.GlassPlacementHandler.GlassesOnBoard)) do
            local own,other=glass.bIsKnownToPlayer,glass.bIsKnownToBartender
            if own then glass:OpenToPlayer(false,nil) else glass:CloseFromPlayer() end
            glass.bIsKnownToPlayer=own;glass.bIsKnownToBartender=other
            glass["Update Text"](glass)
        end
    end
    log("Original turn context switched to player "..seat)
end
local function enable(logger)
    assert(not M.enabled,"Turn adapter already enabled")
    log=logger;contexts.recover(log)
    local s=assert(contexts.session,"PvP progress is not active")
    local g=game()
    assert(g.Player:IsValid() and g.Bartender:IsValid(),"Original drinkers are not ready")
    copyStatus(g.Bartender.DrinkerStatus,g.Player.DrinkerStatus)
    local roomId=s.roomId or "00000000000000000000000000000003"
    if not s.seats[1] then
        s.seats[1]=contexts.create(roomId,0);contexts.copy(s.seats[1],s.original)
        s.seats[2]=contexts.create(roomId,1);s.seats[2]:ResetCurrentSkillItemsToInitial()
    end
    local cls=StaticFindObject("/Script/Bacchus.BCS_DrinkerStatusComponent")
    M.statuses={}
    for seat=1,2 do
        M.statuses[seat]=StaticConstructObject(cls,s.original:GetOuter(),FName("PvpStatus_"..seat.."_"..os.time()),0xC0)
        copyStatus(M.statuses[seat],seat==1 and g.Player.DrinkerStatus or g.Bartender.DrinkerStatus)
    end
    M.active=1;M.modelRoles={};M.remoteDouble=false;M.hostDouble=false;M.remoteSkipAbility=nil;M.pickCounts={0,0};M.pickOwners={};M.resetTurn=nil;M.history={};M.duel=nil;M.roundFirst=nil;M.roundTurn=nil;M.roundGlasses=nil
    require("seat_effects").reset()
    g.bIsReverseGlassSelect=false;M.picked={false,false}
    M.refreshStatusViews(g)
    local _,found,loaded=LoadAsset(aiPath);assert(found and loaded,"Original AI ability unavailable")
    bytecode.pause(aiPath..":K2_ActivateAbility",18,function()
    local initialized,failure=pcall(function()
    M.aiHook={RegisterHook(aiPath..":K2_ActivateAbility",function(context)
        local object=context:get()
        if require("events").activation(object) or require("pvp_hud").activation(object) then return end
        if not M.enabled or object:GetFName():ToString():match("^Pvp") then return end
        M.waitingGlass=context:get()
        if M.nextPick()~=2 then
            local ability=M.waitingGlass;M.waitingGlass=nil
            ExecuteInGameThreadWithDelay(1,function() if ability:IsValid() then ability:K2_EndAbility() end end)
            return
        end
        for _,glass in ipairs(contexts.array(game().GlassPlacementHandler.GlassesOnBoard)) do
            glass.bSelectableByScript=not glass.SelectedBy:IsValid()
        end
        log("Original bartender ability is waiting for player 2 to select a glass")
    end)}
    M.completeHook={RegisterHook(completePath,function()end,function()
        -- The original bartender blueprint chooses its next ability directly
        -- through this predicate, rather than TransitionToNextState. Include a
        -- human skip and confirmed picks whose cup actor was already cleaned.
        if M.enabled then return M.selectionsComplete() end
    end)}
    M.turnHook={RegisterHook("/Script/Bacchus.BCS_MainGameStateAbility:TransitionToNextState",function(context)
        if not M.enabled then return end
        local current=context:get()
        local name=current:GetClass():GetFName():ToString()
        if name=="GA_MainGameState_DrawCard_C" or name=="GA_MainGameState_ChoiseSkillItem_C" or name=="GA_MainGameState_SelectTrickCard_C" then
            if name=="GA_MainGameState_DrawCard_C" then
                require("seat_effects").finishDraw(contexts.session,M.active,contexts.session.original)
                require("match_rules").filter(contexts.session,contexts.session.original)
            end
            if name=="GA_MainGameState_SelectTrickCard_C" then
                local tag={TagName=FName("Bacchus.SkillEffect.Drink.Skip.Player")}
                local asc=game().MainGameDirector.AbilitySystem
                require("seat_effects").finishBreak(asc:GetGameplayTagCount(tag)>0,function()
                    -- SkipSelectGlass grants an ability-owned tag. Removing loose
                    -- tags cannot remove it; end this exact native ability.
                    assert(M.remoteSkipAbility and M.remoteSkipAbility:IsValid(),"碎杯跳过能力未就绪")
                    M.remoteSkipAbility:K2_CancelAbility()
                end)
                local g=game()
                if contexts.session.party then
                    contexts.session.party.blocked[M.active]=nil
                    require("party_effects").lockPositions(g,contexts.session)
                end
                local nextSeat=duel.finish(M.duel)
                if nextSeat then
                    enterHand(g,nextSeat)
                    current.NextStateAbilityClass=abilityClass("GA_MainGameState_SelectTrickCard")
                else
                    M.switch(1)
                    M.roundGlasses=contexts.array(g.GlassPlacementHandler.GlassesOnBoard)
                    M.roundTurn=g.CurrentTurn
                    M.roundFirst=duel.first(M.duel.opening or M.firstPlayer,g.CurrentTurn,g.bIsReverseGlassSelect)
                    local r=contexts.session.party
                    if r and r.force[1] and not r.force[2] then M.roundFirst=0 end
                    if r and r.force[2] and not r.force[1] then M.roundFirst=1 end
                    g.bIsReverseGlassSelect=false
                    local nextName=M.nextPick()==2 and "GA_MainGameState_SelectGlassBartender" or "GA_MainGameState_SelectGlassPlayer"
                    current.NextStateAbilityClass=abilityClass(nextName)
                end
            elseif M.active==1 then
                M.switch(2)
                current.NextStateAbilityClass=abilityClass(name:gsub("_C$",""))
            else
                M.switch(1)
                current.NextStateAbilityClass=abilityClass("GA_MainGameState_SuggestChangeRules")
            end
        end
    end)}
    M.enabled=true
    log("Enabled original ability routing for both native hands")
    end)
    if not initialized then M.enabled=false;bytecode.restoreAll();log("Native turn adapter failed: "..tostring(failure)) end
    end)
end
function M.enable(logger,firstPlayer,overtime)
    M.overtime=overtime
    M.firstPlayer=firstPlayer or 0
    local ok,failure=pcall(enable,logger)
    if not ok then
        M.enabled=false
        bytecode.restoreAll()
        if M.aiHook then UnregisterHook(aiPath..":K2_ActivateAbility",M.aiHook[1],M.aiHook[2]);M.aiHook=nil end
        if M.turnHook then UnregisterHook("/Script/Bacchus.BCS_MainGameStateAbility:TransitionToNextState",M.turnHook[1],M.turnHook[2]);M.turnHook=nil end
        if M.completeHook then UnregisterHook(completePath,M.completeHook[1],M.completeHook[2]);M.completeHook=nil end
        error(tostring(failure))
    end
end
function M.selectRemoteGlass(index)
    assert(M.enabled and M.waitingGlass and M.waitingGlass:IsValid(),"当前不是玩家二选杯阶段")
    local g=game();local glasses={}
    -- The placement handler's array order is the original table order.
    g.GlassPlacementHandler.GlassesOnBoard:ForEach(function(_,value) glasses[#glasses+1]=value:get() end)
    local glass=type(index)=="number" and glasses[index+1] or index
    assert(glass and glass:IsValid(),"酒杯已不存在")
    assert(not glass.SelectedBy or not glass.SelectedBy:IsValid(),"这个酒杯已被另一名玩家选择")
    assert(glass.bSelectableByScript,"当前不能选择这个酒杯")
    local ability=M.waitingGlass
    ability:Select(glass)
    M.recordPick(glass,2,"GA_MainGameState_SelectGlassBartender_C")
    local count=M.pickCounts[2]
    log("Remote selected cup count="..count.." double="..tostring(M.remoteDouble))
    if M.nextPick()==2 then
        local remaining=false
        for _,candidate in ipairs(glasses) do
            candidate.bSelectableByScript=not candidate.SelectedBy:IsValid()
            if candidate.bSelectableByScript then remaining=true end
        end
        if remaining then return end
    end
    M.waitingGlass=nil;M.picked[2]=true
    ExecuteInGameThreadWithDelay(600,function() if ability:IsValid() then ability:K2_EndAbility() end end)
end
function M.disable()
    if not M.enabled then return end
    M.restoreMasks()
    M.switch(1);M.enabled=false;M.waitingGlass=nil
    -- Rooted status holders must not retain drink/effect instances whose outer
    -- belongs to the world being unloaded after a rematch.
    for _,status in ipairs(M.statuses or {}) do
        status.DrinkHistory={};status.DrinkResultEffects={};status.DrawCardEffects={}
    end
    bytecode.restoreAll()
    UnregisterHook(aiPath..":K2_ActivateAbility",M.aiHook[1],M.aiHook[2])
    UnregisterHook("/Script/Bacchus.BCS_MainGameStateAbility:TransitionToNextState",M.turnHook[1],M.turnHook[2])
    if M.completeHook then UnregisterHook(completePath,M.completeHook[1],M.completeHook[2]);M.completeHook=nil end
    log("Restored original single-player ability entry points")
end
return M
