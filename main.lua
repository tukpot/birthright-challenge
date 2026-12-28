local mod = RegisterMod("Birthright Challenge", 1)

local BIRTHRIGHT = CollectibleType.COLLECTIBLE_BIRTHRIGHT
-- The room in content/rooms. Its weight is 0, so the game never picks it by itself.
local ROOM_VARIANT = 38641
local ROOM_NAME = "Birthright Challenge"
local FALLEN = 1 -- variant of Gabriel, the one from the Mega Satan fight
-- Gabriel has no champion version of his own, so he gets a regular enemy's:
-- smaller and faster, with a third less health. Avoid WHITE, DARK_RED and
-- PULSE_GREEN: they change how he dies, and the reward depends on that.
local CHAMPION_COLOR = ChampionColor.TINY
-- Time for the angel to drop its key piece, before giving Birthright directly.
local REWARD_DELAY = 15

local restoreMazeCurse = false
local rewardGiven = false
local reward -- { position, delay } once the angel is dead

local function log(message)
    Isaac.DebugString("[Birthright Challenge] " .. message)
end

-- Other mods could use the same variant, so the name is checked too.
local function isChallengeRoom(data)
    return data ~= nil and data.Type == RoomType.ROOM_SUPERSECRET and data.Name == ROOM_NAME
end

local function isInChallengeRoom()
    return isChallengeRoom(Game():GetLevel():GetCurrentRoomDesc().Data)
end

local function isFirstFloor(level)
    return level:GetStage() == LevelStage.STAGE1_1
        -- Downpour and Dross I share the stage number, but are the second floor.
        and level:GetStageType() < StageType.STAGETYPE_REPENTANCE
        and not level:IsAscent()
end

-- Returns nil if there is nothing to replace.
local function findSuperSecretRoom(level)
    local rooms = level:GetRooms()
    local found
    for i = 0, rooms.Size - 1 do
        local room = rooms:Get(i)
        if room.Data and room.Data.Type == RoomType.ROOM_SUPERSECRET then
            if isChallengeRoom(room.Data) then
                return nil
            end
            if not found and room.VisitedCount == 0 then
                found = level:GetRoomByIdx(room.SafeGridIndex) -- the ones in GetRooms are read-only
            end
        end
    end
    return found
end

-- Swaps the layout in the floor's map, before the room is ever visited. From
-- then on it is a normal room, which the game loads and saves by itself.
mod:AddCallback(ModCallbacks.MC_POST_NEW_LEVEL, function()
    local level = Game():GetLevel()
    if not isFirstFloor(level) or not Isaac.GetItemConfig():GetCollectible(BIRTHRIGHT):IsAvailable() then
        return
    end
    local superSecretRoom = findSuperSecretRoom(level)
    if not superSecretRoom then
        return
    end

    -- The official API can only get a room's layout with the goto command. It
    -- loads the layout right away, but the trip itself takes a moment to start,
    -- so it can be replaced with one to the current room.
    local currentIndex = level:GetCurrentRoomIndex()
    Isaac.ExecuteCommand("goto s.supersecret." .. ROOM_VARIANT)
    local data = level:GetRoomByIdx(GridRooms.ROOM_DEBUG_IDX).Data
    if isChallengeRoom(data) then
        superSecretRoom.Data = data
        log("Room placed at index " .. superSecretRoom.SafeGridIndex)
    else
        log("Room not found, content/rooms was not loaded")
    end

    -- Curse of the Maze could send the player to a different room.
    if level:GetCurses() & LevelCurse.CURSE_OF_MAZE ~= 0 then
        level:RemoveCurses(LevelCurse.CURSE_OF_MAZE)
        restoreMazeCurse = true
    end
    level.LeaveDoor = DoorSlot.NO_DOOR_SLOT -- otherwise it can lead to the wrong room
    Game():StartRoomTransition(currentIndex, Direction.NO_DIRECTION, RoomTransitionAnim.FADE)
end)

mod:AddCallback(ModCallbacks.MC_POST_NEW_ROOM, function()
    reward = nil
    if restoreMazeCurse then
        restoreMazeCurse = false
        Game():GetLevel():AddCurse(LevelCurse.CURSE_OF_MAZE, false)
    end
end)

local function markRewardGiven()
    rewardGiven = true
    Game():GetItemPool():RemoveCollectible(BIRTHRIGHT)
end

mod:AddCallback(ModCallbacks.MC_PRE_ENTITY_SPAWN, function(_, entityType, variant, subType, _, _, _, seed)
    if entityType == EntityType.ENTITY_URIEL or entityType == EntityType.ENTITY_GABRIEL then
        if variant <= FALLEN and isInChallengeRoom() then
            rewardGiven = false
            return { EntityType.ENTITY_GABRIEL, FALLEN, subType, seed }
        end
    elseif entityType == EntityType.ENTITY_PICKUP
        and variant == PickupVariant.PICKUP_COLLECTIBLE
        and (subType == CollectibleType.COLLECTIBLE_KEY_PIECE_1 or subType == CollectibleType.COLLECTIBLE_KEY_PIECE_2)
        and not rewardGiven
        and isInChallengeRoom()
    then
        markRewardGiven()
        return { entityType, variant, BIRTHRIGHT, seed }
    end
end)

mod:AddCallback(ModCallbacks.MC_POST_NPC_INIT, function(_, npc)
    if npc.Variant == FALLEN and not npc:IsChampion() and isInChallengeRoom() then
        npc:MakeChampion(math.max(npc.InitSeed, 1), CHAMPION_COLOR, true)
        log("Champion color: " .. npc:GetChampionColorIdx() .. ", max HP: " .. npc.MaxHitPoints)
    end
end, EntityType.ENTITY_GABRIEL)

-- Becoming a champion lowers his max health but not his current health, so the
-- health bar wouldn't move until the excess was gone. Fixed here and not on
-- init, because the game could still set his health after that.
mod:AddCallback(ModCallbacks.MC_NPC_UPDATE, function(_, npc)
    if npc.Variant == FALLEN and npc.HitPoints > npc.MaxHitPoints and isInChallengeRoom() then
        log("Health lowered from " .. npc.HitPoints .. " to " .. npc.MaxHitPoints)
        npc.HitPoints = npc.MaxHitPoints
    end
end, EntityType.ENTITY_GABRIEL)

mod:AddCallback(ModCallbacks.MC_POST_NPC_DEATH, function(_, npc)
    if npc.Variant == FALLEN and not npc:HasEntityFlags(EntityFlag.FLAG_FRIENDLY) and isInChallengeRoom() then
        reward = { position = npc.Position, delay = REWARD_DELAY }
    end
end, EntityType.ENTITY_GABRIEL)

mod:AddCallback(ModCallbacks.MC_POST_UPDATE, function()
    if not reward then
        return
    end
    reward.delay = reward.delay - 1
    if reward.delay > 0 then
        return
    end
    -- No key piece was dropped: fallen angels may not have one, and neither do
    -- angels if the player already has both.
    if not rewardGiven then
        markRewardGiven()
        local position = Game():GetRoom():FindFreePickupSpawnPosition(reward.position, 0, true)
        Isaac.Spawn(EntityType.ENTITY_PICKUP, PickupVariant.PICKUP_COLLECTIBLE, BIRTHRIGHT,
            position, Vector.Zero, nil)
    end
    reward = nil
end)
