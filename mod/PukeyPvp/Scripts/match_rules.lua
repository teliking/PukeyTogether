local M={}
local function allowed(mask,id) return id>=1 and id<=10 and mask&(1<<(id-1))==0 end
function M.deal(config,random)
    local pool,hand={},{}
    for id=1,10 do
        if allowed(config.ban_mask,id) then pool[#pool+1]=id end
    end
    if #pool==0 then return hand end
    for i=1,config.starting_cards do hand[i]=pool[random(#pool)] end
    return hand
end
function M.prepare(s,config,load,overtime)
    s.config=config
    if not overtime and config.starting_cards>0 then
        local hand=M.deal(config,math.random)
        for _,p in ipairs({s.original,s.seats[2]}) do
            local items={}
            for _,id in ipairs(hand) do
                items[#items+1]=p:MakeSkillItemInstance(load("card",id),nil)
            end
            p.CurrentSkillItems=items
        end
    end
    if config.fair==1 then
        -- Load between phases, not inside a native ability callback.
        local name="DA_FamSkillItem_0003"
        LoadAsset("/Game/Bacchus/Gameplay/MainGame/SkillItem/FamSkill/"..name.."."..name)
    end
end
function M.banned(config,id)
    return config and id>=1 and id<=10 and not allowed(config.ban_mask,id)
end
function M.filter(s,progress)
    if not s.config or s.config.ban_mask==0 then return end
    for _,c in ipairs(require("contexts").array(progress.CurrentSkillItems)) do
        if M.banned(s.config,c.SkillItemID) then progress:RemoveCurrentSkillItem(c) end
    end
end
local asymmetric={[6]=true,[13]=true,[14]=true,[17]=true}
function M.restricted(config,id)
    return config and config.fair==1 and asymmetric[id] or false
end
function M.setup()
    local function filter(ctx,result)
        local s=require("contexts").session
        if not s or not s.config or s.config.fair~=1 or not result then return end
        local original=result:get()
        if not original or not original:IsValid() then return end
        if M.restricted(s.config,require("rules").assetId(original)) then
            local fallback=StaticFindObject("/Game/Bacchus/Gameplay/MainGame/SkillItem/FamSkill/DA_FamSkillItem_0003.DA_FamSkillItem_0003")
            if fallback and fallback:IsValid() then return fallback end
        end
    end
    for _,name in ipairs({"SelectRandomFamSkillItem","GetSuggestedFamSkillPartner"}) do
        RegisterHook("/Script/Bacchus.BCS_MainGameSubsystem:"..name,function() end,filter)
    end
end
return M
