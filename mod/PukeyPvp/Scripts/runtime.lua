local M={session=nil,phase="loading",actor=0,sequence=0,seen={},lastEvent=0,inputNonce=string.format("%08X",math.random(0,0x7fffffff))}
local contexts=require("contexts")
local turns=require("turns")
local duel=require("duel")
local json=require("json")
local board=require("board")
local hud=require("pvp_hud")
local settlement=require("settlement")
local offer=require("drink_offer")
local choices=require("choices")
local draw=require("draw")
local interaction=require("interaction")
local deadline=require("deadline")
local records=require("records")
local party=require("party")
local effects=require("party_effects")
local collectBoard
local log,send
local handPath="/Game/Bacchus/Art/UI/MainGame/BeforeStart/WB_MainGame_BeforeStart_V2.WB_MainGame_BeforeStart_V2_C"
local aiPath="/Game/Bacchus/Gameplay/Character/Fam/Ability/GA_Fam_SelectGlass.GA_Fam_SelectGlass_C"
local finishName="BndEvt__WB_MainGame_BeforeStart_V2_WB_ChoiseHandItem_Right_K2Node_ComponentBoundEvent_1_OnPressedRight__DelegateSignature"
local function valid(o) return o and o:IsValid() end
local function world()
    local pc=FindFirstOf("PlayerController")
    if not valid(pc) then return end
    local g=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_MainGameSubsystem"))
    if not valid(g) or not valid(g.Player) or not valid(g.Bartender) or not valid(g.MainGameDirector) or not valid(g.GlassPlacementHandler) then return end
    return g,pc
end
local function inputActor(g)
    if M.result~=nil then return -1 end
    if turns.waitingGlass then return 1 end
    if M.phase=="GA_MainGameState_SelectGlassBartender_C" then return -1 end
    if M.phase=="GA_MainGameState_SelectGlassPlayer_C" then
        if turns.pickCounts[1]>=(turns.hostDouble and 2 or 1) then return -1 end
        local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(FindFirstOf("PlayerController"),StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
        if not selection:IsSelectionEnabled() then return -1 end
    end
    if M.phase:find("ShuffleDrinks") or M.phase:find("SelectedGlassBoth") or M.phase:find("Cheer") then return -1 end
    return turns.active-1
end
local function load(kind,id)
    assert(type(id)=="number" and id>=0 and id<=9999 and id%1==0,"Invalid original asset id")
    local name=string.format(kind=="card" and "DA_SkillItemV2_%04d" or "DA_Drink_%04d",id)
    local path="/Game/Bacchus/Gameplay/MainGame/"..(kind=="card" and "SkillItem/" or "Drink/")..name.."."..name
    local object,found,loaded=LoadAsset(path)
    assert(found and loaded and valid(object),"Original asset unavailable: "..name)
    return object
end
local function status(value)
    return {alcohol=value.AlcoholCurrent,limit=value.AlcoholMax,busted=value:IsBusted(),level=value.Level,
        total_tp=value.TotalTP,threshold=value.LevelUpThreshold,
        total_alcohol=value.TotalAlcoholConsumed}
end
local function fits(g,item,seat)
    local id=item.SkillItemID
    if not party.allowed(contexts.session,seat,id) or require("match_rules").banned(contexts.session.config,id) then return false end
    if id~=2 and id~=5 and id~=6 then return true end
    local count=0
    for _,cup in ipairs(contexts.array(g.GlassPlacementHandler.GlassesOnBoard)) do
        if valid(cup) and not cup.bHidden and not valid(cup.SelectedBy) then count=count+1 end
    end
    return turns.cardFits(id,seat,count)
end
-- EBCS_TrickUseDenyReason in the supported game build.
local denied={"无效手牌","不可主动使用","醉酒度不足","本轮规则限制","牌型受限","金币不足","封印","没有合适的目标杯"}
local function reason(g,item,seat)
    local id=item.SkillItemID
    if not party.allowed(contexts.session,seat,id) then return "事件限制" end
    if require("match_rules").banned(contexts.session.config,id) then return "房间禁用" end
    if item.bIsSealed then return "封印" end
    if not item.bCanSelect then return "被动" end
    if duel.locked(turns.duel) then return "技能结算中" end
    if not fits(g,item,seat) then return "杯数或饮用次数冲突" end
    local result={}
    if not g:CanUseTrick(item,result) then
        return denied[result.OutReason] or "未满足使用条件"
    end
end
function M.handCounts(g,value)
    local total,available,sealed=0,0,0
    local guest=M.session.seat==1
    local cards=guest and value.hand or contexts.array(contexts.session.original.CurrentSkillItems)
    local hints={}
    for i,item in ipairs(cards) do
        total=total+1
        local why
        if guest then why=item.reason else why=reason(g,item,1) end
        if why=="封印" then sealed=sealed+1 end
        if not why then available=available+1
        elseif #hints<3 then hints[#hints+1]=i.."号"..why end
    end
    return total,available,sealed,table.concat(hints,"  ")
end
local function findCard(g,index)
    local items=contexts.array(contexts.session.original.CurrentSkillItems)
    local data=assert(items[index+1],"手牌已发生变化")
    local view=g.MainGameDirector.HandCardsWidget
    local visited={}
    local function visit(widget)
        if not valid(widget) or visited[widget:GetAddress()] then return end
        visited[widget:GetAddress()]=true
        if widget:IsA("/Game/Bacchus/Art/UI/MainGame/BeforeStart/WB_MainGame_SkillCard.WB_MainGame_SkillCard_C") and valid(widget.SkillData) and widget.SkillData:GetAddress()==data:GetAddress() then return widget end
        if widget:IsA("/Script/UMG.PanelWidget") then
            for i=0,widget:GetChildrenCount()-1 do local found=visit(widget:GetChildAt(i));if found then return found end end
        elseif widget:IsA("/Script/UMG.UserWidget") and valid(widget.WidgetTree) then return visit(widget.WidgetTree.RootWidget) end
    end
    local card=visit(view);if card then return card end
    error("原版手牌控件尚未就绪")
end
local function applyAction(event)
    local g=assert(world(),"原版牌桌未就绪")
    local a=event.action
    assert(a.room_id==M.session.roomId,"操作属于上一局对战")
    assert(a.turn==M.sequence,"回合已变化，请等待同步")
    if a.kind=="cancel_trick" then
        assert(event.seat==1 and turns.active==2 and M.hostView and M.hostView.can_cancel and valid(g.TrickCancelSkillItem)
            and valid(g.TrickCancelButton) and g.TrickCancelButton:IsInViewport(),"出牌取消窗口已关闭")
        assert(g:CancelCurrentTrickUse(FName("PvpGuest")),"该技能已结算")
        M.sequence=M.sequence+1
        return
    end
    assert(event.seat==M.actor,"尚未轮到你操作")
    if M.seen[a.id] then return end
    M.seen[a.id]=true
    if a.kind=="event" then
        if M.specialEvent and M.specialEvent.kind=="bonus" then
            party.choose(contexts.session.party,a)
            M.sequence=M.sequence+1
        else require("events").apply(a) end
    elseif a.kind=="glass" then
        assert(not M.specialEvent and inputActor(g)==event.seat,"选杯阶段已结束")
        local records=collectBoard(g)
        local normal=turns.waitingGlass~=nil or M.phase:find("SelectGlass")~=nil
        board.resolve(records,a.cup_id,a.board_revision,normal)
        local target=assert(M.boardObjects[a.cup_id],"酒杯已经变化")
        if event.seat==1 and turns.waitingGlass then turns.selectRemoteGlass(target)
        elseif turns.active==event.seat+1 then
            local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(FindFirstOf("PlayerController"),StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
            assert(selection:IsSelectionEnabled(),"当前没有等待选择目标")
            local glass=target
            assert(normal and glass.bSelectableByScript or not normal and selection.RegisteredActors:Contains(glass),"不能选择这个目标")
            board.confirmTarget(selection,glass,normal,g.Player)
        else error("当前不是远端选杯阶段") end
    elseif a.kind=="card" then
        assert(turns.active==event.seat+1,"手牌上下文不一致")
        assert(interaction.handVisible(M.hostView,event.seat) and not M.hostView.discard,"请等待出牌阶段")
        local item=contexts.array(contexts.session.original.CurrentSkillItems)[a.card+1]
        assert(valid(item),"手牌已经变化")
        local why=reason(g,item,event.seat+1)
        assert(not why,why)
        local card=findCard(g,a.card)
        if turns.duel then turns.duel.submittedUntil=os.clock()+1.5 end
        card:Pressed()
        -- Invalidate queued clicks on this slot before the next card slides in.
        M.sequence=M.sequence+1
    elseif a.kind=="discard" then
        assert(valid(g.MainGameDirector.HandCardsWidget) and g.MainGameDirector.HandCardsWidget.bDiscardMode,"当前不是弃牌阶段")
        g.MainGameDirector.HandCardsWidget:HandleDiscardCardSelected(findCard(g,a.card))
    elseif a.kind=="end_phase" then
        assert(interaction.handVisible(M.hostView,event.seat),"请先完成当前操作")
        local view=g.MainGameDirector.HandCardsWidget
        assert(valid(view),"原版手牌界面未就绪")
        assert(view.bDiscardMode or M.phase:find("SelectTrickCard") or M.phase:find("ChoiseSkillItem"),"当前没有等待结束出牌阶段")
        assert(g.MainGameDirector.AbilitySystem:GetGameplayTagCount({TagName=FName("Bacchus.SkillEffect.Wait")})==0,"请先完成当前技能事件")
        if view.bDiscardMode then assert(view:ConfirmDiscard(),"请先选择需要弃掉的手牌")
        else view[finishName](view) end
    end
end
local function command(kind,index,details)
    if M.applying or M.disconnected or hud.opened or not M.session or M.session.seat~=1 or not M.snapshot then return end
    if kind=="cancel_trick" then
        if not M.snapshot.can_cancel then return end
    elseif M.snapshot.actor~=1 then return
    elseif kind=="glass" then
        if not interaction.canPick(M.snapshot,M.snapshot.glasses[index+1]) then return end
    elseif kind~="event" and not interaction.handVisible(M.snapshot,1) then return end
    M.recentInputs=M.recentInputs or {}
    local inputKey=M.snapshot.sequence..":"..kind..":"..tostring(kind=="event" and details.event_id or index)
    if M.recentInputs[inputKey] and os.clock()-M.recentInputs[inputKey]<0.25 then return end
    M.recentInputs[inputKey]=os.clock()
    M.inputId=(M.inputId or 0)+1
    local action={kind=kind,id=M.session.roomId..":"..M.inputNonce..":"..M.inputId,turn=M.snapshot.sequence,room_id=M.session.roomId}
    if kind=="event" then action.event_id=details.event_id;action.choice=details.choice;action.frame=details.frame end
    if kind=="card" or kind=="discard" then action.card=index elseif kind=="glass" then
        local cup=M.snapshot.glasses[index+1];if not cup then return end
        if M.snapshot.normal_pick and cup.selected_by>=0 then return end
        action.glass=index;action.cup_id=cup.cup_id;action.board_revision=M.snapshot.board_revision
    end
    send({type="action",action=action})
end
local function showResult(winner)
    if M.resultShown then return end
    M.resultShown=true
    hud.close()
    -- Freeze the completed match so vanilla's draw/retry flow cannot start
    -- another single-player round behind the multiplayer result dialog.
    StaticFindObject("/Script/Engine.Default__GameplayStatics"):SetGamePaused(FindFirstOf("PlayerController"),true)
    local message=winner<0 and "本局平局" or winner==M.session.seat and "本局胜利" or "本局失败"
    local value=M.session.seat==0 and M.hostView or M.snapshot
    if M.session.seat==2 then
        message=winner<0 and "本局平局" or (M.session.players[winner+1]+1).."号获胜"
    end
    if value.surrender~=nil then message=message.." · "..(M.session.players[value.surrender+1]+1).."号认输" end
    local summary=string.format("%s  ·  第 %d 轮\n%s",message,value.turn+1,settlement.score(value,M.session.seat))
    local series=M.session.series
    local againLabel="再来一局"
    if series and M.session.winsNeeded>1 then
        local score={series.score[1],series.score[2]}
        if winner>=0 then score[winner+1]=score[winner+1]+1 end
        local ended=math.max(score[1],score[2])>=M.session.winsNeeded
        local result=ended and "系列赛结束" or winner<0 and "平局不计分" or require("settings").formats[M.session.winsNeeded]
        if ended and M.session.seat<2 then result=winner==M.session.seat and "赢得系列赛" or "系列赛失利" end
        if not ended then againLabel="准备下一局" end
        local first=M.session.seat==1 and 2 or 1
        summary=summary..string.format("\n%s · %s %d∶%d",result,M.session.seat==2 and "甲乙" or "你与对方",score[first],score[3-first])
    end
    if winner<0 then
        againLabel="准备加时"
        summary=summary.."\n加时赛 · 距上限 1 点，禁用手牌"
    end
    if value.report then
        local ok,err=pcall(records.save,M.session,value)
        if not ok then log("Battle history unavailable: "..tostring(err)) end
        summary=summary.."\n"..records.summary(value.report,M.session.seat)
    end
    if M.session.party or M.session.seat==2 then
        require("room").message(nil,summary,"返回房间","离开房间",function(stay)
            if stay then require("lobby").returnToRoom(M.session.roomId) end
            M.stop()
            if not stay then send({type="leave"}) end
        end)
        return
    end
    require("room").message(nil,summary,againLabel,"返回主菜单",function(again)
        if again then send({type="ready"}) else M.stop();send({type="leave"}) end
    end,"等待对方准备")
end
function M.begin(roomId,seat,firstPlayer)
    if M.preparing then return end
    if M.session and M.session.roomId==roomId then return end
    if M.cleanRoom~=roomId then
        M.preparing=true
        hud.close();require("events").clear();choices.close(M.session);draw.clear()
        local pc=FindFirstOf("PlayerController")
        if valid(pc) then
            local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
            if valid(selection) then
                selection:SetSelectionEnabled(false)
                if valid(M.input) then selection.OnSelectedActorConfirmed:Remove(M.input,"K2_ActivateAbility") end
            end
        end
        turns.disable()
        require("bytecode").restoreAll(function()
            M.preparing=false;M.cleanRoom=roomId;M.begin(roomId,seat,firstPlayer)
        end)
        return
    end
    local verified=require("lobby").read()
    assert(verified and verified.game_hash=="aae6cb98ba6a8cc109ca9708174995a997b34c9e2d7ad2c29d2068f2975ae1b7","游戏版本不匹配，未启动对局适配")
    if seat~=0 then
        local _,pc=world()
        if pc then
            local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
            for _,object in ipairs(FindAllOf("GA_Fam_SelectGlass_C") or {}) do
                if object:GetFName():ToString():match("^PvpInput_") then selection.OnSelectedActorConfirmed:Remove(object,"K2_ActivateAbility") end
            end
        end
    end
    contexts.recover(log)
    local gameplay=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local context=contexts.session and contexts.session.original or FindFirstOf("PlayerController")
    local level=gameplay:GetCurrentLevelName(context,true)
    level=type(level)=="string" and level or level:ToString()
    if level~="Boot" then
        -- End the old world while its PvP save route is still active. Construct
        -- the next match only after old-world EndPlay/save callbacks finish.
        StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetGameInstanceSubsystem(FindFirstOf("PlayerController"),StaticFindObject("/Script/ChobiScript.CBS_ScriptSubsystem")):AbortAll()
        hud.reset();require("room").close();require("animations").clear();require("events").clear();require("skill_visuals").clear();settlement.clear()
        if valid(M.hand) then M.hand:RemoveFromParent() end
        offer.clear()
        M.hand=nil;M.cupTargets={};M.boardObjects={}
        M.preparing=true;M.session=nil
        gameplay:OpenLevel(context,FName("/Game/Bacchus/Maps/Boot"),true,"")
        local function afterTravel()
            local current=require("lobby").read()
            if not current or not current.room or current.room.id~=roomId then M.preparing=false;contexts.returnTitle(log);return end
            local pc=FindFirstOf("PlayerController")
            local name=gameplay:GetCurrentLevelName(pc,true)
            name=type(name)=="string" and name or name:ToString()
            if name=="Boot" and (not contexts.session or not contexts.session.original:IsSaving()) then
                M.preparing=false;M.begin(roomId,seat,firstPlayer)
            else ExecuteInGameThreadWithDelay(500,afterTravel) end
        end
        ExecuteInGameThreadWithDelay(500,afterTravel)
        return
    end
    local room=assert(verified.room,"房间已关闭")
    require("room").close()
    contexts.namespace=seat==2 and "_watch_"..room.member or seat==1 and "_replica" or ""
    local native=contexts.begin(roomId,log)
    for _,progress in ipairs(native.seats) do
        for _,field in ipairs({"bHasSeenFirstPlayHelp","bHasSeenLevelHelp","bHasSeenFamTrickHelp","bHasSeenDrinkDeckHelp","bHasSeenFamRuleSuggest"}) do progress.SaveData[field]=true end
    end
    M.session={roomId=roomId,seat=seat,firstPlayer=firstPlayer or (verified.room and verified.room.first_player) or 0,loadingAt=os.time(),initialized=false}
    M.session.config=room
    M.session.timer={card_time=room.card_time,pick_time=room.pick_time}
    M.session.report=records.new()
    M.session.series=room.series
    M.session.winsNeeded=room.wins_needed
    M.session.member=room.member
    M.session.owner=room.owner
    M.session.players=room.players
    M.session.party=#room.members>2
    M.session.alcoholLimit=room.alcohol_limit
    M.session.handLimit=room.hand_limit
    M.leaving=false
    board.reset();hud.reset();require("rules").reset();settlement.clear()
    M.recentInputs={};M.focused=nil
    require("animations").clear();require("skill_visuals").clear()
    if valid(M.hand) then M.hand:RemoveFromParent() end
    M.phase="loading";M.actor=0;M.seen={};M.sequence=0;M.snapshot=nil;M.enabling=nil;M.handKey=nil
    M.hand=nil;M.input=nil;M.camera=nil;M.cameraTag=nil
    M.result=nil;M.resultShown=false;M.resultSent=false;M.disconnected=false;M.started=false;M.selectedOwners={};M.cupViews={};M.cupTargets={};M.knowledgeRound=nil;M.hostView=nil
    contexts.loadBattle(log)
    log("Opening original PvP scene for seat "..seat)
end
collectBoard=function(g)
    local glasses={}
    local pc=FindFirstOf("PlayerController")
    local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
    local normal=turns.waitingGlass~=nil or M.phase:find("SelectGlass")~=nil
    local actors=contexts.array(g.GlassPlacementHandler.GlassesOnBoard)
    local onBoard={};for _,glass in ipairs(actors) do onBoard[glass:GetAddress()]=true end
    if turns.roundTurn==g.CurrentTurn then
        for _,glass in ipairs(turns.roundGlasses or {}) do
            if valid(glass) and valid(glass.SelectedBy) and not onBoard[glass:GetAddress()] then actors[#actors+1]=glass end
        end
    end
    M.boardObjects={}
    for i,glass in ipairs(actors) do
        local known=turns.active==2 and glass.bIsKnownToPlayer or turns.active~=2 and glass.bIsKnownToBartender
        local owner=valid(glass.SelectedBy) and turns.ownerOf(glass,g) or -1
        local location=glass:K2_GetActorLocation()
        local fake=known and effects.decoy(contexts.session,glass,2,false)
        local drink=fake or glass.DrinkData
        local label=known and not fake and require("native_text").string(glass.GlassLabel) or ""
        local cupId=board.id(glass:GetFullName()..":"..glass:GetAddress())
        M.boardObjects[cupId]=glass
        glasses[i]={cup_id=cupId,on_board=not not onBoard[glass:GetAddress()],
            drink=known and drink.DrinkID or 0,known=not not known,opened=not not known,
            alcohol=known and drink.Alcohol or 0,final_alcohol=known and drink.FinalAlcohol or 0,
            result_alcohol=known and drink.ResultAlcohol or 0,tp=known and drink.TP or 0,
            multiplier=glass.EffectToDrink.Multiplier,
            label=label,selectable=normal and owner<0 and glass.bSelectableByScript or not normal and selection:IsSelectionEnabled() and glass:CanSelect() and selection.RegisteredActors:Contains(glass),selected_by=owner,
            location={X=location.X,Y=location.Y,Z=location.Z},hidden=glass.bHidden}
    end
    board.observe(json.encode(glasses))
    return glasses
end
local function hostSnapshot(g)
    local s=contexts.session
    local own=turns.active==2 and s.original or s.seats[2]
    local other=turns.active==1 and s.original or s.seats[1]
    local cards={}
    for i,item in ipairs(contexts.array(own.CurrentSkillItems)) do
        local why
        if turns.active==2 then why=reason(g,item,2) end
        cards[i]={reason=why,id=item.SkillItemID,sealed=item.bIsSealed,face_down=item.bIsFaceDown,rank=own:GetSkillRank(item.SkillItemID),
            remaining=item.bAutoRemove and item.AutoRemoveRemainTurn or nil,can_use=turns.active==2 and not why}
    end
    local normal=turns.waitingGlass~=nil or M.phase:find("SelectGlass")~=nil
    local forced=normal and effects.limitPicks(g,s,inputActor(g)+1,turns.pickCounts)
    local glasses=collectBoard(g)
    local localStatus=turns.active==2 and g.Player.DrinkerStatus or g.Bartender.DrinkerStatus
    local opposite=turns.active==1 and g.Player.DrinkerStatus or g.Bartender.DrinkerStatus
    local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(FindFirstOf("PlayerController"),StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
    local actor=inputActor(g)
    local skillBusy=g.MainGameDirector.AbilitySystem:GetGameplayTagCount({TagName=FName("Bacchus.SkillEffect.Wait")})>0
    choices.sync(M.session)
    local special=M.result==nil and require("events").capture(turns.active-1,function()
        return choices.open(M.session,s,M.phase,g.CurrentTurn)
    end,M.session.deckAbility) or nil
    local c=s.config
    if not turns.overtime and c and (c.event_interval>0 or c.bonus==1) and
       M.phase=="GA_MainGameState_PlayDrinkToBoard_C" and special and special.kind=="pair" and special.actor>=0 then
        if not s.party or s.party.turn~=g.CurrentTurn then
            s.party=party.new(c,g.CurrentTurn,duel.first(M.session.firstPlayer,g.CurrentTurn))
        end
        local view=require("events").focus(0)
        local choice=party.prompt(s.party,1)
        if choice then
            view:SetIsEnabled(false);view:SetRenderOpacity(0)
            special=choice
        else
            effects.prepare(g,s,load)
            view:SetRenderOpacity(1)
        end
    end
    if special then actor=special.actor end
    local phase=turns.waitingGlass and "glass" or M.phase
    if M.result~=nil then phase="finished";actor=-1 end
    local hand=g.MainGameDirector.HandCardsWidget
    local discard=valid(hand) and hand.bDiscardMode
    local chosen,required={},0
    if discard and valid(hand.DiscardSelection) then
        required=hand.DiscardSelection:GetRequiredCount()
        for i,item in ipairs(contexts.array(s.original.CurrentSkillItems)) do
            if hand.DiscardSelection:IsSelected(item) then chosen[#chosen+1]=i-1 end
        end
    end
    local targeting=false
    for _,glass in ipairs(glasses) do
        if glass.selectable and glass.selected_by<0 and glass.on_board and not glass.hidden then targeting=true;break end
    end
    local normalPick=turns.waitingGlass~=nil or M.phase:find("SelectGlass")~=nil
    if normalPick and not targeting and not special then actor=-1 end
    local skillVisual=require("skill_visuals").capture(turns.active-1,M.phase)
    local cancel=g.TrickCancelButton
    local canCancel=valid(g.TrickCancelSkillItem) and valid(cancel) and cancel:IsInViewport()
    if canCancel then
        cancel:SetRenderOpacity(turns.active==1 and 1 or 0)
        cancel:SetIsEnabled(turns.active==1)
    end
    local d=turns.duel
    if (skillBusy or skillVisual or duel.locked(d)) and not special and not targeting then actor=-1 end
    local settling=M.phase:find("SelectedGlassBoth") or M.phase:find("Cheer")
    local details=settling and settlement.capture(g.CurrentTurn) or nil
    if details then require("animations").capture(details) end
    local drinks
    if phase=="GA_MainGameState_PlayDrinkToBoard_C" and special and special.kind=="pair" then drinks=offer.capture() end
    return {room_id=M.session.roomId,sequence=M.sequence,turn=g.CurrentTurn,native_phase=g.CurrentPhase,phase=phase,actor=actor,winner=M.result,surrender=M.session.surrender,settlement=details,
        drink_offer=drinks,choice_balance=special and M.session.choice and s.original.CurrentCoins,
        can_cancel=not not (turns.active==2 and canCancel),trick_cost=g:GetTrickUseCoinCost(),
        draw=turns.active==2 and M.phase=="GA_MainGameState_DrawCard_C" and draw.capture() or nil,
        party_info=s.party and s.party.turn==g.CurrentTurn and party.title(s.party) or nil,
        forced=forced,first_player=M.session.firstPlayer,
        cup_first=turns.roundTurn==g.CurrentTurn and turns.roundFirst or s.party and s.party.turn==g.CurrentTurn and s.party.first or duel.first(M.session.firstPlayer,g.CurrentTurn,g.bIsReverseGlassSelect),
        moves=turns.history,
        card_uses=d and d.turn==g.CurrentTurn and d.used or nil,
        passes=d and not d.done and d.passes or nil,
        reverse=g.bIsReverseGlassSelect,board_revision=board.revision,special_event=special,rules=require("rules").capture(g),
        normal_pick=normalPick,
        hand=cards,opponent_hand_count=#contexts.array(other.CurrentSkillItems),glasses=glasses,
        you=status(localStatus),opponent=status(opposite),coins=own.CurrentCoins,limit=own.BaseHandLimit,
        discard=not not discard,discard_selected=chosen,discard_required=required,
        camera=g:GetCameraMode(),selecting=targeting,skill_busy=skillBusy,
        skill_visual=skillVisual}
end
local function guestView(value)
    local g,pc=world();if not g then return end
    M.applying=true
    local old=M.snapshot
    M.snapshot=value
    require("rules").project(g,value.rules)
    if g.CurrentTurn~=value.turn then g.CurrentTurn=value.turn;g.OnChangedCurrentTurn:Broadcast(value.turn) end
    if value.native_phase~=nil then g.CurrentPhase=value.native_phase end
    local progress=contexts.session.original
    local near=value.selecting or value.phase=="glass" or value.phase:find("SelectGlass")
    local before=value.phase:find("TrickCard") or value.phase:find("DrawCard")
    local camera=near and 1 or before and 3 or value.camera or 0
    if M.camera~=camera then
        g.MainGameDirector.PvpCameraMode=camera
        g.MainGameDirector.PvpCameraEnabled=1
        log("Mirrored original camera mode="..tostring(g:GetCameraMode()))
        M.camera=camera
    end
    offer.project(value,g,pc,load)
    if value.phase~="GA_MainGameState_PlayDrinkToBoard_C" and (not old or old.phase~=value.phase) then
        g.DrinkPlacementHandler:Clean()
        for _,name in ipairs({"WB_Choise_C","WB_MainGame_DrinkDeckBonus_C","WB_MainGame_Rope_C"}) do
            for _,view in ipairs(FindAllOf(name) or {}) do if not view:GetFName():ToString():match("^Default__") and not require("events").owns(view) then view:RemoveFromParent() end end
        end
    end
    progress.CurrentCoins=value.coins;progress.BaseHandLimit=value.limit
    draw.project(value,pc,progress,load)
    for _,entry in ipairs({{g.Player.DrinkerStatus,value.you},{g.Bartender.DrinkerStatus,value.opponent}}) do
        local target,source=entry[1],entry[2]
        if source.level~=nil then
            target.Level=source.level;target.TotalTP=source.total_tp;target.LevelUpThreshold=source.threshold
            target.TotalAlcoholConsumed=source.total_alcohol
        end
        if target.AlcoholMax~=source.limit then target:SetAlcoholMax(source.limit) end
        if target.AlcoholCurrent~=source.alcohol then target:SetCurrentAlcohol(source.alcohol,false) end
    end
    -- A restriction or coin balance can change without a new card. Rebuilding
    -- an identical native hand here would reset hover and discard selection.
    local layout={}
    for i,card in ipairs(value.hand) do
        layout[i]={id=card.id,sealed=card.sealed,face_down=card.face_down,rank=card.rank,remaining=card.remaining}
    end
    local handKey=json.encode(layout)
    if handKey~=M.handKey then
        local items={}
        for i,card in ipairs(value.hand) do
            local asset=load("card",card.id)
            local item=progress:MakeSkillItemInstance(asset,nil)
            item.bIsSealed=card.sealed;item.bIsFaceDown=card.face_down
            if card.remaining then item.AutoRemoveRemainTurn=card.remaining end
            progress:SetSkillRank(card.id,card.rank)
            items[i]=item
        end
        progress.CurrentSkillItems=items;M.handKey=handKey
        progress.OnCurrentSkillItemsChanged:Broadcast()
        if valid(M.hand) then M.hand:SyncHandCards(progress.CurrentSkillItems) end
    end
    local show=M.session.seat==1 and interaction.handVisible(value,1)
    if show and not valid(M.hand) then
        local _,found,loaded=LoadAsset(handPath);assert(found and loaded,"原版手牌界面无法加载")
        M.hand=StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc,StaticFindObject(handPath),pc)
        M.hand:SyncHandCards(progress.CurrentSkillItems);M.hand:AddToPlayerScreen(30)
        if value.discard then M.hand:EnterDiscardMode() end
    elseif valid(M.hand) then M.hand:SetVisibility(show and 0 or 1) end
    if show and valid(M.hand) then
        if value.discard then
            if not M.hand.bDiscardMode then M.hand:EnterDiscardMode() end
            local selected={};local items=contexts.array(progress.CurrentSkillItems)
            for _,index in ipairs(value.discard_selected or {}) do if items[index+1] then selected[#selected+1]=items[index+1] end end
            M.hand.DiscardSelection.SelectedItems=selected
            M.hand.DiscardSelection.OnSelectionChanged:Broadcast(#selected,value.discard_required or 0)
            M.hand:RefreshDiscardVisuals()
        elseif M.hand.bDiscardMode then
            M.hand.bDiscardMode=false;M.hand:SyncHandCards(progress.CurrentSkillItems)
        end
        for _,card in ipairs(FindAllOf("WB_MainGame_SkillCard_C") or {}) do
            if valid(card.SkillData) then
                for index,item in ipairs(contexts.array(progress.CurrentSkillItems)) do
                    if item:GetAddress()==card.SkillData:GetAddress() then
                        local allowed=value.discard or value.hand[index].can_use~=false
                        card:SetIsEnabled(not not allowed);card.NavButton:SetIsEnabled(not not allowed)
                        card:SetRenderOpacity(allowed and 1 or 0.45)
                    end
                end
            end
        end
    end
    local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
    local existing=contexts.array(g.GlassPlacementHandler.GlassesOnBoard)
    if #existing~=#value.glasses then
        M.focused=nil;M.cupTargets={};M.cupViews={}
        g.GlassPlacementHandler:Reset()
        for _,glass in ipairs(value.glasses) do g:AddGlassToBoard(load("drink",glass.drink==0 and 10 or glass.drink),g.Player) end
        existing=contexts.array(g.GlassPlacementHandler.GlassesOnBoard)
    end
    local selectable={}
    for i,record in ipairs(value.glasses) do
        local glass=existing[i]
        glass.bSelectableByScript=M.session.seat==1 and interaction.canPick(value,record)
        M.cupViews=M.cupViews or {}
        local previous=M.cupViews[record.cup_id]
        M.cupTargets=M.cupTargets or {}
        if previous and previous.actor==glass:GetAddress() and record.selected_by<0 and not record.hidden then
            M.cupTargets[glass:GetAddress()]={actor=glass,location=record.location}
        else
            M.cupTargets[glass:GetAddress()]=nil
            glass:K2_SetActorLocation(record.location,false,{},true)
        end
        local visualKey=json.encode({record.drink,record.known,record.alcohol,record.final_alcohol,record.result_alcohol,record.tp,record.multiplier,record.label})
        if not previous or previous.key~=visualKey or previous.actor~=glass:GetAddress() then
            glass.bIsKnownToPlayer=record.known
            glass.EffectToDrink={Multiplier=record.multiplier or 1}
            if record.known then
                local drink=g:MakeDuplicatedDrinkDataAsset(load("drink",record.drink))
                drink.Alcohol=record.alcohol;drink.FinalAlcohol=record.final_alcohol
                drink.ResultAlcohol=record.result_alcohol or 0;drink.TP=record.tp or 0
                glass.DrinkData=drink;glass:OpenToPlayer(false,nil)
                glass:SetGlassLabel(FText(record.label or ""));glass["Update Text"](glass)
            else glass:CloseFromPlayer() end
            M.cupViews[record.cup_id]={key=visualKey,actor=glass:GetAddress()}
        end
        local expected=record.selected_by==1 and g.Player or g.Bartender
        require("cup_projection").apply(glass,record,expected,value)
        if glass.bSelectableByScript then
            selectable[#selectable+1]=glass
        elseif selection.RegisteredActors:Contains(glass) then
            selection:UnregisterSelectableActor(glass)
        end
    end
    for i,glass in ipairs(selectable) do
        if not selection.RegisteredActors:Contains(glass) then selection:RegisterSelectableActor(glass,{},i==1) end
    end
    local enabled=#selectable>0 and not M.disconnected
    if selection:IsSelectionEnabled()~=enabled then selection:SetSelectionEnabled(enabled) end
    if not enabled then M.focused=nil end
    M.applying=false
    local ev=value.special_event
    if ev and ev.kind=="bonus" then ev=nil end
    require("events").update(ev,pc,M.session.seat)
    require("animations").update(value,pc)
    settlement.project(value.settlement,pc,load)
    require("skill_visuals").project(value.skill_visual,pc)
    if value.phase=="finished" then showResult(value.winner) end
    if not old or old.sequence~=value.sequence then log("Received original phase "..value.phase.." actor="..value.actor) end
end
function M.event(event,state)
    if event.event=="start" then M.begin(event.room_id,event.seat,event.first_player)
    elseif event.event=="peer_disconnected" then log("Peer disconnected: "..(event.reason or "unknown"))
    elseif event.event=="remote_action" and M.session and M.session.initialized==true and M.session.seat==0 and M.result==nil then applyAction(event)
    elseif event.event=="snapshot" and M.session and M.session.seat~=0 and event.snapshot.room_id==M.session.roomId then
        if M.session.initialized~=true then M.session.pendingView=event.snapshot;return end
        M.session.pendingView=nil
        local ok,err=pcall(guestView,event.snapshot)
        M.applying=false
        if not ok then error(err) end
    end
end
local function resumeTable(pc)
    if M.session.pausedForPeer then
        StaticFindObject("/Script/Engine.Default__GameplayStatics"):SetGamePaused(pc,false)
        M.session.pausedForPeer=nil
    end
end
function M.leaveWatch()
    local session=M.session
    if not session or session.seat~=2 or session.owner or session.exitPrompt or M.resultShown then return end
    session.exitPrompt=require("room").message(nil,"退出观战不会影响桌上的两名玩家。","退出房间","继续观战",function(leave)
        session.exitPrompt=nil
        if leave and M.session==session then M.stop();send({type="leave"}) end
    end)
end
function M.confirmLeave()
    if not M.session or not M.disconnected or M.resultShown then return end
    local session=M.session
    if session.exitPrompt then return end
    session.promptAfter=nil
    session.exitPrompt=require("room").message(nil,"对方已断线，正在等待重连。\n离开后本局将结束。","继续等待","返回主菜单",function(stay)
        session.exitPrompt=nil
        if not stay and M.session==session and M.disconnected then
            M.stop()
            send({type="leave"})
        end
    end)
end
function M.tick(state)
    if M.preparing then return end
    if not M.session or (state.room and state.room.id~=M.session.roomId) then
        if M.leaving then if not state.room then M.leaving=false end;return end
        if state.room and (state.room.phase=="initializing" or state.room.phase=="playing") then M.begin(state.room.id,state.room.seat,state.room.first_player) end
        return
    end
    local g,pc=world()
    if not g then
        for _,title in ipairs(FindAllOf("WB_Title_C") or {}) do
            if title:IsInViewport() and M.session and M.session.initialized==true then
                choices.close(M.session);draw.clear()
                turns.disable();require("bytecode").restoreAll()
                local restoring=contexts.session
                title:SetIsEnabled(false)
                local function finishRestore()
                    if contexts.session~=restoring then return end
                    if contexts.restore(log) then
                        if valid(title) then title:SetIsEnabled(true) end
                    else ExecuteInGameThreadWithDelay(500,finishRestore) end
                end
                finishRestore()
                M.session=nil;M.leaving=true;send({type="leave"});break
            end
        end
        return
    end
    local online=not not (state.room and state.room.connected[1] and state.room.connected[2])
    if state.room then
        M.session.owner=state.room.owner
        local votes=state.room.pause_votes or {}
        M.session.paused=state.room.phase=="playing" and votes[1] and votes[2] and M.result==nil
        M.session.skipVotes=state.room.skip_votes or {}
        M.session.pauseVotes=votes
        if M.session.paused then online=false end
        if M.session.seat==0 and state.room.phase=="playing" and state.room.resigned~=nil and M.result==nil then
            M.result=1-state.room.resigned
            M.session.surrender=state.room.resigned
        end
    end
    if state.room and #state.room.members>2 then M.session.party=true end
    if M.session.initialized==true then
        if online and M.session.pendingView then
            M.event({event="snapshot",snapshot=M.session.pendingView},state)
        end
        if online and M.session.seat<2 and state.room.phase=="initializing" and state.room.initialized and not state.room.initialized[M.session.seat+1]
            and os.time()-(M.session.initSent or M.session.loadingAt)>=2 then
            M.session.initSent=os.time();send({type="initialized"})
        end
        local view=M.session.seat==0 and g.MainGameDirector.HandCardsWidget or M.hand
        if valid(view) then view:SetIsEnabled(online and not hud.opened) end
        if state.room and state.room.phase=="finished" and state.room.verdict and not M.resultShown
            and M.session.seat~=0 and state.room.verdict.room_id==M.session.roomId then
            M.snapshot=state.room.verdict
            showResult(M.snapshot.winner)
        end
        if not online then
            deadline.pause(M.session.timer)
            if not M.disconnected and not M.resultShown then
                hud.close()
                M.session.promptAfter=os.clock()+3
                local gameplay=StaticFindObject("/Script/Engine.Default__GameplayStatics")
                if not gameplay:IsGamePaused(pc) then
                    M.session.pausedForPeer=gameplay:SetGamePaused(pc,true)
                end
            end
            local eventView=require("events").focus(M.session.seat)
            if valid(eventView) then
                eventView:SetIsEnabled(false)
                if not M.session.offlineEvent then
                    M.session.offlineEvent={widget=eventView,visibility=eventView:GetVisibility()}
                    eventView:SetVisibility(3)
                end
            end
            local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
            if not M.disconnected or M.pauseSequence~=M.sequence then
                M.selectionWasEnabled=selection:IsSelectionEnabled();M.pauseSequence=M.sequence
            elseif selection:IsSelectionEnabled() then M.selectionWasEnabled=true end
            selection:SetSelectionEnabled(false)
            M.disconnected=true
            if not M.session.paused and state.game_focused and not require("room").focus() and M.session.promptAfter and os.clock()>=M.session.promptAfter then
                M.session.promptAfter=nil
                M.confirmLeave()
            end
            hud.update(M.session,M.resultShown and (M.session.seat==0 and M.hostView or M.snapshot) or nil,state,g,pc)
            return
        elseif M.disconnected then
            M.disconnected=false
            M.session.promptAfter=nil
            local saved=M.session.offlineEvent
            if saved and valid(saved.widget) then saved.widget:SetVisibility(saved.visibility) end
            M.session.offlineEvent=nil
            if M.session.exitPrompt then
                require("room").close()
                M.session.exitPrompt=nil
            end
            resumeTable(pc)
            hud.inputMode=nil
            local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
            if M.pauseSequence==M.sequence then selection:SetSelectionEnabled(not not M.selectionWasEnabled) end
            M.pauseSequence=nil;M.selectionWasEnabled=nil
        end
    end
    if not M.session.initialized then
        if os.time()-M.session.loadingAt<3 then return end
        local library=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary")
        library:GetGameInstanceSubsystem(pc,StaticFindObject("/Script/ChobiScript.CBS_ScriptSubsystem")):AbortAll()
        if M.session.seat==0 then
            if not turns.enabled then
                if not M.enabling then M.enabling=true;turns.enable(log,M.session.firstPlayer,M.session.series and M.session.series.overtime) end
                return
            end
        else
            for _,ability in ipairs(FindAllOf("BCS_MainGameStateAbility") or {}) do
                local outer=ability:GetOuter()
                if valid(outer) and (outer:GetAddress()==g.MainGameDirector:GetAddress() or outer:GetAddress()==g.MainGameDirector.AbilitySystem:GetAddress()) then
                    ability:K2_CancelAbility()
                end
            end
            local _,found,loaded=LoadAsset(aiPath);assert(found and loaded,"原版输入入口无法加载")
            require("bytecode").pause(aiPath..":K2_ActivateAbility",18,function()
                M.input=StaticConstructObject(StaticFindObject(aiPath),contexts.session.original:GetOuter(),FName("PvpInput_"..os.time()),0xC0)
                local selection=library:GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
                selection.OnSelectedActorConfirmed:Add(M.input,"K2_ActivateAbility")
                M.session.initialized=true
                local current=require("lobby").read()
                if M.session.seat==1 and current and current.room and current.room.phase=="initializing" then M.session.initSent=os.time();send({type="initialized"}) end
            end)
            M.session.initialized="waiting";return
        end
        M.session.initialized=true
        if state.room and state.room.phase=="initializing" then M.session.initSent=os.time();send({type="initialized"}) end
    elseif M.session.initialized==true and M.session.seat==0 and state.room and state.room.phase=="playing" then
        if not M.started then
            M.started=true
            g:Start(true)
            local s=contexts.session
            for _,progress in ipairs({s.original,s.seats[1],s.seats[2]}) do
                progress.BaseHandLimit=M.session.handLimit
                progress.CurrentAlcoholMax=M.session.alcoholLimit
            end
            for _,drinker in ipairs({g.Player,g.Bartender}) do
                drinker.DrinkerStatus:SetAlcoholMax(M.session.alcoholLimit)
                if turns.overtime then drinker.DrinkerStatus:SetCurrentAlcohol(M.session.alcoholLimit-1,false) end
            end
            require("match_rules").prepare(s,M.session.config,load,turns.overtime)
            log("Started native PvP battle after both clients initialized")
        end
        if M.result==nil and M.session.skipVotes[1] and M.session.skipVotes[2] then require("skill_visuals").skip() end
        local projection=hostSnapshot(g);M.actor=projection.actor;M.hostSelecting=projection.selecting;M.specialEvent=projection.special_event
        turns.refreshMasks(g)
        turns.refreshStatusViews(g)
        local d=turns.duel
        if M.result==nil and d and d.pending and not d.done and M.phase=="GA_MainGameState_SelectTrickCard_C" then
            local view=g.MainGameDirector.HandCardsWidget
            if projection.skill_busy or projection.skill_visual or projection.selecting or projection.special_event
                or projection.discard or valid(g.TrickCancelSkillItem) or not valid(view) then
                d.readyAt=nil
            else
                d.readyAt=d.readyAt or os.clock()+0.25
                if os.clock()>=d.readyAt and (not d.ending or os.clock()-d.ending>1.5) then
                    d.ending=os.clock()
                    view[finishName](view)
                    return
                end
            end
        end
        M.hostView=projection
        records.capture(M.session.report,projection,d and d.plays,contexts.session.party)
        projection.last_picker=turns.lastPicker
        projection.picks=turns.pickCounts[1]+turns.pickCounts[2]
        local timer=M.session.timer
        local now=os.clock()
        local action=deadline.step(timer,projection,now,projection.discard and #contexts.array(contexts.session.original.CurrentSkillItems) or 0)
        if action then
            action.room_id=M.session.roomId;action.turn=M.sequence;action.id="timeout-"..tostring(now)
            local ok,err=pcall(applyAction,{seat=projection.actor,action=action})
            if ok then
                if timer.counted~=timer.key then
                    timer.counted=timer.key
                    local totals=M.session.report.auto
                    totals[projection.actor+1]=totals[projection.actor+1]+1
                end
                timer.notice=projection.actor;timer.untilTime=now+3
                log("Timeout seat="..projection.actor.." action="..action.kind)
                return
            end
            log("Timeout pending: "..tostring(err))
        end
        if now<(timer.untilTime or 0) then projection.automatic=timer.notice end
        send({type="snapshot",snapshot=projection})
        if M.result~=nil and (not M.resultSent or now-M.resultSent>2) then
            M.resultSent=now;send({type="match_finished",winner=M.result,room_id=M.session.roomId});showResult(M.result)
        end
        local hand=g.MainGameDirector.HandCardsWidget
        if valid(hand) then
            local own=require("interaction").handVisible(projection,0)
            hand:SetVisibility(own and 0 or 3)
            hand:SetRenderOpacity(own and 1 or 0)
            if valid(hand.WidgetTree) and valid(hand.WidgetTree.RootWidget) then hand.WidgetTree.RootWidget:SetRenderOpacity(own and 1 or 0) end
        end
    end
    if M.session and M.session.initialized==true then
        local value=M.session.seat~=0 and M.snapshot or M.hostView
        party.menu(M.session,value,send)
        hud.update(M.session,value,state,g,pc)
    end
end
function M.setup(logger,request)
    log=logger;send=request;hud.setup(logger,request)
    require("match_rules").setup()
    hud.cancelTrick=function() command("cancel_trick") end
    draw.setup(function()
        return M.session and M.session.seat==0 and turns.active==2 and M.phase=="GA_MainGameState_DrawCard_C"
    end)
    require("events").setup(function(details) command("event",nil,details) end)
    LoopInGameThreadWithDelay(16,function()
        if hud.cue then require("table_cues").tick(hud) end
        if not M.session or M.session.seat==0 then return end
        for address,entry in pairs(M.cupTargets or {}) do
            if not valid(entry.actor) then M.cupTargets[address]=nil
            else
                local current=entry.actor:K2_GetActorLocation();local target=entry.location
                local location={X=current.X+(target.X-current.X)*0.3,Y=current.Y+(target.Y-current.Y)*0.3,Z=current.Z+(target.Z-current.Z)*0.3}
                entry.actor:K2_SetActorLocation(location,false,{},true)
            end
        end
    end)
    -- Verified against the version-checked native getter at RVA 0x4DE74D0.
    RegisterCustomProperty({Name="PvpCameraMode",Type=PropertyTypes.ByteProperty,BelongsToClass="/Script/Bacchus.BCS_MainGameDirector",OffsetInternal=0x350})
    RegisterCustomProperty({Name="PvpCameraEnabled",Type=PropertyTypes.ByteProperty,BelongsToClass="/Script/Bacchus.BCS_MainGameDirector",OffsetInternal=0x351})
    local function privateGlass(context)
        if M.session and M.session.seat==0 then
            local object=context:get()
            if object:IsA("/Script/Bacchus.BCS_Glass") then
                turns.maskHostGlass(object)
                local d=turns.duel
                if d and d.pending==1 and object.bIsKnownToPlayer and not M.decoyRendering then
                    local fake=effects.decoy(contexts.session,object,turns.active,true)
                    if fake and turns.active==1 then
                        M.decoyRendering=true
                        local actual=object.DrinkData
                        object.DrinkData=fake
                        pcall(function() object["Update Text"](object) end)
                        object.DrinkData=actual;M.decoyRendering=false
                    end
                end
            end
        end
    end
    -- The local hand uses native widgets directly. Give those widgets the
    -- same cup reservation check as replicated card commands.
    RegisterHook("/Script/Bacchus.BCS_MainGameSubsystem:CanUseTrick",function()end,function(ctx,result,item)
        if not turns.enabled or not turns.duel or turns.duel.done or not result:get() then return end
        local card=item:get()
        if valid(card) and not fits(ctx:get(),card,turns.active) then return false end
    end)
    RegisterHook("/Script/Bacchus.BCS_MainGameSubsystem:NotifyTrickUsed",function(_,item)
        if M.session and M.session.seat==0 and M.phase=="GA_MainGameState_SelectTrickCard_C" then
            local card=item:get()
            if valid(card) then turns.played(card.SkillItemID) end
        end
    end)
    RegisterHook("/Script/Bacchus.BCS_MainGameSubsystem:CancelCurrentTrickUse",function()end,function(_,result)
        if turns.enabled and turns.duel and result and result:get() then
            duel.cancel(turns.duel)
        end
    end)
    RegisterCustomEvent("OpenToPlayer",privateGlass)
    RegisterCustomEvent("Update Text",privateGlass)
    RegisterCustomEvent("K2_ActivateAbility",function(context)
        local object=context:get()
        if require("events").activation(object) or hud.activation(object) or not M.session then return end
        if M.session.seat==0 then
            if object:IsA("/Script/Bacchus.BCS_MainGameStateAbility") then choices.close(M.session) end
            turns.onAbility(object)
            -- A new skill target is a new input turn even within one card phase.
            -- Late clicks from the previous skill must never select its target.
            local name=object:GetClass():GetFName():ToString()
            if name:find("^GA_SkillEffect_SelectGlass_") then M.sequence=M.sequence+1 end
        end
        if M.session.seat==1 and valid(M.input) and object:GetAddress()==M.input:GetAddress() then
            local g,pc=world();if not g then return end
            local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
            local target=selection:GetSelectedActor()
            if not valid(target) then target=M.focused end
            if not valid(target) then return end
            for i,glass in ipairs(contexts.array(g.GlassPlacementHandler.GlassesOnBoard)) do if target:GetAddress()==glass:GetAddress() then command("glass",i-1) end end
        elseif M.session.seat==0 and object:IsA("/Script/Bacchus.BCS_MainGameStateAbility") then
            draw.clear()
            M.phase=object:GetClass():GetFName():ToString();M.sequence=M.sequence+1
            M.session.deckAbility=M.phase=="GA_MainGameState_PlayDrinkToBoard_C" and object or nil
            if M.phase=="GA_MainGameState_SelectedGlassBoth_C" then
                local g=world()
                local guest=contexts.session.seats[2]
                require("seat_effects").beforeDrinks(M.session,g.CurrentTurn,contexts.array(guest.CurrentSkillItems))
                require("rules").prepareSettlement(g,turns.roundGlasses)
                effects.settle(g,contexts.session,turns.roundGlasses,turns.pickOwners)
                settlement.begin(g,turns.pickCounts)
                require("seat_effects").prepareKiss(contexts.session,g.CurrentTurn,turns.duel and turns.duel.plays or turns.history,
                    {g.Player.DrinkerStatus,g.Bartender.DrinkerStatus},turns.pickCounts,{contexts.session.original,guest})
            elseif M.phase=="GA_MainGameState_DrawCard_C" and turns.active==1 then
                local guest=contexts.session.seats[2]
                require("seat_effects").beforeDraw(M.session,guest,contexts.array(guest.CurrentSkillItems))
            end
            if M.phase=="GA_MainGameState_SelectTrickCard_C" then
                local g=world()
                if g and contexts.session.party then effects.lockPositions(g,contexts.session) end
                if g and M.knowledgeRound~=g.CurrentTurn then
                    M.knowledgeRound=g.CurrentTurn
                    for _,glass in ipairs(contexts.array(g.GlassPlacementHandler.GlassesOnBoard)) do
                        glass:CloseFromPlayer();glass.bIsKnownToPlayer=false;glass.bIsKnownToBartender=false
                    end
                end
            end
            log("Native phase "..M.phase.." actor="..tostring(turns.active-1).." sequence="..M.sequence)
            if M.result==nil then
                if M.phase=="GA_MainGameState_BustBoth_C" then
                    local g=turns.enabled and world()
                    M.result=g and duel.bust(g.Player.DrinkerStatus,g.Bartender.DrinkerStatus) or -1
                elseif M.phase=="GA_MainGameState_BustPlayer_C" then M.result=2-turns.active
                elseif M.phase=="GA_MainGameState_BustBartender_C" then M.result=turns.active-1 end
            end
        end
    end)
    local function applyDrink(context,before)
        if not M.session or M.session.seat~=0 or not contexts.session or not (contexts.session.kiss or contexts.session.party) then return end
        local g=world()
        if not g then return end
        local statuses={g.Player.DrinkerStatus,g.Bartender.DrinkerStatus}
        for seat,status in ipairs(statuses) do
            if status:GetAddress()==context:get():GetAddress() then
                if before then require("seat_effects").beforeDrink(contexts.session,seat,status);break end
                local shift=require("seat_effects").afterDrink(contexts.session,seat,statuses)
                effects.recover(contexts.session,status,seat)
                if shift then log("Settled alcohol transfer to seat 1: "..shift) end
                break
            end
        end
    end
    RegisterHook("/Script/Bacchus.BCS_DrinkerStatusComponent:Drink",
        function(context) applyDrink(context,true) end,function(context) applyDrink(context,false) end)
    RegisterCustomEvent("Show Result Fam",function(context)
        if M.session and M.session.seat==0 then settlement.reveal(context:get(),"guest") end
    end)
    RegisterCustomEvent("Show Result Player",function(context)
        if M.session and M.session.seat==0 then settlement.reveal(context:get(),"host") end
    end)
    RegisterCustomEvent("ReceiveActorOnClicked",function(context,button)
        if not M.session or M.session.seat~=1 or not M.snapshot or M.snapshot.actor~=1 then return end
        local target=context:get()
        if not target:IsA("/Script/Bacchus.BCS_Glass") or button:get().KeyName:ToString()~="LeftMouseButton" then return end
        local g=world()
        if not g then return end
        for i,glass in ipairs(contexts.array(g.GlassPlacementHandler.GlassesOnBoard)) do
            if target:GetAddress()==glass:GetAddress() then command("glass",i-1);return end
        end
    end)
    RegisterCustomEvent("OnSelected_Event",function(context,card)
        if not M.session or M.session.seat~=1 or not valid(M.hand) or context:get():GetAddress()~=M.hand:GetAddress() then return end
        local data=card:get().SkillData
        for i,item in ipairs(contexts.array(contexts.session.original.CurrentSkillItems)) do if item:GetAddress()==data:GetAddress() then command("card",i-1) end end
    end)
    RegisterCustomEvent(finishName,function(context)
        if valid(M.hand) and context:get():GetAddress()==M.hand:GetAddress() then command("end_phase") end
    end)
    RegisterHook("/Script/Bacchus.BCS_HandCardsWidget:HandleDiscardCardSelected",function(context,card)
        if not M.session or M.session.seat~=1 or not valid(M.hand) or context:get():GetAddress()~=M.hand:GetAddress() then return end
        local data=card:get().SkillData
        for i,item in ipairs(contexts.array(contexts.session.original.CurrentSkillItems)) do
            if item:GetAddress()==data:GetAddress() then command("discard",i-1) end
        end
    end)
    RegisterHook("/Script/Bacchus.BCS_ActorSelectionSubsystem:HandleActorBeginCursorOver",function(context,actor)
        if M.session and M.session.seat==1 then M.focused=actor:get() end
    end)
    RegisterHook("/Script/Bacchus.BCS_Glass:Select",function(context,selector)
        if M.session and M.session.seat==0 then
            local g=world();local who=selector:get()
            if g and valid(who) then
                if who:GetAddress()==g.Player:GetAddress() then turns.recordPick(context:get(),1,M.phase)
                elseif who:GetAddress()==g.Bartender:GetAddress() then turns.recordPick(context:get(),2,M.phase) end
            end
            return
        end
        if M.applying or not M.session or M.session.seat~=1 then return end
        local g=world();if not g then return end
        local target=context:get()
        for i,glass in ipairs(contexts.array(g.GlassPlacementHandler.GlassesOnBoard)) do
            if target:GetAddress()==glass:GetAddress() then command("glass",i-1) end
        end
    end)
    RegisterCustomEvent("OnGlassSelected",function(context,glass)
        if not M.session or M.session.seat~=0 then return end
        local object=context:get()
        if object:GetClass():GetFName():ToString()=="GA_MainGameState_SelectGlassPlayer_C" then turns.recordPick(glass:get(),1,M.phase) end
    end)
    RegisterHook("/Script/UINavigation.UINavComponent:OnButtonClicked",function(context)
        if not M.session or M.session.seat~=1 or not valid(M.hand) then return end
        local card=context:get()
        if not card:IsA("/Game/Bacchus/Art/UI/MainGame/BeforeStart/WB_MainGame_SkillCard.WB_MainGame_SkillCard_C") or not valid(card.SkillData) then return end
        for i,item in ipairs(contexts.array(contexts.session.original.CurrentSkillItems)) do
            if item:GetAddress()==card.SkillData:GetAddress() then command(M.snapshot and M.snapshot.discard and "discard" or "card",i-1) end
        end
    end)
end
function M.stop()
    if not M.session then return end
    local _,pc=world()
    if pc then
        resumeTable(pc)
        StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetGameInstanceSubsystem(pc,StaticFindObject("/Script/ChobiScript.CBS_ScriptSubsystem")):AbortAll()
    end
    if pc and valid(M.input) then
        local selection=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_ActorSelectionSubsystem"))
        selection.OnSelectedActorConfirmed:Remove(M.input,"K2_ActivateAbility")
    end
    hud.close();require("events").clear();settlement.clear();offer.clear()
    choices.close(M.session);draw.clear()
    turns.disable();require("bytecode").restoreAll()
    if valid(M.hand) then M.hand:RemoveFromParent() end
    hud.reset();require("room").close();M.session=nil;M.hand=nil;M.snapshot=nil;M.leaving=true
    require("animations").clear();require("events").clear()
    require("skill_visuals").clear()
    require("bytecode").restoreAll(function() contexts.returnTitle(log) end)
end
function M.inspect()
    local g=world()
    return {phase=M.phase,actor=M.actor,sequence=M.sequence,active=turns.active,
        speed=g and StaticFindObject("/Script/Engine.Default__GameplayStatics"):GetGlobalTimeDilation(FindFirstOf("PlayerController")),
        hand_limit=g and contexts.session and contexts.session.original:GetHandLimit(),
        base_limit=g and contexts.session and contexts.session.original.BaseHandLimit,
        waiting=turns.waitingGlass~=nil,remote_double=turns.remoteDouble,initialized=M.session and M.session.initialized,
        reverse=g and g.bIsReverseGlassSelect,ui=hud.inspect(),animation=require("animations").inspect(),
        skipped=require("seat_effects").skipped,
        picked=turns.picked,pick_counts=turns.pickCounts,
        native_skip=g and g.MainGameDirector.AbilitySystem:GetGameplayTagCount({TagName=FName("Bacchus.SkillEffect.Drink.Skip.Player")})}
end
return M
