-- Drives the game's own "Demo Hero" mode through every hero: the player's hero is replaced by
-- each hero in turn, levelled to the maximum with Aghanim's Scepter and Shard, and ordered to
-- use every ability once, so that the game draws (and the capture hook records) the pipelines
-- of all heroes and their spell effects in one offline session.
--
-- Loaded into the local server's script VM by experiments/bench.sh (SCENARIO=herodemo) with the
-- console command "script". Settings come from globals set before loading:
--   SDL_STEP   seconds each hero stays on screen after its orders were given (default 6)
--   SDL_FIRST  index of the first hero in the list (default 1)
--   SDL_LIMIT  number of heroes to show (default: all)
--   SDL_QUIT   0 = leave the game open at the end (default: quit)
-- Every line it prints starts with "[sdl-demo]"; the run's console.log keeps them.
-- Local, offline use only: it needs cheats, which only a local server allows.

if SDL and SDL.started then
    print('[sdl-demo] already running')
    return
end

SDL = {
    started = true,
    step = tonumber(SDL_STEP) or 6,
    first = tonumber(SDL_FIRST) or 1,
    limit = tonumber(SDL_LIMIT) or 9999,
    quit = tonumber(SDL_QUIT) ~= 0,
    stage = 'wait',
    index = 0,
    shown = 0,
    orders = 0,
    errors = 0,
}

local function say(text)
    print('[sdl-demo] ' .. tostring(text))
end

local function try(what, action)
    local ok, problem = pcall(action)
    if not ok then
        SDL.errors = SDL.errors + 1
        say('error in ' .. what .. ': ' .. tostring(problem))
    end
    return ok
end

local function heroNames()
    local names, seen = {}, {}
    for id = 1, 255 do
        local ok, name = pcall(function() return DOTAGameManager:GetHeroUnitNameByID(id) end)
        if ok and type(name) == 'string' and name ~= '' and name ~= 'npc_dota_hero_target_dummy' and not seen[name] then
            seen[name] = true
            names[#names + 1] = name
        end
    end
    return names
end

local function playerHero()
    return PlayerResource:GetSelectedHeroEntity(0)
end

local function has(behavior, flag)
    return flag ~= nil and bit.band(behavior, flag) ~= 0
end

-- One order per usable ability, queued one after the other.
local function useAbilities(hero)
    local point = hero:GetAbsOrigin() + hero:GetForwardVector() * 350
    local given = 0
    for slot = 0, 34 do
        local ability = hero:GetAbilityByIndex(slot)
        if ability and not ability:IsNull() and not ability:IsHidden() and not ability:IsPassive() and ability:GetLevel() > 0 then
            local behavior = ability:GetBehaviorInt()
            local order = { UnitIndex = hero:entindex(), AbilityIndex = ability:entindex(), Queue = given > 0 }
            if has(behavior, DOTA_ABILITY_BEHAVIOR_UNIT_TARGET) then
                local target = SDL.dummy
                if ability:GetAbilityTargetTeam() == DOTA_UNIT_TARGET_TEAM_FRIENDLY or not target or target:IsNull() then
                    target = hero
                end
                order.OrderType = DOTA_UNIT_ORDER_CAST_TARGET
                order.TargetIndex = target:entindex()
            elseif has(behavior, DOTA_ABILITY_BEHAVIOR_POINT) then
                order.OrderType = DOTA_UNIT_ORDER_CAST_POSITION
                order.Position = point
            elseif has(behavior, DOTA_ABILITY_BEHAVIOR_TOGGLE) then
                order.OrderType = DOTA_UNIT_ORDER_CAST_TOGGLE
            elseif has(behavior, DOTA_ABILITY_BEHAVIOR_NO_TARGET) then
                order.OrderType = DOTA_UNIT_ORDER_CAST_NO_TARGET
            end
            if order.OrderType and try('order ' .. ability:GetAbilityName(), function() ExecuteOrderFromTable(order) end) then
                given = given + 1
            end
        end
    end
    SDL.orders = SDL.orders + given
    return given
end

local function prepareAndCast()
    local hero = playerHero()
    if not hero or hero:IsNull() then
        say('no hero entity for ' .. tostring(SDL.name))
        return
    end
    try('max level', function() HeroMaxLevel(hero) end)
    try('shard', function() hero:AddItemByName('item_aghanims_shard') end)
    try('scepter', function() hero:AddItemByName('item_ultimate_scepter_2') end)
    if not SDL.dummy or SDL.dummy:IsNull() then
        try('dummy', function()
            SDL.dummy = CreateUnitByName('npc_dota_hero_target_dummy', hero:GetAbsOrigin() + hero:GetForwardVector() * 350, true, nil, nil, DOTA_TEAM_BADGUYS)
        end)
    end
    local given = 0
    try('abilities', function() given = useAbilities(hero) end)
    SDL.shown = SDL.shown + 1
    say(string.format('%s: %d orders', SDL.name, given))
end

local function think()
    local now = Time()
    if SDL.stage == 'wait' then
        if GameRules:State_Get() >= DOTA_GAMERULES_STATE_GAME_IN_PROGRESS and playerHero() then
            SDL.list = heroNames()
            SDL.index = SDL.first - 1
            SDL.last = math.min(#SDL.list, SDL.first - 1 + SDL.limit)
            say(string.format('start: %d heroes known, showing %d to %d, %g s each', #SDL.list, SDL.first, SDL.last, SDL.step))
            SendToServerConsole('dota_ability_debug 1') -- no mana cost, no cooldowns
            SDL.stage = 'next'
        end
    elseif SDL.stage == 'next' then
        SDL.index = SDL.index + 1
        SDL.name = SDL.list[SDL.index]
        if not SDL.name or SDL.index > SDL.last then
            say(string.format('done: %d heroes shown, %d orders, %d errors', SDL.shown, SDL.orders, SDL.errors))
            SDL.stage = 'finished'
            SDL.at = now + 3
        else
            say(string.format('hero %d/%d %s', SDL.index, SDL.last, SDL.name))
            SDL.stage = 'loading'
            SDL.at = now + 30 -- give up on a hero that never loads
            local name = SDL.name
            try('precache ' .. name, function()
                PrecacheUnitByNameAsync(name, function()
                    if SDL.name ~= name or SDL.stage ~= 'loading' then return end
                    try('replace ' .. name, function() PlayerResource:ReplaceHeroWithNoTransfer(0, name, -1, 0) end)
                    SDL.stage = 'prepare'
                    SDL.at = Time() + 1
                end)
            end)
        end
    elseif SDL.stage == 'loading' then
        if now >= SDL.at then
            say('skipped (did not load): ' .. tostring(SDL.name))
            SDL.stage = 'next'
        end
    elseif SDL.stage == 'prepare' then
        if now >= SDL.at then
            prepareAndCast()
            SDL.stage = 'casting'
            SDL.at = now + SDL.step
        end
    elseif SDL.stage == 'casting' then
        if now >= SDL.at then SDL.stage = 'next' end
    elseif SDL.stage == 'finished' then
        if now >= SDL.at then
            SDL.stage = 'over'
            if SDL.quit then SendToServerConsole('quit') end
        end
        return 1
    end
    return 0.25
end

GameRules:GetGameModeEntity():SetContextThink('sdl_demo_think', function()
    local ok, result = pcall(think)
    if not ok then
        SDL.errors = SDL.errors + 1
        say('error in think: ' .. tostring(result))
        return 1
    end
    return result
end, 0.5)
say('loaded')
