-- Project original first-person skill animation to its actual human owner.
-- Only the host executes skill scripts and their completion waits.
local M={}
local path="/Game/Bacchus/Art/UI/MainGame/RunSkill/WB_MainGame_RunSkill.WB_MainGame_RunSkill_C"
local prefix="/Game/Bacchus/Movie/Player/"
local function valid(o)return o and o:IsValid() end
function M.clear()
    if valid(M.view) then M.view:RemoveFromParent() end
    M.view=nil;M.key=nil
end
function M.skip()
    for _,view in ipairs(FindAllOf("BCS_RunSkillWidget") or {}) do
        if view:IsInViewport() and valid(view.SkipButton) and view.SkipButton:GetIsEnabled() then
            view.SkipButton:RequestSkip(FName("PvpBoth"))
        end
    end
end
function M.capture(seat,phase)
    local during=phase:find("SelectTrickCard") or phase:find("ChoiseSkillItem")
    local result
    for _,view in ipairs(FindAllOf("BCS_RunSkillWidget") or {}) do
        if view:IsInViewport() then
            view:SetVisibility(3)
            view:SetRenderOpacity(during and seat==0 and 1 or 0)
            local source=view:GetPropertyValue("Media Source")
            local asset=valid(source) and source:GetFullName():match("^FileMediaSource (.+)$")
            if during and asset and asset:sub(1,#prefix)==prefix then
                result={id=tostring(view:GetAddress()),owner=seat,asset=asset}
            end
        end
    end
    return result
end
function M.project(record,pc)
    if not record or record.owner~=1 then M.clear();return end
    assert(type(record.asset)=="string" and record.asset:sub(1,#prefix)==prefix,"无效技能动画")
    if M.key~=record.id or not valid(M.view) then
        M.clear()
        local _,found,loaded=LoadAsset(path);assert(found and loaded,"原版技能手部动画无法加载")
        local asset,ok,ready=LoadAsset(record.asset);assert(ok and ready,"技能动画纹理无法加载")
        local view=StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc,StaticFindObject(path),pc)
        view:SetPropertyValue("Media Source",asset)
        view.SkillScript=nil
        view:AddToPlayerScreen(10);view:SetVisibility(3)
        if valid(view.SkipButton) then view.SkipButton:SetVisibility(1) end
        M.view=view;M.key=record.id
    end
end
return M
