-- Stable identities survive sorting, replacing and removing native cups.
-- The host alone assigns identities and validates a click against its revision.
local M={serial=0,revision=0,ids={},signature=nil}
function M.reset()
    M.serial=0;M.revision=0;M.ids={};M.signature=nil
end
function M.id(key)
    if not M.ids[key] then M.serial=M.serial+1;M.ids[key]="cup-"..M.serial end
    return M.ids[key]
end
function M.observe(signature)
    if signature~=M.signature then M.signature=signature;M.revision=M.revision+1 end
    return M.revision
end
function M.resolve(records,id,revision,normalPick)
    -- A double-pick may reach us before the first pick's snapshot. Stable cup
    -- identity, current availability and the enclosing turn/seat are decisive.
    assert(type(revision)=="number" and revision>=0 and revision<=M.revision,"酒杯状态版本无效")
    for i,record in ipairs(records) do
        if record.cup_id==id then
            assert(not normalPick or record.selected_by<0,"这个酒杯已被选择，请选择剩余酒杯")
            assert(record.on_board~=false and not record.hidden and record.selectable,"当前不能选择这个目标")
            return i
        end
    end
    error("这个酒杯已经离开牌桌")
end
function M.confirmTarget(selection,glass,normal,selector)
    if normal then glass:Select(selector)
    else
        selection:SetSelectedActor(glass)
        -- Original skill selection emits the glass event with no drinker.
        -- Passing a player here would reserve it as a drinking choice.
        glass:Select(nil)
    end
end
return M
