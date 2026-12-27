local mod = RegisterMod("Super Secret Birthright", 1)

local BIRTHRIGHT = CollectibleType.COLLECTIBLE_BIRTHRIGHT
local ANGEL_STATUE = 1 -- variant of GRID_STATUE (0 is the devil statue)
local FALLEN = 1 -- variant of Gabriel, the one from the Mega Satan fight
-- Gabriel has no champion version of his own, so he gets a random one of the
-- regular enemies' colors. These are left out because they change how he dies,
-- and the reward depends on that.
local EXCLUDED_CHAMPIONS = {
    [ChampionColor.WHITE] = true, -- can't be hurt until every other enemy is dead
    [ChampionColor.DARK_RED] = true, -- comes back to life
    [ChampionColor.PULSE_GREEN] = true, -- splits in two
}
local CHAMPION_COLORS = {}
for color = ChampionColor.RED, ChampionColor.RAINBOW do
    if not EXCLUDED_CHAMPIONS[color] then
        CHAMPION_COLORS[#CHAMPION_COLORS + 1] = color
    end
end
local RNG_SHIFT_INDEX = 35
local ERROR_KEEPER = 2 -- variant of the shopkeeper, the one from I AM ERROR rooms
-- Same tile as in Angel Rooms, not counting the walls.
local STATUE_COLUMN, STATUE_ROW = 7, 3
-- Time for the angel to drop its key piece, before giving Birthright directly.
local REWARD_DELAY = 15

local gameStarted = false
local justContinued = false
-- The room that was already set up, and the keepers destroyed in it.
local roomSeed
local destroyedKeepers = {}

local statuePending = false
local rewardGiven = false
local reward -- { position, delay } once the angel is dead

local function save()
    local tiles = {}
    for index in pairs(destroyedKeepers) do
        tiles[#tiles + 1] = tostring(index)
    end
    mod:SaveData((roomSeed or "") .. ";" .. table.concat(tiles, ","))
end

local function load()
    roomSeed, destroyedKeepers = nil, {}
    if not mod:HasData() then
        return
    end
    local seed, tiles = mod:LoadData():match("^(%d+);([%d,]*)$")
    if seed then
        roomSeed = math.tointeger(tonumber(seed))
        for index in tiles:gmatch("%d+") do
            destroyedKeepers[math.tointeger(tonumber(index))] = true
        end
    end
end

local function isAngelRoom()
    local level = Game():GetLevel()
    return Game():GetRoom():GetType() == RoomType.ROOM_SUPERSECRET
        and level:GetStage() == LevelStage.STAGE1_1
        -- Downpour and Dross I share the stage number, but are the second floor.
        and level:GetStageType() < StageType.STAGETYPE_REPENTANCE
        and not level:IsAscent()
        and Isaac.GetItemConfig():GetCollectible(BIRTHRIGHT):IsAvailable()
end

local function isAngel(entityType)
    return entityType == EntityType.ENTITY_URIEL or entityType == EntityType.ENTITY_GABRIEL
end

local function getStatueIndex(room)
    return STATUE_ROW * room:GetGridWidth() + STATUE_COLUMN
end

local function hasAngelStatue(room)
    local grid = room:GetGridEntity(getStatueIndex(room))
    return grid ~= nil and grid:GetType() == GridEntityType.GRID_STATUE and grid:GetVariant() == ANGEL_STATUE
end

local function getCorners(room)
    local width, height = room:GetGridWidth(), room:GetGridHeight()
    local top, bottom = width, (height - 2) * width
    return { top + 1, top + width - 2, bottom + 1, bottom + width - 2 }
end

-- The official API can only change the backdrop through the Delirious effect.
-- With 0 frames it skips the animation, but still plays its sound. The game
-- doesn't save the change, so it has to be repeated on every visit.
local function setErrorBackdrop()
    Game():ShowHallucination(0, BackdropType.ERROR_ROOM)
    SFXManager():Stop(SoundEffect.SOUND_DEATH_CARD)
end

local KEPT_ENTITIES = {
    [EntityType.ENTITY_PLAYER] = true,
    [EntityType.ENTITY_TEAR] = true,
    [EntityType.ENTITY_FAMILIAR] = true,
    [EntityType.ENTITY_KNIFE] = true,
    [EntityType.ENTITY_LASER] = true,
    [EntityType.ENTITY_EFFECT] = true,
}

-- Removes everything the original layout had, except walls and doors.
local function emptyRoom(room)
    for index = 0, room:GetGridSize() - 1 do
        local grid = room:GetGridEntity(index)
        if grid then
            local gridType = grid:GetType()
            local isStatue = index == getStatueIndex(room) and hasAngelStatue(room)
            if gridType ~= GridEntityType.GRID_WALL and gridType ~= GridEntityType.GRID_DOOR and not isStatue then
                room:RemoveGridEntity(index, 0, false)
                room:SetGridPath(index, 0)
            end
        end
    end

    for _, entity in ipairs(Isaac.GetRoomEntities()) do
        if not KEPT_ENTITIES[entity.Type] and not entity:HasEntityFlags(EntityFlag.FLAG_FRIENDLY) then
            entity:Remove()
        end
    end

    -- Some layouts have enemies. Without them, the room would count as beaten
    -- and give a reward.
    if not room:IsClear() then
        room:SetClear(true)
        for slot = 0, DoorSlot.NUM_DOOR_SLOTS - 1 do
            local door = room:GetDoor(slot)
            if door and door.State == DoorState.STATE_CLOSED then
                door:Open()
            end
        end
    end
end

local function spawnKeepers(room)
    local occupied = {}
    for _, keeper in ipairs(Isaac.FindByType(EntityType.ENTITY_SHOPKEEPER, ERROR_KEEPER)) do
        if keeper:Exists() then
            occupied[room:GetGridIndex(keeper.Position)] = true
        end
    end
    for _, index in ipairs(getCorners(room)) do
        if not destroyedKeepers[index] and not occupied[index] then
            local keeper = Isaac.Spawn(EntityType.ENTITY_SHOPKEEPER, ERROR_KEEPER, 0,
                room:GetGridPosition(index), Vector.Zero, nil)
            keeper:ClearEntityFlags(EntityFlag.FLAG_APPEAR)
        end
    end
end

local function trySpawnStatue(room)
    if not hasAngelStatue(room) then
        room:SpawnGridEntity(getStatueIndex(room), GridEntityType.GRID_STATUE, ANGEL_STATUE,
            math.max(room:GetSpawnSeed(), 1), 0)
    end
    statuePending = not hasAngelStatue(room)
end

-- So that the statue can be blown up even without any bombs.
local function spawnBomb(room)
    local below = getStatueIndex(room) + room:GetGridWidth()
    Isaac.Spawn(EntityType.ENTITY_PICKUP, PickupVariant.PICKUP_BOMB, BombSubType.BOMB_NORMAL,
        room:GetGridPosition(below), Vector.Zero, nil)
end

local function setUpRoom()
    statuePending, reward = false, nil
    local continued = justContinued
    justContinued = false
    if not isAngelRoom() then
        return
    end

    local room = Game():GetRoom()
    local seed = room:GetSpawnSeed()
    -- Glowing Hourglass can undo the first visit, so the seed alone isn't enough.
    if seed ~= roomSeed or (room:IsFirstVisit() and not continued) then
        roomSeed, destroyedKeepers = seed, {}
        emptyRoom(room)
        trySpawnStatue(room)
        spawnBomb(room)
        save()
    end
    -- On later visits, only brings back the keepers the game didn't keep.
    spawnKeepers(room)
    setErrorBackdrop()
end

mod:AddCallback(ModCallbacks.MC_POST_NEW_ROOM, function()
    -- The first room loads before MC_POST_GAME_STARTED, when there is no data yet.
    if gameStarted then
        setUpRoom()
    end
end)

mod:AddCallback(ModCallbacks.MC_POST_GAME_STARTED, function(_, isContinued)
    if isContinued then
        load()
    else
        roomSeed, destroyedKeepers = nil, {}
        save()
    end
    gameStarted, justContinued = true, isContinued
    setUpRoom()
end)

mod:AddCallback(ModCallbacks.MC_PRE_GAME_EXIT, function()
    gameStarted = false
end)

mod:AddCallback(ModCallbacks.MC_POST_ENTITY_KILL, function(_, entity)
    if entity.Variant == ERROR_KEEPER and isAngelRoom() then
        destroyedKeepers[Game():GetRoom():GetGridIndex(entity.Position)] = true
        save()
    end
end, EntityType.ENTITY_SHOPKEEPER)

local function markRewardGiven()
    rewardGiven = true
    Game():GetItemPool():RemoveCollectible(BIRTHRIGHT)
end

mod:AddCallback(ModCallbacks.MC_PRE_ENTITY_SPAWN, function(_, entityType, variant, subType, _, _, _, seed)
    if isAngel(entityType) then
        if variant <= FALLEN and isAngelRoom() then
            rewardGiven = false
            return { EntityType.ENTITY_GABRIEL, FALLEN, subType, seed }
        end
    elseif entityType == EntityType.ENTITY_PICKUP
        and variant == PickupVariant.PICKUP_COLLECTIBLE
        and (subType == CollectibleType.COLLECTIBLE_KEY_PIECE_1 or subType == CollectibleType.COLLECTIBLE_KEY_PIECE_2)
        and not rewardGiven
        and isAngelRoom()
    then
        markRewardGiven()
        return { entityType, variant, BIRTHRIGHT, seed }
    end
end)

mod:AddCallback(ModCallbacks.MC_POST_NPC_INIT, function(_, npc)
    if npc.Variant == FALLEN and not npc:IsChampion() and isAngelRoom() then
        local seed = math.max(npc.InitSeed, 1) -- a seed of 0 crashes the game
        local rng = RNG()
        rng:SetSeed(seed, RNG_SHIFT_INDEX)
        local color = CHAMPION_COLORS[rng:RandomInt(#CHAMPION_COLORS) + 1]
        npc:MakeChampion(seed, color, true)
        Isaac.DebugString("[Super Secret Birthright] Champion color: " .. npc:GetChampionColorIdx()
            .. ", max HP: " .. npc.MaxHitPoints)
    end
end, EntityType.ENTITY_GABRIEL)

mod:AddCallback(ModCallbacks.MC_POST_NPC_DEATH, function(_, npc)
    if isAngel(npc.Type)
        and npc.Variant == FALLEN
        and not npc:HasEntityFlags(EntityFlag.FLAG_FRIENDLY)
        and isAngelRoom()
    then
        reward = { position = npc.Position, delay = REWARD_DELAY }
    end
end)

mod:AddCallback(ModCallbacks.MC_POST_UPDATE, function()
    local room = Game():GetRoom()
    if statuePending then
        -- A tile can't be reused in the same frame its rock was removed.
        trySpawnStatue(room)
    end
    if not reward then
        return
    end

    reward.delay = reward.delay - 1
    if reward.delay <= 0 then
        -- No key piece was dropped: fallen angels may not have one, and neither
        -- do angels if the player already has both.
        if not rewardGiven then
            markRewardGiven()
            local position = room:FindFreePickupSpawnPosition(reward.position, 0, true)
            Isaac.Spawn(EntityType.ENTITY_PICKUP, PickupVariant.PICKUP_COLLECTIBLE, BIRTHRIGHT,
                position, Vector.Zero, nil)
        end
        reward = nil
    end
end)
