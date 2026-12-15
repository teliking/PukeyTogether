import unittest
from pathlib import Path
from lupa.lua54 import LuaRuntime


class PartyTests(unittest.TestCase):
    def setUp(self):
        self.lua=LuaRuntime()
        self.lua.globals().scripts=(Path(__file__).resolve().parents[1]/"mod/PukeyPvp/Scripts").as_posix()
        self.lua.execute("""
            package.path=scripts.."/?.lua;"..package.path
            p=require("party")
            effects=require("party_effects")
            cfg={bonus=1,event_interval=0,ban_mask=0}
            function choose(r,n)
                p.choose(r,{event_id=p.prompt(r,r.actor).id,choice=n})
            end
            function round(a,b)
                local r=p.new(cfg,1,0)
                r.deals={{a},{b}}
                choose(r,1)
                if r.pending then choose(r,1) end
                choose(r,1)
                if r.pending then choose(r,2) end
                return r
            end
            function tableState()
                local function status(n)
                    return {AlcoholCurrent=n,AlcoholMax=19,
                        SetCurrentAlcohol=function(self,v) self.AlcoholCurrent=v end,
                        SetAlcoholMax=function(self,v) self.AlcoholMax=v end}
                end
                local cups={}
                for i=1,3 do
                    cups[i]={DrinkData={Alcohol=i,DrinkID=i*10},bSelectableByScript=true,
                        GetAddress=function()return i end,IsValid=function()return true end,
                        K2_GetActorLocation=function()return {X=i} end,["Update Text"]=function()end}
                end
                local g={Player={DrinkerStatus=status(2)},Bartender={DrinkerStatus=status(7)},
                    GlassPlacementHandler={GlassesOnBoard=cups},MakeDuplicatedDrinkDataAsset=function(self,d)
                        return {Alcohol=d.Alcohol,DrinkID=d.DrinkID}
                    end,CurrentTurn=1}
                local s={original={CurrentSkillItems={1},BaseHandLimit=4},seats={{},{CurrentSkillItems={4},BaseHandLimit=4}}}
                return g,s,cups
            end
        """)

    def test_stale_click_redaction_and_counter(self):
        self.lua.execute("""
            local r=p.new(cfg,0,0)
            r.deals={{3,6},{5,4}}
            assert(not p.prompt(r,1).labels)
            local before=p.prompt(r,0)
            choose(r,1)
            assert(r.pending==3 and not pcall(p.choose,r,{event_id=before.id,choice=1}))
            assert(not pcall(p.choose,r,{event_id=p.prompt(r,0).id,choice=8}))
            choose(r,2)
            assert(not p.prompt(r,0).labels and p.prompt(r,1).labels)
            choose(r,1)
            assert(r.done and r.choices[1].cancelled and not p.prompt(r,1))
            local g,s=tableState()
            s.party=r
            effects.prepare(g,s)
            assert(#r.poison==0 and not p.title(r):find("中杯"))
            assert(round(5,4).choices[2].cancelled)
        """)

    def test_pool_bans_target_order_and_counterweight(self):
        self.lua.execute("""
            for id=1,10 do
                cfg.ban_mask=(1<<20)-1-(1<<(9+id))
                local r=p.new(cfg,3,0)
                assert(#r.deals[1]==1 and r.deals[1][1]==id and r.deals[2][1]==id)
            end
            cfg.ban_mask=(1<<20)-1
            assert(p.new(cfg,3,1).done)
            cfg.event_interval=2
            assert(not next(p.new(cfg,3,1).events))
            for i=1,8 do
                local r=p.new(cfg,4,1,function(n)return math.min(n,i)end)
                assert(r.events[i])
            end
            local g,s,cups=tableState()
            cfg.ban_mask=0
            s.party=round(1,2)
            effects.prepare(g,s)
            effects.shuffle(g,s,{})
            assert(cups[1].DrinkData.Alcohol==1 and cups[2].DrinkData.Alcohol==2)
            -- The engine finishes rearranging the glasses before card input.
            cups[1].K2_GetActorLocation=function()return {X=4} end
            effects.lockPositions(g,s)
            effects.lockPositions(g,s)
            assert(cups[1].DrinkData.Alcohol==1 and cups[2].DrinkData.Alcohol==3 and cups[3].DrinkData.Alcohol==2)
            assert(effects.limitPicks(g,s,1,{0,0}))
            assert(not cups[1].bSelectableByScript and not cups[2].bSelectableByScript and cups[3].bSelectableByScript)
            cups[3].bHidden=true
            assert(not effects.limitPicks(g,s,1,{0,0}))
        """)

    def test_replay_accepts_only_resolved_cards_and_event_ids(self):
        self.lua.execute("""
            local r=round(5,3)
            r.events={[2]=true,[6]=true}
            local records=require("records")
            local report=records.new()
            local v={turn=1,cup_first=0,opponent={alcohol=2},you={alcohol=3}}
            for i=1,3 do records.capture(report,v,{},r) end
            assert(report.bonus[1]==1 and report.bonus[2]==1)
            assert(report.rounds[1].bonus[2]==-3 and #report.rounds[1].events==2)
            assert(records.round(report.rounds[1],1):find("被反制"))
            local raw=require("json").encode(report)
            assert(not raw:find("slot") and not raw:find("deals"))
        """)

    def test_specials_do_not_repeat_on_snapshot(self):
        self.lua.execute("""
            local g,s,cups=tableState()
            s.party=round(3,10)
            effects.prepare(g,s)
            effects.prepare(g,s)
            effects.shuffle(g,s,{})
            effects.lockPositions(g,s)
            assert(cups[1].DrinkData.Alcohol==1)
            for i=1,2 do effects.settle(g,s,cups,{2,1,1}) end
            assert(cups[1].DrinkData.Alcohol==5)
            local st=g.Bartender.DrinkerStatus
            for i=1,2 do effects.recover(s,st,2) end
            assert(st.AlcoholCurrent==2)
            g.Player.DrinkerStatus.AlcoholCurrent=8
            s.party=round(4,6)
            effects.prepare(g,s)
            assert(g.Bartender.DrinkerStatus.AlcoholCurrent==8 and g.Player.DrinkerStatus.AlcoholCurrent==2 and #s.original.CurrentSkillItems==0)
            assert(#s.seats[2].CurrentSkillItems==2)
            s.party=round(7,8)
            effects.prepare(g,s,function(_,id)return {DrinkID=id} end)
            assert(not p.allowed(s,2,1))
            assert(effects.decoy(s,cups[1],1,true).DrinkID~=cups[1].DrinkData.DrinkID)
            assert(not effects.decoy(s,cups[2],1,true))
            assert(not effects.decoy(s,cups[1],2,false))
        """)
