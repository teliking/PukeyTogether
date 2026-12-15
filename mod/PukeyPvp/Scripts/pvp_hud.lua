-- Small native UMG additions. The original table, cards and controls stay live.
local M={opened=false}
local duel=require("duel")
local menu=require("menu")
local log,send
local dialogPath="/Game/Bacchus/Art/UI/Setting/WB_Setting_Confirm.WB_Setting_Confirm_C"
local shellPath="/Game/Bacchus/Art/UI/Common/WB_Coin.WB_Coin_C"
local aiPath="/Game/Bacchus/Gameplay/Character/Fam/Ability/GA_Fam_SelectGlass.GA_Fam_SelectGlass_C"
local function valid(o) return o and o:IsValid() end
local function widgets() return StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary") end
local text=require("native_text").string
local function preview(value,limit)
    local length=utf8.len(value)
    if length and length>limit then return value:sub(1,utf8.offset(value,limit+1)-1).."…" end
    return value
end
local function create(path,pc)
    local _,found,loaded=LoadAsset(path);assert(found and loaded,"原版界面无法加载："..path)
    return widgets():Create(pc,StaticFindObject(path),pc)
end
local function control(class,outer,name)
    return StaticConstructObject(StaticFindObject("/Script/UMG."..class),outer,FName(name),0x40)
end
local function place(canvas,widget,x,y,w,h,anchor)
    local slot=canvas:AddChildToCanvas(widget)
    slot:SetAnchors({Minimum={X=anchor or 0,Y=0},Maximum={X=anchor or 0,Y=0}})
    slot:SetAlignment({X=anchor or 0,Y=0})
    slot:SetPosition({X=x,Y=y});slot:SetSize({X=w,Y=h})
    return slot
end
function M.close()
    M.opened=false
    M.inputGraceUntil=os.clock()+0.2
    if valid(M.edit) and valid(M.proxy) then M.edit.OnTextCommitted:Remove(M.proxy,"K2_ActivateAbility") end
    if valid(M.dialog) then
        if valid(M.sendProxy) then M.dialog.YesButton.NavButton.OnPressed:Remove(M.sendProxy,"K2_ActivateAbility") end
        if valid(M.closeProxy) then M.dialog.NoButton.NavButton.OnPressed:Remove(M.closeProxy,"K2_ActivateAbility") end
        M.dialog:RemoveFromParent()
    end
    if valid(M.parent) then M.parent:SetIsEnabled(true) end
    if valid(M.nav) then
        M.nav:SetAllowDirectionalInput(M.navAllowed.directional)
        M.nav:SetAllowSelectInput(M.navAllowed.select)
        M.nav:SetAllowReturnInput(M.navAllowed.back)
        M.nav:SetAllowSectionInput(M.navAllowed.section)
        if valid(M.previousNav) then M.nav:SetActiveWidget(M.previousNav) end
    end
    M.nav=nil;M.previousNav=nil
    M.parent=nil
    M.dialog=nil;M.edit=nil;M.historyKey=nil;M.inputMode=nil
end
local function submit()
    if not M.opened or not valid(M.edit) then return end
    if M.muted then return end
    local value=text(M.edit:GetText()):match("^%s*(.-)%s*$")
    if value=="" then return end
    if utf8.len(value)>256 then M.dialog:SetMessage(FText("每条消息最多256字"));return end
    if M.sentAt and os.clock()-M.sentAt<0.4 then return end
    M.sentAt=os.clock()
    M.edit:SetText(FText(""))
    send({type="chat",text=value})
    M.edit:SetKeyboardFocus()
end
function M.open()
    if M.opened or not M.session or M.offline then return end
    if require("room").focus() then return end
    local pc=FindFirstOf("PlayerController")
    M.dialog=create(dialogPath,pc);M.dialog.bAnswerOnClick=false
    M.dialog.YesButton:SetText(FText("发送"));M.dialog.NoButton:SetText(FText("关闭"))
    M.dialog:SetMessage(FText("聊天 · Enter 发送 · 最多256字"))
    local message=M.dialog.MessageText
    local parent=message:GetParent()
    -- Preserve the original panel and layout, adding one editable native control.
    local box=control("VerticalBox",M.dialog.WidgetTree,"PvpChatLayout")
    local index=parent:GetChildIndex(message)
    message:RemoveFromParent()
    parent:AddChild(box)
    local historySize=control("SizeBox",M.dialog.WidgetTree,"PvpChatHistorySize")
    historySize:SetMaxDesiredHeight(240)
    M.historyScroll=control("ScrollBox",M.dialog.WidgetTree,"PvpChatHistoryScroll")
    M.historyScroll:AddChild(message);historySize:AddChild(M.historyScroll)
    box:AddChildToVerticalBox(historySize)
    M.edit=control("EditableText",M.dialog.WidgetTree,"PvpChatText")
    M.edit:SetHintText(FText("输入消息，按 Enter 发送"))
    M.edit:SetFont(message.Font)
    M.edit.ClearKeyboardFocusOnCommit=false
    box:AddChildToVerticalBox(M.edit)
    menu.bind(M.dialog.YesButton,submit)
    menu.bind(M.dialog.NoButton,M.close)
    if not valid(M.proxy) then
        local instance=StaticFindObject("/Script/Engine.Default__GameplayStatics"):GetGameInstance(pc)
        M.proxy=StaticConstructObject(StaticFindObject(aiPath),instance,FName("PvpChatInput_"..os.time()),0xC0)
    end
    if not valid(M.sendProxy) then
        local instance=StaticFindObject("/Script/Engine.Default__GameplayStatics"):GetGameInstance(pc)
        M.sendProxy=StaticConstructObject(StaticFindObject(aiPath),instance,FName("PvpChatSend_"..os.time()),0xC0)
        M.closeProxy=StaticConstructObject(StaticFindObject(aiPath),instance,FName("PvpChatClose_"..os.time()),0xC0)
    end
    M.edit.OnTextCommitted:Add(M.proxy,"K2_ActivateAbility")
    -- Text entry suspends UINav selection. Raw button presses remain usable
    -- without letting the menu controller consume characters or Enter.
    M.dialog.YesButton.NavButton.OnPressed:Add(M.sendProxy,"K2_ActivateAbility")
    M.dialog.NoButton.NavButton.OnPressed:Add(M.closeProxy,"K2_ActivateAbility")
    local g=StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(pc,StaticFindObject("/Script/Bacchus.BCS_MainGameSubsystem"))
    local parent=valid(g) and g.MainGameDirector.HandCardsWidget or nil
    local nav=pc:GetComponentByClass(StaticFindObject("/Script/UINavigation.UINavPCComponent"))
    if valid(nav) then
        M.nav=nav;M.previousNav=nav:GetActiveWidget()
        M.navAllowed={directional=nav:AllowsDirectionalInput(),select=nav:AllowsSelectInput(),back=nav:AllowsReturnInput(),section=nav:AllowsSectionInput()}
    end
    -- The hand may remain in the viewport with opacity zero during targets,
    -- drinking or rule choices. A child dialog would inherit that invisibility.
    if valid(parent) then M.parent=parent;parent:SetIsEnabled(false) end
    M.dialog:AddToPlayerScreen(1100)
    M.opened=true;M.inputMode=nil
    if valid(M.nav) then M.nav:SetAllowAllMenuInput(false);M.nav:SetActiveWidget(nil) end
    widgets():SetInputMode_UIOnlyEx(pc,M.edit,0,true);M.edit:SetKeyboardFocus()
    log("Opened native chat input")
end
local function ensure(pc)
    if valid(M.root) then return end
    -- A native UserWidget shell with a transparent root, not a modal overlay.
    local shell
    shell=create(shellPath,pc)
    local canvas=control("CanvasPanel",shell.WidgetTree,"PvpHudCanvas")
    shell:SetVisibility(4);canvas:SetVisibility(4)
    shell.WidgetTree.RootWidget=canvas
    local template=create(dialogPath,pc)
    M.label=control("TextBlock",shell.WidgetTree,"PvpTurnStatus")
    M.label:SetVisibility(3)
    M.label:SetFont(template.MessageText.Font)
    M.label:SetJustification(1)
    M.label:SetColorAndOpacity({SpecifiedColor={R=1,G=.82,B=.91,A=1},ColorUseRule=0})
    M.labelSlot=place(canvas,M.label,0,85,1100,55,.5)
    M.detail=control("TextBlock",shell.WidgetTree,"PvpDuelInfo")
    M.detail:SetVisibility(3)
    M.detail:SetFont(template.MessageText.Font)
    M.detail:SetJustification(1)
    M.detail:SetColorAndOpacity({SpecifiedColor={R=1,G=.95,B=.83,A=1},ColorUseRule=0})
    M.detail:SetShadowOffset({X=2,Y=2})
    place(canvas,M.detail,0,137,1050,55,.5)
    M.cueIcon=control("Image",shell.WidgetTree,"PvpActionIcon")
    M.cueIcon:SetVisibility(1)
    place(canvas,M.cueIcon,0,258,96,120,.5)
    M.cueText=control("TextBlock",shell.WidgetTree,"PvpActionName")
    M.cueText:SetFont(template.MessageText.Font)
    M.cueText:SetJustification(1)
    M.cueText:SetShadowOffset({X=2,Y=2})
    M.cueText:SetColorAndOpacity({SpecifiedColor={R=1,G=.78,B=.42,A=1},ColorUseRule=0})
    M.cueText:SetVisibility(1)
    place(canvas,M.cueText,0,196,500,54,.5)
    M.chatLine=control("TextBlock",shell.WidgetTree,"PvpDialogueChat")
    M.chatLine:SetVisibility(3)
    M.chatLine:SetFont(template.MessageText.Font)
    M.chatLine:SetJustification(1)
    M.chatLine:SetAutoWrapText(true)
    place(canvas,M.chatLine,0,25,980,65,.5)
    M.chatButton=widgets():Create(pc,template.YesButton:GetClass(),pc)
    menu.style(M.chatButton,template.YesButton,"聊天 [T]")
    local chatSlot=place(canvas,M.chatButton,-24,-24,180,42,1)
    chatSlot:SetAnchors({Minimum={X=1,Y=1},Maximum={X=1,Y=1}})
    chatSlot:SetAlignment({X=1,Y=1})
    menu.bind(M.chatButton,function()
        if M.offline then require("runtime").confirmLeave()
        elseif M.opened then M.close()
        else M.open() end
    end)
    M.cancelButton=widgets():Create(pc,template.YesButton:GetClass(),pc)
    menu.style(M.cancelButton,template.YesButton,"取消出牌")
    local undo=place(canvas,M.cancelButton,-24,-84,180,48,1)
    undo:SetAnchors({Minimum={X=1,Y=1},Maximum={X=1,Y=1}})
    undo:SetAlignment({X=1,Y=1})
    M.cancelButton:SetVisibility(1)
    menu.bind(M.cancelButton,function()
        if M.session and M.session.seat==2 then require("runtime").leaveWatch() else M.cancelTrick() end
    end)
    M.matchButton=widgets():Create(pc,template.YesButton:GetClass(),pc)
    menu.style(M.matchButton,template.YesButton,"对局操作")
    local slot=place(canvas,M.matchButton,24,-80,190,44,0)
    slot:SetAnchors({Minimum={X=0,Y=1},Maximum={X=0,Y=1}})
    slot:SetAlignment({X=0,Y=1})
    menu.bind(M.matchButton,function()
        local s=M.session
        local room=require("room")
        if not s or s.seat==2 or M.offline or M.opened or room.focus() then return end
        local function request(op)
            if M.session==s then send({type="control",op=op,room_id=s.roomId}) end
        end
        local mine=s.seat+1
        room.options(nil,{
            {s.paused and "继续对局" or s.pauseVotes[mine] and "撤回暂停" or s.pauseVotes[3-mine] and "同意暂停" or "申请暂停",
                function() request(s.paused and "resume" or "pause") end},
            {s.skipVotes[mine] and "取消跳过技能动画" or "同意跳过技能动画",function() request("skip") end},
            {"认输",function()
                room.message(nil,"确定认输吗？本局对方获胜。","确认认输","取消",function(yes)
                    if yes then request("surrender") end
                end)
            end},{"返回"}})
    end)
    M.adminButton=widgets():Create(pc,template.YesButton:GetClass(),pc)
    menu.style(M.adminButton,template.YesButton,"房主管理")
    local adminSlot=place(canvas,M.adminButton,24,-24,190,44,0)
    adminSlot:SetAnchors({Minimum={X=0,Y=1},Maximum={X=0,Y=1}})
    adminSlot:SetAlignment({X=0,Y=1})
    M.adminButton:SetVisibility(1)
    menu.bind(M.adminButton,function()
        if M.session and M.session.owner and not M.opened and not require("room").focus() then
            require("room").manage(nil)
        end
    end)
    template:RemoveFromParent()
    shell:AddToPlayerScreen(1070);M.root=shell
end
local function observerLabel(session,value)
    local left=(session.players[1]+1).."号"
    local right=(session.players[2]+1).."号"
    local prefix="观战 · 左 "..left.."  右 "..right
    if not value then return prefix.." · 正在入场" end
    if value.winner~=nil then
        return value.winner<0 and "本局平局" or (value.winner==0 and left or right).."获胜"
    end
    local action="等待动画"
    local player=value.actor==0 and left or right
    if value.settlement then action=require("settlement").label(value,2)
    elseif value.phase:find("ShuffleDrinks") then action="洗牌中"
    elseif value.actor>=0 then
        if value.discard then action=player.."弃牌"
        elseif value.drink_offer then action=player.."选酒组"
        elseif value.special_event then action=player.."处理事件"
        elseif value.normal_pick then
            local taken,remaining=0,0
            for _,cup in ipairs(value.glasses or {}) do
                if cup.selected_by==value.actor then taken=taken+1 end
                if cup.selected_by<0 and cup.on_board and not cup.hidden then remaining=remaining+1 end
            end
            action=player..(taken>0 and "选第 2 杯" or "选杯").." · 剩 "..remaining.." 杯"
        elseif value.phase:find("DrawCard") then action=player.."抽牌"
        elseif value.phase:find("SelectTrickCard") then action=player.."出牌中"
        else action=player.."操作" end
    end
    return prefix.." · 第"..(value.turn+1).."轮 · "..action
end
local function sender(session,item)
    if item.member==session.member then return "你：" end
    if session.party then return tostring(item.member+1).."号"..(item.seat==2 and "（观众）" or "").."：" end
    return "对方："
end
function M.resultLabel(session,winner,room)
    -- The verdict snapshot can precede the room's finished update. Until
    -- then ready still describes the two clicks that started this match.
    local ready=not session.party and room.phase=="finished" and room.ready or {}
    if ready[session.seat+1] then return "已准备，等待对方再来一局…" end
    if ready[2-session.seat] then return "对方已准备再来一局" end
    return winner<0 and "本局平局" or winner==session.seat and "本局胜利" or "本局失败"
end
function M.update(session,value,state,g,pc)
    M.session=session;ensure(pc)
    require("table_cues").update(M,session,value)
    if state.room then
        session.owner=state.room.owner
        M.muted=state.room.muted
        if session.lastOwner~=nil and state.room.owner_id~=session.lastOwner then
            session.ownerNoticeUntil=os.clock()+4
        end
        session.lastOwner=state.room.owner_id
    end
    M.adminButton:SetVisibility(session.owner and not M.opened and not (value and value.winner~=nil) and 0 or 1)
    if M.opened and valid(M.edit) then
        M.edit:SetIsEnabled(not M.muted)
        M.dialog.YesButton:SetIsEnabled(not M.muted)
        M.dialog.YesButton:SetText(FText(M.muted and "已禁言" or "发送"))
    end
    require("dialogue_skip").tick(pc)
    local connected=state.room and state.room.connected[1] and state.room.connected[2]
    M.offline=not connected
    if M.matchButton and valid(M.matchButton) then
        M.matchButton:SetVisibility(connected and session.seat<2 and not M.opened and not (value and value.winner~=nil) and 0 or 1)
    end
    local cancel=connected and session.seat==1 and value and value.can_cancel and not M.opened
    local watching=session.seat==2 and not session.owner and connected and not M.opened and value and value.winner==nil
    if watching then M.cancelButton:SetText(FText("退出观战")) end
    M.cancelButton:SetVisibility((cancel or watching) and 0 or 1)
    local first=session.firstPlayer==session.seat and "你先手，对方后手" or "对方先手，你后手"
    if not M.started then M.started=os.clock() end
    local label,hints
    if not connected then label="对方已断线，等待重新连接…"
    elseif session.paused then label="双方已暂停 · 对局操作可继续"
    elseif session.seat==2 then label=observerLabel(session,value)
    elseif value and value.winner~=nil then
        label=M.resultLabel(session,value.winner,state.room)
    elseif os.clock()-M.started<4 and not (value and value.special_event) then
        label=(session.series and session.series.game>1 and "本局轮换 · " or "开局抽签 · ")..first
    elseif value then
        local choosing=value.normal_pick or value.phase:find("SelectGlass") or value.phase=="glass"
        local active=value.actor==session.seat
        label=active and (choosing and "该你选择酒杯" or "轮到你操作") or (choosing and "另一名玩家正在选择酒杯…" or "等待另一名玩家操作…")
        if choosing and active then
            local selected=0
            for _,cup in ipairs(value.glasses or {}) do if cup.selected_by==session.seat then selected=selected+1 end end
            if selected>0 then label="该你选择第 "..(selected+1).." 杯酒" end
        end
        if value.selecting and not choosing then label=active and "该你选择技能目标" or "另一名玩家正在选择技能目标…" end
        if value.discard then
            label=active and string.format("请选择要弃掉的手牌  %d / %d",#value.discard_selected,value.discard_required) or "对方正在弃牌…"
        elseif require("interaction").handVisible(value,session.seat) then
            local total,available,sealed,reasons=require("runtime").handCounts(g,value)
            hints=reasons
            label=string.format("可出牌 %d / %d",available,total)
            if sealed>0 then label=label.." · 封印 "..sealed end
            if (value.trick_cost or 0)>0 then
                local money=require("contexts").session.original.CurrentCoins
                label=string.format("金币 %d · 每张消耗 %d · %s",money,value.trick_cost,money<value.trick_cost and "余额不足" or label)
            elseif available==0 then label="无可用牌" end
        end
        if value.phase:find("SelectTrickCard") and not value.discard and not value.selecting and value.actor>=0 then
            if active then
                local used=value.card_uses and value.card_uses[session.seat+1] or 0
                local hint=value.passes==1 and "对决进入选杯" or "对决跳过"
                local limit=session.config and session.config.play_limit or 2
                label=string.format("已出 %d/%s · %s · %s",used,limit==0 and "不限" or tostring(limit),label,hint)
            else label="对方正在出牌" end
        end
        if value.phase:find("DrawCard") and not value.discard then label=active and "你正在抽牌" or "对方正在抽牌" end
        if value.special_event then
            local kind=value.special_event.kind
            label=kind=="coin_result" and "掷硬币结果" or active and (kind=="coin" and "该你点击硬币" or "该你选择事件选项") or "另一名玩家正在处理特殊事件…"
            if kind=="bonus" then label=active and "选择本轮秘牌 · 目标按洗牌后的杯位" or "对方正在选择秘牌…" end
            if value.drink_offer then label=active and "请选择本轮酒组" or "对方正在选择酒组…" end
            if value.phase:find("SuggestChangeRules") then label=active and "请选择本轮规则" or "对方正在选择规则…" end
            if active and value.choice_balance then label=label.." · 金币 "..value.choice_balance end
        end
        if value.actor<0 then
            label=value.skill_visual and "技能动画播放中" or value.skill_busy and "正在结算技能…" or "等待对局动画…"
            if value.special_event and value.special_event.kind=="coin_result" then label="掷硬币结果" end
        end
        if value.phase:find("ShuffleDrinks") then label="正在洗牌…" end
        if value.phase:find("Cheer") or value.phase:find("DrinkResult") or value.phase:find("SelectedGlassBoth") then
            label=require("settlement").label(value,session.seat)
        end
        label="第 "..tostring((value.turn or 0)+1).." 轮 · "..label
    else label="等待牌桌同步…" end
    if connected and session.ownerNoticeUntil and os.clock()<session.ownerNoticeUntil and value and value.winner==nil then
        label=(session.owner and "你已成为房主" or (session.lastOwner+1).."号已成为房主").." · "..label
    end
    local info={}
    local moves=value and value.moves or {}
    local move=moves[#moves]
    if connected and value and value.winner==nil and not value.settlement and not value.special_event then
        if session.series and session.winsNeeded>1 then
            local s=session.series
            local left=session.seat==1 and 2 or 1
            info[#info+1]=string.format("第%d局 %d∶%d",s.game,s.score[left],s.score[3-left])
        end
        if session.series and session.series.overtime then info[#info+1]="加时赛 · 禁用手牌" end
        if value.phase:find("SelectTrickCard") then
            local who=session.seat==2 and (session.players[value.cup_first+1]+1).."号" or value.cup_first==session.seat and "你" or "对方"
            info[#info+1]=who.."先选杯"
            if move and move.turn==value.turn then info[#info+1]="上一步 "..duel.describe(move,session) end
        end
    end
    if connected and value and value.winner==nil then
        if value.seconds then label=label..string.format("  ·  %d 秒",value.seconds) end
        if hints and hints~="" then info={hints} end
        if value.automatic then
            local who=session.seat==2 and (session.players[value.automatic+1]+1).."号" or value.automatic==session.seat and "你" or "对方"
            info={who.."操作超时，已自动处理"}
        end
    end
    if connected and not session.paused and value and value.party_info and value.party_info~=""
        and not value.settlement and not value.automatic and value.winner==nil and (not hints or hints=="") then
        info={value.party_info}
    end
    if session.seat<2 and connected and not session.paused and value and value.winner==nil then
        local mine=session.seat+1
        local pause=session.pauseVotes or {}
        local skip=session.skipVotes or {}
        if pause[mine] or pause[3-mine] then
            info={pause[mine] and "等待对方同意暂停" or "对方申请暂停 · 请点对局操作"}
        elseif skip[3-mine] and not skip[mine] then info={"对方申请跳过技能动画 · 请点对局操作"} end
    end
    if connected and value and value.forced then label=label.." · 强制干杯" end
    local detail=table.concat(info,"  ·  ")
    if M.lastDetail~=detail then M.detail:SetText(FText(detail));M.lastDetail=detail end
    local placement=value and value.settlement and "score" or value and value.drink_offer and "offer" or "turn"
    if M.placement~=placement then
        M.placement=placement
        local anchor=placement=="turn" and 0 or 1
        M.labelSlot:SetAnchors({Minimum={X=.5,Y=anchor},Maximum={X=.5,Y=anchor}})
        M.labelSlot:SetPosition({X=0,Y=placement=="score" and -122 or placement=="offer" and -105 or 85})
        M.label:SetShadowOffset({X=2,Y=2})
        M.label:SetShadowColorAndOpacity({R=.04,G=.01,B=.03,A=.95})
    end
    -- The replica's default "选吧" stays on screen even outside selection.
    for _,view in ipairs(FindAllOf("WB_MainGame_C") or {}) do
        if view:IsInViewport() and valid(view.SelectGlassGuide) then
            view.SelectGlassGuide:SetRenderOpacity(0)
        end
    end
    if M.lastLabel~=label then M.label:SetText(FText(label));M.lastLabel=label end
    for _,widget in ipairs(FindAllOf("BCS_DialogueTextWidget") or {}) do
        if not widget:GetFName():ToString():match("^Default__") then
            if not M.chatFont and valid(widget.TextBlock_1Line) then
                M.chatLine:SetFont(widget.TextBlock_1Line.Font);M.chatFont=true
            end
            widget:SetRenderOpacity(0)
        end
    end
    -- Movie sound belongs to the opponent's speech; normal music and glass SFX
    -- use separate audio components and retain their normal volumes.
    for _,component in ipairs(FindAllOf("MediaSoundComponent") or {}) do
        if not component:GetFName():ToString():match("^Default__") then component:SetVolumeMultiplier(0) end
    end
    local history=state.room and state.room.chat or {}
    local latest=history[#history]
    if latest and latest.room_id==session.roomId and M.latestId~=latest.id then
        M.latestId=latest.id
        M.chatLine:SetText(FText(sender(session,latest)..preview(latest.text,80)))
    end
    local historyKey=tostring(latest and latest.id)..":"..tostring(value and value.sequence)

    if M.opened and valid(M.dialog) and M.historyKey~=historyKey then
        local lines={}
        if move then
            lines[1]="最近出牌"
            for _,entry in ipairs(moves) do
                lines[#lines+1]=string.format("第%d轮   %s",entry.turn+1,duel.describe(entry,session))
            end
        end
        lines[#lines+1]="聊天 · Enter 发送 · 最多256字"
        for i=math.max(1,#history-7),#history do
            local item=history[i]
            if item.room_id==session.roomId then lines[#lines+1]=sender(session,item)..item.text end
        end
        M.dialog:SetMessage(FText(table.concat(lines,"\n")));M.historyKey=historyKey
        if valid(M.historyScroll) then M.historyScroll:ScrollToEnd() end
        M.readId=latest and latest.id or 0
    end
    local unread=latest and latest.id>(M.readId or 0) and not M.opened
    local buttonLabel=M.offline and "离开对局" or M.muted and "已禁言 [T]" or unread and "新消息 · 聊天 [T]" or "聊天 [T]"
    if M.buttonLabel~=buttonLabel then M.chatButton:SetText(FText(buttonLabel));M.buttonLabel=buttonLabel end
    local enabled=connected and value and value.actor==session.seat and value.winner==nil and os.clock()>=(M.inputGraceUntil or 0)
    -- SetInputMode/Slate focus can activate an occluded game window. Background
    -- clients keep projecting state without stealing the other player's input.
    if not (value and value.winner~=nil) and require("room").focus() then M.inputMode=nil;return end
    if not state.game_focused or session.exitPrompt then
        M.refocus=not state.game_focused and not session.exitPrompt
        M.inputMode=nil;return
    end
    if M.opened and not M.muted and valid(M.edit) and not M.edit:HasKeyboardFocus() then M.edit:SetKeyboardFocus() end
    local mode=M.opened and "chat" or value and value.winner~=nil and "result" or enabled and value.special_event and "event" or enabled and "play" or "wait"
    local eventId=value and value.special_event and value.special_event.id
    local focus
    if mode=="event" then focus=require("events").focus(session.seat)
    elseif mode=="play" and value and not value.normal_pick and not value.selecting then focus=session.seat==0 and g.MainGameDirector.HandCardsWidget or require("runtime").hand end
    local navKey=valid(focus) and focus:GetAddress() or 0
    if mode~=M.inputMode or mode=="event" and eventId~=M.inputEvent or navKey~=M.inputNavKey then
        -- Restoring a window must not discard the click that gave it focus.
        local flush=not M.refocus
        M.refocus=nil
        if mode=="event" or mode=="play" or mode=="wait" then
            local nav=pc:GetComponentByClass(StaticFindObject("/Script/UINavigation.UINavPCComponent"))
            if valid(nav) then
                nav:SetAllowAllMenuInput(true)
                nav:SetActiveWidget(valid(focus) and focus:IsA("/Script/UINavigation.UINavWidget") and focus or nil)
            end
        end
        if mode=="chat" then widgets():SetInputMode_UIOnlyEx(pc,M.edit,0,true)
        elseif mode=="result" then widgets():SetInputMode_UIOnlyEx(pc,require("room").focus(),0,true)
        elseif mode=="event" then widgets():SetInputMode_GameAndUIEx(pc,focus,0,false,flush)
        elseif mode=="wait" then widgets():SetInputMode_GameAndUIEx(pc,M.chatButton,0,false,true)
        else
            widgets():SetInputMode_GameAndUIEx(pc,nil,0,false,flush)
            if value and (value.normal_pick or value.selecting) then widgets():SetFocusToGameViewport() end
        end
        M.inputMode=mode;M.inputEvent=eventId;M.inputNavKey=navKey
    end
end
function M.reset()
    M.cue=nil;M.cueText=nil;M.cueIcon=nil
    M.matchButton=nil;M.adminButton=nil;M.muted=false
    M.refocus=nil
    M.close()
    M.offline=false
    M.placement=nil;M.labelSlot=nil;M.detail=nil;M.lastDetail=nil
    if valid(M.root) then M.root:RemoveFromParent() end
    M.root=nil;M.label=nil;M.chatLine=nil;M.chatButton=nil;M.session=nil;M.started=nil;M.lastLabel=nil;M.readId=0;M.buttonLabel=nil;M.latestId=nil;M.chatFont=nil
end
function M.activation(object)
    if M.opened and valid(M.closeProxy) and object:GetAddress()==M.closeProxy:GetAddress() then
        ExecuteInGameThreadWithDelay(1,M.close);return true
    end
    if M.opened and valid(M.sendProxy) and object:GetAddress()==M.sendProxy:GetAddress() then
        ExecuteInGameThreadWithDelay(1,submit);return true
    end
    if M.opened and valid(M.proxy) and object:GetAddress()==M.proxy:GetAddress() then
        if valid(M.edit) and M.edit:HasKeyboardFocus() then submit() end
        return true
    end
end
function M.inspect()
    return {opened=M.opened,admin=valid(M.adminButton) and M.adminButton:IsVisible() or false,muted=M.muted,turn_text=valid(M.label) and text(M.label:GetText()) or "",
        chat_text=valid(M.chatLine) and text(M.chatLine:GetText()) or "",
        input_text=valid(M.edit) and text(M.edit:GetText()) or ""}
end
function M.acceptanceCommit(value)
    assert(M.opened and valid(M.edit),"聊天输入框尚未打开")
    M.edit:SetText(FText(value))
    -- The real Send button callback also works in a background test window.
    local binding=menu.callbacks[M.dialog.YesButton:GetAddress()]
    assert(binding,"发送按钮尚未绑定");binding.callback()
end
function M.setup(logger,request)
    log=logger;send=request
    RegisterKeyBind(Key.T,function() ExecuteInGameThread(function()
        local state=require("lobby").read()
        if not state or not state.game_focused then return end
        if M.offline then require("runtime").confirmLeave();return end
        local ok,err=pcall(M.open);if not ok then log("Chat error: "..tostring(err)) end
    end) end)
end
return M
