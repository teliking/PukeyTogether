"""Regression checks for native event dispatch and stale/reserved cup clicks."""
from pathlib import Path
import unittest
from lupa.lua54 import LuaRuntime,LuaError

SCRIPTS=Path(__file__).resolve().parents[1]/'mod/PukeyPvp/Scripts'
class NativeLuaTests(unittest.TestCase):
    def setUp(self):
        self.lua=LuaRuntime()
        self.lua.globals().scripts=str(SCRIPTS).replace('\\','/')
        self.lua.execute('package.path=scripts.."/?.lua;"..package.path')
    def test_initiative_round_rotation_and_temporary_reversal(self):
        self.lua.execute('''
            local d=require("duel")
            for opening=0,1 do
                for turn=0,11 do
                    local first=d.first(opening,turn)
                    assert(first==(turn%2==0 and opening or 1-opening))
                    assert(d.first(opening,turn,true)==1-first)
                    assert(d.new(opening,turn).seat==2-first)
                end
            end
        ''')

    def test_alternating_cards_reset_passes_and_skip_exhausted_hands(self):
        self.lua.execute('''
            local m=require("duel")
            for opening=0,1 do
                local d=m.new(opening,0)
                local a=d.seat;local b=3-a
                assert(m.finish(d)==b and d.passes==1)
                m.commit(d,1);m.commit(d,5)
                assert(m.finish(d)==a and d.passes==0 and d.used[b]==1)
                m.commit(d,8);assert(m.finish(d)==b)
                m.commit(d,4);assert(m.finish(d)==a and d.closed[b])
                m.commit(d,10);assert(not m.finish(d) and d.done and d.used[a]==2)
                d=m.new(opening,0)
                assert(m.finish(d)==b and not m.finish(d) and d.done)
                for _,forced in ipairs({2,5,6}) do
                    d=m.new(opening,0);m.commit(d,forced)
                    assert(m.finish(d)==b and d.closed[a])
                    m.commit(d,1);assert(m.finish(d)==b)
                    assert(not m.finish(d) and d.done)
                end
            end
        ''')

    def test_round_log_is_bounded_and_does_not_include_cancelled_targets(self):
        self.lua.execute('''
            local m=require("duel")
            local history={}
            for turn=0,20 do
                local d=m.new(0,turn,history)
                m.commit(d,1)
                assert(m.locked(d));m.cancel(d);assert(not m.locked(d))
                m.finish(d)
                m.commit(d,4);m.finish(d)
            end
            assert(#history==24 and history[23].card==0 and history[24].card==4)
            assert(m.describe(history[24],{seat=0})=="你 · 恶魔的祝福")
            assert(m.describe(history[23],{seat=2,players={2,3}})=="4号 · 跳过")
        ''')

    def test_pick_queue_balanced_for_all_quotas(self):
        self.lua.execute('''
            local m=require("duel")
            for a=0,2 do for b=0,2 do for first=1,2 do
                local counts={0,0};local need={a,b};local last
                for i=1,a+b do
                    local seat=assert(m.nextPick(first,counts,need))
                    if counts[1]<a and counts[2]<b then
                        assert(seat==(last and 3-last or first))
                    end
                    counts[seat]=counts[seat]+1;last=seat
                end
                assert(counts[1]==a and counts[2]==b and not m.nextPick(first,counts,need))
            end end end
        ''')

    def test_simultaneous_bust_uses_personal_limits(self):
        self.lua.execute('''
            local d=require("duel")
            local a={AlcoholMax=15,AlcoholCurrent=17}
            local b={AlcoholMax=19,AlcoholCurrent=20}
            assert(d.bust(a,b)==1 and d.bust(b,a)==0)
            b.AlcoholCurrent=21;assert(d.bust(a,b)==-1)
        ''')

    def test_direct_address_handles_ime_and_default_port(self):
        normalize=self.lua.eval('require("room").serverAddress')
        self.assertEqual(normalize(" 127.0.0.1： 38172 "),"127.0.0.1:38172")
        self.assertEqual(normalize("192。168。1。2"),"192.168.1.2:38172")
        self.assertEqual(normalize("[::1]:1234"),"[::1]:1234")
        self.assertEqual(normalize(""),"")

    def test_all_native_scripts_compile(self):
        for path in SCRIPTS.glob('*.lua'):self.lua.compile(path.read_text(encoding='utf8'),name=path.name)
    def test_expiry_tracks_instances_and_does_not_age_fresh_draws(self):
        self.lua.execute('''
            local effects=require("seat_effects")
            local session,removed={},{}
            local guest={RemoveCurrentSkillItem=function(_,item)removed[#removed+1]=item end}
            local function card(address)
                return {SkillItemID=201,bAutoRemove=true,AutoRemoveRemainTurn=2,
                    GetAddress=function()return address end}
            end
            local first,replacement,discarded=card(1),card(2),card(3)
            effects.beforeDrinks(session,0,{first,discarded})
            effects.beforeDraw(session,guest,{first,replacement})
            assert(first.AutoRemoveRemainTurn==1 and replacement.AutoRemoveRemainTurn==2)
            effects.beforeDrinks(session,0,{first,replacement})
            effects.beforeDraw(session,guest,{first,replacement})
            assert(#removed==0)
            effects.beforeDrinks(session,1,{first,replacement})
            replacement.AutoRemoveRemainTurn=1
            effects.beforeDraw(session,guest,{first,replacement})
            assert(#removed==1 and removed[1]==first and replacement.AutoRemoveRemainTurn==1)
        ''')
    def test_guest_hand_rules_run_once_per_round_and_reset_on_rematch(self):
        self.lua.execute('''
            local rules=require("rules")
            local calls={}
            rules.capture=function(g)return {skills=g.skills} end
            StaticFindObject=function(path)
                return {
                    name=path,
                    IsValid=function()return true end,
                    GiveAbilityAndActivateOnceWithEventData=function(_,asc,ability)
                        assert(asc=="battle")
                        calls[#calls+1]=ability.name
                    end
                }
            end
            local g={CurrentTurn=0,MainGameDirector={AbilitySystem="battle"},skills={7,15,7,1,19}}
            rules.applyGuestHand(g)
            rules.applyGuestHand(g)
            assert(#calls==2 and calls[1]:find("ChangeAllTricks") and calls[2]:find("Hangover"))
            g.CurrentTurn=1
            g.skills={12,18}
            rules.applyGuestHand(g)
            assert(#calls==4 and calls[3]:find("LockRandom") and calls[4]:find("SealRandom"))
            rules.reset()
            rules.applyGuestHand(g)
            assert(#calls==6)
        ''')
    def test_public_chooser_rotation_and_per_player_coin_debits(self):
        self.lua.execute('''
            local choices=require("choices")
            local deck="GA_MainGameState_PlayDrinkToBoard_C"
            local rules="GA_MainGameState_SuggestChangeRules_C"
            local s={firstPlayer=1}
            local live={CurrentCoins=100}
            local other={CurrentCoins=80}
            local progress={original=live,seats={{},other},active=1}
            assert(choices.open(s,progress,deck,0)==1 and live.CurrentCoins==80)
            live.CurrentCoins=60
            assert(choices.open(s,progress,deck,0)==1 and other.CurrentCoins==60)
            live.CurrentCoins=85
            choices.sync(s)
            choices.sync(s)
            choices.close(s)
            assert(live.CurrentCoins==125 and other.CurrentCoins==85)
            assert(choices.open(s,progress,rules,0)==0)
            live.CurrentCoins=110
            choices.close(s)
            assert(choices.open(s,progress,deck,1)==0)
            live.CurrentCoins=123
            choices.close(s)
            assert(live.CurrentCoins==123 and other.CurrentCoins==98)
            assert(choices.open(s,progress,rules,3)==1)
            live.CurrentCoins=10
            choices.close(s)
            assert(live.CurrentCoins==123 and other.CurrentCoins==10)
            assert(choices.open(s,progress,"GA_MainGameState_SelectTrickCard_C",4)==nil)
        ''')
    def test_equal_price_reroll_reopens_reused_native_widget_once(self):
        self.lua.execute('''
            local e=require("events")
            local view={Text_Left="reroll",Text_Right="accept",UseMoney=true,
                UseMoneyCount=0,UseMoneyCountRight=0,UseMoneyRight=false,
                IsValid=function() return true end,IsInViewport=function() return true end,
                SetIsEnabled=function(_,enabled) assert(not enabled) end,GetAddress=function() return 7 end}
            FindAllOf=function(name) if name=="WB_Choise_C" then return {view} end end
            local ga={IsValid=view.IsValid,RerollCount=0,RerollCost=0}
            local chooser=function()return 1 end
            local old=e.capture(0,chooser,ga)
            e.source.consumed=true
            assert(e.capture(0,chooser,ga).actor==-1)
            ga.RerollCount=1
            local fresh=e.capture(0,chooser,ga)
            assert(fresh.id~=old.id and fresh.actor==1 and fresh.cost==0)
            assert(e.capture(0,chooser,ga).id==fresh.id)
            assert(not pcall(e.apply,{event_id=old.id,choice=0}))
        ''')
    def test_skill_target_confirmation_does_not_reserve_a_cup(self):
        self.lua.execute('''
            local b=require("board");local picked,confirmed=0,0
            local cup={Select=function(_,selector)if selector then picked=picked+1 else confirmed=confirmed+1 end end}
            local selection={SetSelectedActor=function(_,c)assert(c==cup)end,
                OnSelectedActorConfirmed={Broadcast=function(_,c)assert(c==cup);confirmed=confirmed+1 end}}
            b.confirmTarget(selection,cup,false,{})
            assert(picked==0 and confirmed==1)
            b.confirmTarget(selection,cup,true,{})
            assert(picked==1 and confirmed==1)
        ''')
    def test_rule_projection_uses_asset_identity_and_single_rule_fallback(self):
        self.lua.execute('''
            local r=require("rules")
            local asset={SkillItemID=999,IsValid=function()return true end,
                GetFName=function()return {ToString=function()return "DA_FamSkillItem_0018" end}end}
            local g={CurrentFamSkills={},CurrentFamSkill=asset,FamRuleGauge=2,GetFamRuleGaugeMax=function()return 3 end}
            local value=r.capture(g)
            assert(value.skills[1]==18 and value.gauge==2 and value.maximum==3)
        ''')
    def test_opponent_drink_uses_both_pre_settlement_values_without_mutating_asset(self):
        self.lua.execute('''
            local original={bAlcoholFollowsBartender=true,Alcohol=1}
            local function actor(address,alcohol)return {GetAddress=function()return address end,DrinkerStatus={AlcoholCurrent=alcohol},IsValid=function()return true end}end
            local host=actor(1,3);local guest=actor(2,8)
            local function cup(owner)return {SelectedBy=owner,DrinkData=original,IsValid=function()return true end,["Update Text"]=function()end}end
            local a,b=cup(host),cup(guest)
            local game={Player=host,Bartender=guest,MakeDuplicatedDrinkDataAsset=function(_,data)local copy={};for k,v in pairs(data)do copy[k]=v end;return copy end}
            require("rules").prepareSettlement(game,{a,b})
            assert(a.DrinkData.Alcohol==8 and b.DrinkData.Alcohol==3)
            assert(not a.DrinkData.bAlcoholFollowsBartender and not b.DrinkData.bAlcoholFollowsBartender)
            assert(original.Alcohol==1 and original.bAlcoholFollowsBartender)
        ''')
    def test_special_event_rejects_stale_dialogue_and_invalid_coin_frames(self):
        self.lua.execute('''
            local e=require("events");local pressed=0
            local nextInput=0;FindFirstOf=function()return {} end;FName=function(v)return v end
            local global={SendGameplayEventToAll=function(_,tag)assert(tag.TagName=="Bacchus.Input.Next");nextInput=nextInput+1 end}
            StaticFindObject=function()return {GetWorldSubsystem=function()return global end}end
            local view={IsValid=function()return true end,IsInViewport=function()return true end,
                WB_PaperFlipbook_C_0={Counter=4}}
            view["BndEvt__WB_CoinFlip_Button_24_K2Node_ComponentBoundEvent_0_OnButtonPressedEvent__DelegateSignature"]=function()pressed=pressed+1 end
            e.source={view=view,id="event-current",data={kind="coin",frames=24}}
            assert(not pcall(e.apply,{event_id="previous",choice=0,frame=2}))
            assert(not pcall(e.apply,{event_id="event-current",choice=0,frame=25}))
            assert(not pcall(e.apply,{event_id="event-current",choice=1,frame=2}))
            assert(pressed==0 and view.WB_PaperFlipbook_C_0.Counter==4)
            e.apply({event_id="event-current",choice=0,frame=24})
            assert(pressed==1 and nextInput==1 and view.WB_PaperFlipbook_C_0.Counter==24)
            assert(not pcall(e.apply,{event_id="event-current",choice=0,frame=2}))
        ''')
    def test_combo_rule_offer_captures_both_original_widgets(self):
        self.lua.execute('''
            package.loaded.native_text={string=function(v)return v end}
            local pair={IsValid=function()return true end,IsInViewport=function()return true end,
                GetAddress=function()return 50 end,SetIsEnabled=function()end,
                Text_Left="更改",Text_Right="接受",UseMoney=true,UseMoneyCount=140,
                UseMoneyRight=false,UseMoneyCountRight=0}
            local function proposal(id)
                local asset={IsValid=function()return true end,
                    GetFName=function()return {ToString=function()return string.format("DA_FamSkillItem_%04d",id)end}end}
                return {IsValid=function()return true end,IsInViewport=function()return true end,
                    GetPropertyValue=function()return asset end}
            end
            FindAllOf=function(name)
                if name=="WB_Choise_C" then return {pair} end
                if name=="WB_MainGame_SuggestFamRule_C" then return {proposal(8),proposal(1)} end
                return {}
            end
            local e=require("events");local value=e.capture(0)
            assert(#value.proposals==2 and value.proposals[1]==8 and value.proposals[2]==1)
            assert(value.labels[2]=="接受" and value.actor==0)
            assert(e.capture(0).id==value.id)
        ''')
    def test_partner_rule_does_not_depend_on_the_generic_dialog_class(self):
        self.lua.execute('''
            package.loaded.native_text={string=function(v)return v end}
            local pair={IsValid=function()return true end,IsInViewport=function()return true end,
                GetAddress=function()return 51 end,SetIsEnabled=function()end,
                Text_Left="更改",Text_Right="接受",UseMoney=false,UseMoneyCount=0,
                UseMoneyRight=false,UseMoneyCountRight=0}
            local asset={IsValid=function()return true end,GetFName=function()return {ToString=function()return "DA_FamSkillItem_0019" end}end}
            local main={IsValid=function()return true end,IsInViewport=function()return true end,GetPropertyValue=function()return asset end}
            FindAllOf=function(name)
                if name=="WB_Choise_C" then return {pair} end
                if name=="WB_MainGame_SuggestFamRule_C" then return {main} end
                return {}
            end
            FindFirstOf=function()return {}end
            StaticFindObject=function()return {GetSuggestedFamSkillPartnerID=function()return 8 end}end
            local value=require("events").capture(0)
            assert(#value.proposals==2 and value.proposals[1]==19 and value.proposals[2]==8)
        ''')
    def test_adapter_restores_once_before_allowing_travel(self):
        self.lua.execute('''
            local requests={};local completed=0
            package.loaded.lobby={request=function(c)requests[#requests+1]=c end}
            local f={IsValid=function()return true end,GetAddress=function()return 0x123456 end}
            StaticFindObject=function()return f end
            local b=require("bytecode")
            b.pause("/Game/Bacchus/Gameplay/Character/Fam/Ability/GA_Fam_SelectGlass.GA_Fam_SelectGlass_C:K2_ActivateAbility",18)
            b.restoreAll(function()completed=completed+1 end)
            b.restoreAll(function()completed=completed+1 end)
            assert(#requests==2 and completed==0)
            b.poll({events={{event="adapter_ready",request_id=requests[2].request_id}}})
            assert(completed==2)
        ''')
    def test_reordered_and_reserved_cups_keep_their_identity(self):
        self.lua.execute('''
            local b=require("board");b.reset()
            assert(b.id("left")=="cup-1");assert(b.id("right")=="cup-2")
            b.observe("initial")
            local rows={{cup_id="cup-2",selected_by=0,selectable=true},{cup_id="cup-1",selected_by=-1,selectable=true}}
            assert(b.resolve(rows,"cup-1",1,true)==2)
            assert(not pcall(b.resolve,rows,"cup-2",1,true))
            -- A native skill may legitimately target a reserved cup.
            assert(b.resolve(rows,"cup-2",1,false)==1)
            b.observe("changed")
            -- Cosmetic movement/knowledge updates do not invalidate a free cup.
            assert(b.resolve(rows,"cup-1",1,true)==2)
            assert(not pcall(b.resolve,rows,"cup-1",3,true))
            assert(not pcall(b.resolve,rows,"removed",2,true))
        ''')
    def test_native_hand_cannot_cover_skill_targets_or_drinking_cups(self):
        self.lua.execute('''
            local i=require("interaction")
            assert(i.handVisible({actor=0,phase="GA_MainGameState_SelectTrickCard_C"},0))
            assert(not i.handVisible({actor=0,phase="GA_MainGameState_SelectTrickCard_C"},1))
            for _,field in ipairs({"normal_pick","selecting","skill_busy","skill_visual","special_event"}) do
                local v={actor=0,phase="GA_MainGameState_SelectTrickCard_C"};v[field]=true
                assert(not i.handVisible(v,0))
            end
            assert(not i.handVisible({actor=0,phase="GA_MainGameState_SelectGlassPlayer_C"},0))
            assert(i.handVisible({actor=1,phase="GA_MainGameState_DrawCard_C",discard=true},1))
            assert(not i.handVisible({actor=1,phase="GA_MainGameState_SelectTrickCard_C",watching=true},1))
            assert(not i.holdVisible({actor=1,normal_pick=true,glasses={{selected_by=1}}},1))
            assert(i.holdVisible({actor=0,normal_pick=true,glasses={{selected_by=1}}},1))
        ''')
    def test_breakthrough_skips_its_caster_and_preserves_original_host_path(self):
        self.lua.execute('''
            local e=require("seat_effects");local cleared=0
            local clear=function()cleared=cleared+1 end
            e.reset();e.noteBreak(2);e.finishBreak(true,clear)
            assert(e.skipped[2] and not e.skipped[1] and cleared==1)
            e.reset();e.noteBreak(1);e.finishBreak(true,clear)
            assert(e.skipped[1] and not e.skipped[2] and cleared==1)
            e.reset();e.noteBreak(2);e.finishBreak(false,clear)
            assert(not e.skipped[1] and not e.skipped[2] and cleared==1)
        ''')
    def test_pick_survives_native_glass_actor_cleanup(self):
        self.lua.execute('''
            local turns=require("turns")
            turns.picked={true,true};turns.roundGlasses={}
            assert(turns.hasPicked(1) and turns.hasPicked(2))
            turns.picked={false,false}
            require("seat_effects").skipped={false,true}
            assert(turns.hasPicked(2))
            turns.picked={false,false};turns.pickCounts={0,0};turns.pickOwners={}
            local cup={GetAddress=function()return 42 end}
            local pick="GA_MainGameState_SelectGlassPlayer_C"
            turns.recordPick(cup,1,pick);turns.recordPick(cup,1,pick)
            assert(turns.pickCounts[1]==1)
            turns.recordPick({GetAddress=function()return 43 end},1,pick)
            assert(turns.pickCounts[1]==2)
            assert(turns.selectionsComplete()) -- second player skipped
            require("seat_effects").skipped={false,false}
            assert(not turns.selectionsComplete())
            turns.pickCounts={1,1};turns.hostDouble=true
            assert(not turns.selectionsComplete())
            turns.pickCounts[1]=2;assert(turns.selectionsComplete())
        ''')
    def test_double_and_break_must_leave_a_legal_set_of_picks(self):
        self.lua.execute('''
            local t=require("turns")
            local e=require("seat_effects")
            assert(t.cardFits(2,2,3) and t.cardFits(5,2,3))
            t.hostDouble=true
            assert(not t.cardFits(2,2,3) and not t.cardFits(5,2,3))
            assert(t.cardFits(6,2,3) and t.cardFits(2,2,4))
            t.hostDouble=false
            e.skipped[1]=true
            assert(t.cardFits(2,2,2))
            assert(not t.cardFits(6,2,2) and not t.cardFits(5,2,2))
        ''')
    def test_replica_click_ignores_a_removed_or_obscured_target(self):
        self.lua.execute('''
            local i=require("interaction")
            local v={actor=1,selecting=true}
            local cup={selected_by=-1,selectable=true,on_board=true}
            assert(i.canPick(v,cup))
            v.watching=true;assert(not i.canPick(v,cup));v.watching=nil
            cup.on_board=false;assert(not i.canPick(v,cup))
            cup.on_board=true;cup.hidden=true;assert(not i.canPick(v,cup))
            cup.hidden=false;cup.selected_by=0;assert(not i.canPick(v,cup))
            cup.selected_by=-1;v.special_event={};assert(not i.canPick(v,cup))
            v.special_event=nil;v.actor=0;assert(not i.canPick(v,cup))
        ''')
    def test_settlement_reveals_only_announced_drinks_and_uses_actual_delta(self):
        self.lua.execute('''
            local s=require("settlement")
            local g={CurrentTurn=2,Player={DrinkerStatus={AlcoholCurrent=5}},
                Bartender={DrinkerStatus={AlcoholCurrent=1}}}
            s.begin(g,{1,0})
            local view={IsValid=function()return true end,
                GetClass=function()return {GetFName=function()return {ToString=function()return "WB_MainGame_DrinkResult_C" end}end}end,
                GetPropertyValue=function()return {{IsValid=function()return true end,DrinkID=30,ResultAlcohol=-3}}end}
            assert(not s.capture(2).host.drinks and not s.capture(3))
            s.reveal(view,"host")
            local v={settlement=s.capture(2),you={alcohol=1,limit=19},opponent={alcohol=3,limit=19}}
            assert(v.settlement.host.drinks[1].power==-3 and not v.settlement.guest.drinks)
            assert(s.label(v,0):find("你 %-2") and s.label(v,1):find("你 跳过"))
            assert(s.score(v,0):find("你  3 / 19") and s.score(v,1):find("你  1 / 19"))
            s.clear();assert(not s.capture(2))
        ''')
    def test_new_native_shuffle_resets_round_effects_exactly_once(self):
        self.lua.execute('''
            local t=require("turns");local e=require("seat_effects")
            local g={CurrentTurn=0,GlassPlacementHandler={GlassesOnBoard={}}}
            t.startRound(g)
            t.recordPick({GetAddress=function()return 10 end},1,"GA_MainGameState_SelectGlassPlayer_C")
            t.hostDouble=true;e.skipped[2]=true
            t.startRound(g)
            assert(t.pickCounts[1]==1 and t.hostDouble and e.skipped[2])
            g.CurrentTurn=1;t.startRound(g)
            assert(t.pickCounts[1]==0 and not t.picked[1] and not t.hostDouble and not e.skipped[2])
        ''')
    def test_peek_then_double_and_draw_keep_original_drink_owners(self):
        self.lua.execute('''
            local t=require("turns")
            local function cup(n) return {GetAddress=function()return n end} end
            local x,y,z=cup(11),cup(12),cup(13)
            local p="GA_MainGameState_SelectGlassPlayer_C"
            local b="GA_MainGameState_SelectGlassBartender_C"
            t.recordPick(x,1,"GA_MainGameState_SelectTrickCard_C")
            t.recordPick(y,2,"GA_MainGameState_SelectTrickCard_C")
            t.recordPick(y,1,b)
            assert(t.pickCounts[1]==0 and t.pickCounts[2]==0)
            t.remoteDouble=true
            t.recordPick(z,1,p);t.recordPick(y,2,b)
            assert(not t.selectionsComplete())
            t.recordPick(x,2,b)
            assert(t.pickCounts[1]==1 and t.pickCounts[2]==2 and t.selectionsComplete())
            t.active=2
            assert(t.ownerOf(z,{})==0 and t.ownerOf(x,{})==1 and t.ownerOf(y,{})==1)
        ''')
    def test_observer_labels_both_sides_of_double_and_skip(self):
        self.lua.execute('''
            local s=require("settlement")
            local v={settlement={host={count=2},guest={count=1},motion="drink"}}
            assert(s.label(v,2)=="左侧双杯饮酒")
            v.settlement.host.count=1;v.settlement.guest.count=2
            assert(s.label(v,2)=="右侧双杯饮酒")
            v.settlement.host.count=0
            assert(s.label(v,2)=="左侧跳过饮酒")
            v.settlement.host.count=1;v.settlement.guest.count=0
            assert(s.label(v,2)=="右侧跳过饮酒")
        ''')
    def test_projection_repairs_predicted_pick_without_replaying_native_pickup(self):
        self.lua.execute('''
            local calls={};local invalid={IsValid=function()return false end}
            local owner={IsValid=function()return true end}
            local sprite={IsValid=function()return true end,
                OnFinishedPlaying={Remove=function(_,o,fn)assert(fn=="FinishedPickAnimation");calls.unbind=true end},
                SetFlipbook=function(_,v)assert(v=="idle");calls.idle=true end,
                SetLooping=function(_,v)assert(v)end,Play=function()end}
            local cup={SelectedBy=owner,IsSelected=true,IsFocused=true,PaperFlipbook_Glass=sprite,
                Deselect=function(self)self.SelectedBy=invalid end,
                GetPropertyValue=function(_,name)assert(name=="Flipbook Loop");return "idle" end,
                SetActorHiddenInGame=function(self,v)self.hidden=v end,
                SetActorEnableCollision=function(self,v)self.collision=v end,
                Select=function()error("Projection must never trigger pickup")end}
            local p=require("cup_projection")
            local row={selected_by=-1,selectable=true,on_board=true,hidden=false}
            assert(p.apply(cup,row,owner,{selecting=true,normal_pick=false}))
            assert(cup.WaitSelectForSkill and cup.collision and not cup.hidden)
            assert(not cup.IsSelected and not cup.IsFocused and calls.unbind and calls.idle)
            row.selected_by=0;p.apply(cup,row,owner,{normal_pick=true})
            assert(cup.SelectedBy==owner and not cup.collision and not cup.hidden)
            row.selected_by=1;p.apply(cup,row,owner,{normal_pick=true})
            assert(cup.hidden and not cup.collision)
        ''')
    def test_native_text_preserves_chinese_and_utf16_surrogates(self):
        result=self.lua.execute('''
            local units={0x4F60,0x597D,0xD83C,0xDF7B}
            local original={}
            StaticFindObject=function(path)
                if path:find("KismetTextLibrary") then return {Conv_TextToString=function(_,value)assert(value==original);return units end} end
                return {Len=function(_,value)assert(value==units);return #units end,
                    GetCharacterAsNumber=function(_,value,index)return value[index+1] end}
            end
            return require("native_text").string(original)
        ''')
        self.assertEqual(result,'你好🍻')
    def test_removed_speech_does_not_skip_choices_targets_or_animations(self):
        self.lua.execute('''
            local names={"BCS_ChobiCommand_Dialogue","BCS_ChobiCommand_WaitNext",
                "BCS_ChobiCommand_WaitChoice","BCS_ChobiCommand_WaitSelectGlass","BCS_ChobiCommand_WaitFullscreenMovie"}
            local finished={};local list={}
            for _,name in ipairs(names) do
                local command={IsValid=function()return true end,
                    GetClass=function()return {GetFName=function()return {ToString=function()return name end}end}end,
                    FinishOnNextTick=function()finished[name]=true end}
                list[#list+1]={GetCurrentCommand=function()return command end}
            end
            StaticFindObject=function()return {
                GetGameInstanceSubsystem=function()return {RunningInstances=list}end,
                GetWorldSubsystem=function()return {} end}end
            require("dialogue_skip").tick({})
            assert(finished[names[1]] and finished[names[2]])
            assert(not finished[names[3]] and not finished[names[4]] and not finished[names[5]])
        ''')
    def test_private_peek_hides_only_rendering_and_restores_it(self):
        self.lua.execute('''
            local turns=require("turns");turns.enabled=true;turns.active=2
            local function component(id,visible)
                return {visible=visible,IsValid=function()return true end,GetAddress=function()return id end,
                    IsVisible=function(self)return self.visible end,SetVisibility=function(self,value)self.visible=value end}
            end
            local a=component(10,false);local b=component(11,true);local label=component(12,true)
            local cup={IsValid=function()return true end,bIsKnownToPlayer=true,bIsKnownToBartender=false,
                SM_DrinkPlane0=a,SM_DrinkPlane1=b,WideNumberTensPlane=a,LabelWidget=label}
            turns.maskHostGlass(cup)
            assert(not a.visible and not b.visible and not label.visible)
            assert(cup.bIsKnownToPlayer and not cup.bIsKnownToBartender)
            turns.maskHostGlass(cup);turns.restoreMasks()
            assert(not a.visible and b.visible and label.visible)
        ''')
    def test_verdict_before_finished_does_not_show_stale_rematch(self):
        self.lua.execute('''
            local hud=require("pvp_hud")
            local session={seat=1,party=true}
            local room={phase="playing",ready={true,true}}
            assert(hud.resultLabel(session,-1,room)=="本局平局")
            session.party=false
            assert(hud.resultLabel(session,0,room)=="本局失败")
            room.phase="finished";room.ready={true,false}
            assert(hud.resultLabel(session,1,room)=="对方已准备再来一局")
            session.party=true
            assert(hud.resultLabel(session,1,room)=="本局胜利")
        ''')
    def test_management_menu_is_not_a_battle_event(self):
        self.lua.execute('''
            local modal={IsValid=function()return true end,IsInViewport=function()return true end,
                         GetAddress=function()return 991 end}
            function FindAllOf(kind)
                if kind=="BCS_ChoiceListWidget" then return {modal} end
                return {}
            end
            require("room").focus=function()return modal end
            assert(require("events").capture(1)==nil)
        ''')
    def test_chat_does_not_consume_phase_events_and_winner_maps_to_seat(self):
        self.lua.execute('''
            callbacks={};Key={T=84};PropertyTypes={ByteProperty=1}
            RegisterKeyBind=function()end
            LoopInGameThreadWithDelay=function()end
            RegisterCustomProperty=function()end
            RegisterHook=function()return 1,2 end
            -- UE4SS accepts the first callback for each custom event name only.
            RegisterCustomEvent=function(name,fn)if not callbacks[name] then callbacks[name]=fn end end
            local turns=require("turns")
            local runtime=require("runtime")
            runtime.setup(function()end,function()end)
            runtime.session={seat=0,firstPlayer=0}
            local function activate(name)
                local object={IsA=function()return true end,GetClass=function()return {GetFName=function()return {ToString=function()return name end}end}end}
                callbacks.K2_ActivateAbility({get=function()return object end})
            end
            activate("GA_MainGameState_SelectGlassPlayer_C")
            assert(runtime.sequence==1 and runtime.phase=="GA_MainGameState_SelectGlassPlayer_C")
            for active=1,2 do
                turns.active=active;runtime.result=nil
                activate("GA_MainGameState_BustPlayer_C");assert(runtime.result==2-active)
                runtime.result=nil;activate("GA_MainGameState_BustBartender_C");assert(runtime.result==active-1)
                runtime.result=nil;activate("GA_MainGameState_BustBoth_C");assert(runtime.result==-1)
            end
        ''')
if __name__=='__main__':unittest.main()
