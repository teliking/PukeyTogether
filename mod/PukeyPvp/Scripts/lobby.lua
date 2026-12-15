local M={}
local room=require("room")
local log,scripts,bridge,json
local counter=0
local pending,lastLaunch=0,0
local currentTitle
local pendingDeadline=0
local gameSession=string.format("%08X%08X",math.random(0,0x7fffffff),math.random(0,0x7fffffff))
local eventSession,eventCursor=nil,0
local lastState,lastRead
local settingsRequest
local returning
local notice
function M.returnToRoom(id) returning=id end
local function state()
    local f=io.open(bridge.."native-state.json","rb")
    if f then
        local raw=f:read("*a");f:close()
        local ok,value=pcall(json.decode,raw)
        if ok and type(value)=="table" then
            if value.protocol~=11 or value.game_session~=gameSession or os.time()-(value.updated_at or 0)>=5 then
                lastState=nil
                return
            end
            lastState=value;lastRead=os.clock()
            return value
        end
    end
    -- Windows can briefly deny a read during replacement. A valid offline
    -- update above always takes precedence over this short read-error grace.
    if lastState and os.clock()-lastRead<0.6 and os.time()-lastState.updated_at<5 then return lastState end
end
local function ensureAgent()
    if lastState and os.clock()-lastRead<0.15 and os.time()-lastState.updated_at<5 then return end
    if state() then return end
    if os.time()-lastLaunch<3 then return end
    lastLaunch=os.time()
    local path=scripts:sub(1,#scripts-8).."PukeyNativeBridge.exe"
    local f=io.open(path,"rb")
    if not f then error("房间服务文件不存在："..path) end
    f:close()
    -- LaunchURL treats a local executable as a browser download on this build.
    -- This fixed, bundled executable has no window and accepts no network code.
    assert(not path:find('["\r\n%%]'),"Invalid mod installation path")
    local launched=os.execute('start "" /B "'..path..'"')
    assert(launched,"无法启动房间服务")
    log("Launched native room transport")
end
local function request(command)
    ensureAgent();counter=counter+1
    command.game_session=gameSession
    local path=bridge.."native-out/"..string.format("%012d",os.time()*1000+counter)
    local f=assert(io.open(path..".tmp","wb"),"无法写入房间命令")
    f:write(json.encode(command));f:close();assert(os.rename(path..".tmp",path..".json"))
end
function M.request(command) request(command) end
function M.read() return state() end
function M.info(title)
    local value=state();local data=value and value.room
    if not data then
        room.message(title,(value and value.error~="" and value.error) or "房间正在建立，请稍候。","返回","关闭")
        return
    end
    local function player(index)
        local id=data.players[index]
        if id<0 then return "待加入" end
        return (id+1).."号"..(data.ready[index] and "已准备" or "")
    end
    local role=data.seat==2 and "观战" or "上桌"
    if data.muted then role=role.." · 禁言" end
    if not data.owner then role=role.." · 房主 "..(data.owner_id+1).."号" end
    local text=string.format("你是 %d 号%s · %s   房间 %d / %d\n%s 对 %s\n酒量上限 %d    基础手牌上限 %d\n%s",
        data.member+1,data.owner and "房主" or "",role,#data.members,data.capacity,player(1),player(2),
        data.alcohol_limit,data.hand_limit,data.invite)
    text=text.."\n"..require("settings").summary(data)
    if data.arena>0 then
        local queue={}
        for _,id in ipairs(data.queue or {}) do queue[#queue+1]=(id+1).."号" end
        text=text.."\n擂台赛 · "..require("settings").arenas[data.arena+1].." · "..(#queue>0 and "候场 "..table.concat(queue,"、") or "等待挑战者")
    end
    if data.series then text=text.." · "..table.concat(data.series.score,"∶") end
    room.message(title,text,"复制房间地址","返回",function(yes)
        if yes then
            StaticFindObject("/Script/LowEntryExtendedStandardLibrary.Default__LowEntryExtendedStandardLibrary"):ClipboardSet(data.invite)
            log("Copied room invite at user's request")
        end
        local now=state()
        if now and now.room and (now.room.phase=="lobby" or now.room.phase=="finished") then room.open(title) end
    end)
end
function M.open(title) room.open(title) end
local function waitForRoom(title)
    currentTitle=title;pending=os.time()+1;pendingDeadline=os.time()+25
    room.message(title,"正在连接房间，请稍候…","取消","返回",function() pending=0;request({type="leave"}) end)
end
function M.start(logger,folder)
    log=logger;scripts=folder;bridge=scripts.."../bridge/";json=require("json")
    require("records").init(bridge)
    require("settings").init(bridge)
    local sessionFile=assert(io.open(bridge.."native-game-session.txt","wb"))
    sessionFile:write(gameSession);sessionFile:close()
    require("runtime").setup(log,request)
    room.start(log,{
        data=function() local value=state();return value and value.room end,
        manage=function(change,done)
            change.request_id=gameSession.."-manage-"..(counter+1)
            settingsRequest={id=change.request_id,done=done,deadline=os.time()+10}
            request(change)
        end,
        configure=function(change,done)
            change.type="configure"
            change.request_id=gameSession.."-settings-"..(counter+1)
            settingsRequest={id=change.request_id,done=done,deadline=os.time()+5}
            request(change)
        end,
        version=function(title)
            local id=gameSession.."-version-"..(counter+1)
            M.check={id=id,title=title}
            request({type="version",request_id=id})
            room.message(title,"正在查询 GitHub 上的公开版本…","返回","关闭",function(back)
                M.check=nil
                if back then room.open(title) end
            end)
        end,
        host=function(title)
            request({type="host"});waitForRoom(title)
        end,
        direct=function(title)
            room.direct(title,function(address,password)
                request({type="join",invite=address,password=password})
                waitForRoom(title)
            end)
        end,
        join=function(title)
            local text=StaticFindObject("/Script/LowEntryExtendedStandardLibrary.Default__LowEntryExtendedStandardLibrary"):ClipboardGet()
            if type(text)~="string" and text then text=text:ToString() end
            if type(text)~="string" or not text:match("^pukey://") then
                room.message(title,"请先复制朋友提供的 pukey:// 房间地址，然后再选择加入房间。","返回","关闭")
                return
            end
            request({type="join",invite=text});waitForRoom(title)
        end,
        info=M.info,
        ready=function(title,revision)
            local value=state()
            if value and value.room and value.room.seat==2 then M.info(title);return end
            if not value or not value.room or not value.room.connected[1] or not value.room.connected[2] then
                room.message(title,"等待另一名玩家加入后再准备。","返回","关闭");return
            end
            request({type="ready",revision=revision})
            room.open(title)
        end,
        leave=function(title)
            require("runtime").stop()
            request({type="leave"});room.message(title,"已离开多人房间。","返回","关闭")
        end})
    LoopInGameThreadWithDelay(150,function()
        local ok,error=pcall(function()
            local value=state()
            require("bytecode").poll(value)
            if value then
                local runtime=require("runtime")
                if runtime.session and value.room and value.room.aborted==runtime.session.roomId then
                    returning=value.room.id;notice=value.room.notice
                    runtime.stop()
                end
                if value.room and (value.room.phase=="initializing" or value.room.phase=="playing") then
                    if pending>0 then pending=0;room.close() end
                end
                room.refresh(value.room)
                if returning or notice then
                    if returning and (not value.room or value.room.id~=returning or value.room.phase=="playing" or value.room.phase=="initializing") then returning=nil;notice=nil
                    elseif not require("contexts").session then
                        local title=require("menu").button
                        if title and title:IsValid() and title.ParentWidget:IsValid() and title.ParentWidget:IsInViewport() then
                            local parent=title.ParentWidget
                            local message=notice
                            returning=nil;notice=nil
                            if message then
                                room.message(parent,message,value.room and "返回房间" or "多人游戏","关闭",function(yes)
                                    if yes then room.open(parent) end
                                end)
                            else room.open(parent) end
                        end
                    end
                end
                if eventSession~=value.agent_session then
                    eventSession=value.agent_session
                    eventCursor=(value.events and value.events[#value.events] and value.events[#value.events].id) or 0
                end
                for _,event in ipairs(value.events or {}) do
                    if event.id>eventCursor then
                        eventCursor=event.id
                        if event.event=="kicked" and not value.room then
                            pending=0;returning=nil;settingsRequest=nil;notice="你已被房主移出本房间。"
                            room.close();runtime.stop()
                        end
                        if M.check and event.event=="version" and event.request_id==M.check.id then
                            local title=M.check.title;M.check=nil
                            room.message(title,event.message,"返回","关闭",function(back) if back then room.open(title) end end)
                        end
                        if settingsRequest and event.request_id==settingsRequest.id then
                            local pendingSettings=settingsRequest
                            settingsRequest=nil
                            pendingSettings.done(value.room,event.error)
                        end
                        if value.room and event.room_id==value.room.id then require("runtime").event(event,value) end
                    end
                end
                require("runtime").tick(value)
            else require("runtime").tick({}) end
        end)
        if not ok then log("Native adapter event failed: "..tostring(error)) end
        if settingsRequest and os.time()>=settingsRequest.deadline then
            local expired=settingsRequest
            settingsRequest=nil
            expired.done(nil,"设置尚未确认，请查看房间信息。")
        end
        if pending>0 and os.time()>=pending then
            local value=state()
            if value and (value.room or value.error and value.error~="") then
                pending=0
                local ok,error=pcall(function() M.info(currentTitle) end)
                if not ok then log("Lobby display failed: "..tostring(error)) end
            elseif os.time()>=pendingDeadline then
                pending=0;request({type="leave"});room.message(currentTitle,"连接超时，请返回多人游戏重试。","返回","关闭")
            else pending=os.time()+1 end
        end
    end)
end
return M
