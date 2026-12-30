-- IntoTheRadius2_bhaptics
-- UE4SS Lua mod for Into the Radius 2 (CM Games, Unreal Engine 5.5)
-- Triggers haptic feedback on bHaptics devices via bhaptics_wrapper.dll
--
-- Needs UE4SS 4.0.0 or newer.
--
-- Based on Astienth's original mod for game version 1.0.2, who found the hooks
-- and made the effects:
-- https://github.com/Astienth/IntoTheRadius2_bHaptics_ForceTube

local APP_ID  = "6b34e1b502d1eafbe304d231"
local API_KEY = "JprSoFieAdbJNsT6YTy2"

local MOD_VERSION = "0.7.0"   -- keep in sync with the release tag (v0.7.0)
local MOD_TAG     = "[IntoTheRadius2_bhaptics] "
local DEBUG       = true      -- true: log every hook registration and every effect. Set it to false for a release!

-- Test cheat: after this many minutes outside the base, the game clock jumps to
-- TEST_TIDE_LEAD_S before the Tide (once per game start). This changes the savegame!
-- Set it to 0 for a release!
local TEST_TIDE_AFTER_MIN = 0
local TEST_TIDE_LEAD_S    = 150

-- ─── Tuning ───────────────────────────────────────────────────────────────────

local POLL_INTERVAL_MS = 2000   -- how often we look for the player / newly loaded blueprints
local QUIET_MS         = 5000   -- after a level has loaded: the game puts all items back into their slots

local LOW_HEALTH       = 25     -- heartbeat below this health
local LOW_HEALTH_BEATS = 10     -- stop after this many beats, until the health was above LOW_HEALTH again
local LOW_STAMINA      = 35     -- "StaminaLow" below this stamina
local LOW_STAMINA_BEATS = 5
local MIN_HUNGER       = 30250  -- below this the stamina is always low, so it doesn't count
local HEARTBEAT_MS     = 1000

-- Damage: the intensity grows with the share of max health that a hit takes
local DAMAGE_MIN_INTENSITY = 0.4
local DAMAGE_FULL_AT       = 0.25   -- a hit for 25 % of max health plays at full intensity
local DAMAGE_PAUSE_MS      = 80     -- pellets and damage over time: at most one effect in this time

local MELEE_RANGE      = 300    -- cm, an enemy closer than this hits with claws or fists, unless a bullet is reported

-- Effects that fade with the distance: { radius in cm, intensity at the center, intensity at the edge }
local EXPLOSION        = { 2500, 1.0, 0.3 }
local DISCHARGE        = { 1000, 1.0, 0.2 }     -- electric anomaly
local PARASITE_BLAST   = {  500, 1.0, 0.3 }
local EXPLOSION_FACE   = 500    -- cm, closer explosions also play on the head

local TIDE_TICK_MS        = 500
local TIDE_ALARM_S        = 120     -- real seconds before the Tide. The game's own alarm starts 4 to 5 minutes before it
local TIDE_WAVE_S         = 7       -- the wave builds up in the last seconds, after the alarm
local TIDE_ALARM_SLOW_MS  = 5000    -- time between two alarm pulses when the alarm starts ...
local TIDE_ALARM_FAST_MS  = 1000    -- ... and right before the Tide

local LOCK_TICK_MS     = 50     -- how often we check if a hand locks on to something far away

local MOVE_TICK_MS     = 50
local JUMP_MIN_SPEED   = 100    -- cm/s upwards when leaving the ground, slower is not a jump
local LAND_MIN_SPEED   = 250    -- cm/s downwards, slower landings are ignored (steps, small ledges) ...
local LAND_JUMP_SPEED  = 100    -- ... unless it was a jump

-- Where something is on the body (cm)
local BODY_BEHIND_HEAD = 14     -- the middle of the body is this far behind the headset
local WAIST_BELOW_HEAD = 40     -- further below the head than this: waist, otherwise chest or upper back
local BEHIND           = -12    -- backpack, further back than this: play it on the back

-- Recoil per weapon: { part of the class path, intensity, duration }. First match counts.
local RECOIL = {
    { "/Secondary/",     1.0, 1.0 },    -- all pistols
    { "/MP9/",           1.0, 1.0 },
    { "/BenelliM2/",     1.5, 1.5 },
    { "/IZh-27/",        1.5, 1.5 },
    { "/Saiga/",         1.5, 1.5 },
    { "/Remington870",   1.5, 1.5 },
    { "/SKS/",           1.5, 1.5 },
    { "/SR25/",          1.5, 1.5 },
    { "/SVD/",           1.5, 1.5 },
    { "/Val_and_VSS/",   1.5, 1.5 },
    { "/Primary/",       2.0, 2.0 },    -- all other rifles
}
local RECOIL_DEFAULT = { "", 1.0, 1.0 }

-- ─── Logging ──────────────────────────────────────────────────────────────────

local function Log(msg)
    print(MOD_TAG .. tostring(msg) .. "\n")
end

local function Debug(fmt, ...)
    if DEBUG then Log(string.format(fmt, ...)) end
end

local reportedErrors = {}
local function LogOnce(msg)
    if reportedErrors[msg] then return end
    reportedErrors[msg] = true
    Log(msg)
end

if LoopInGameThreadWithDelay == nil or ExecuteInGameThreadWithDelay == nil then
    Log("ERROR: This mod needs UE4SS 4.0.0 or newer.")
    return
end

-- ─── Load wrapper ─────────────────────────────────────────────────────────────

local ok, bhaptics = pcall(require, "bhaptics_wrapper")
if not ok then
    Log("ERROR: Could not load bhaptics_wrapper.dll")
    Log(tostring(bhaptics))
    return
end

-- ─── bHaptics play helpers ────────────────────────────────────────────────────
-- Event names are CamelCase here for readability; the wrapper converts them to
-- lower case before they go to the SDK.

-- Effect(name [, intensity, duration, angleX, offsetY])
local function Effect(eventName, intensity, duration, angleX, offsetY)
    intensity = intensity or 1.0
    angleX    = (angleX or 0.0) % 360
    Debug("Effect %s (intensity %.2f, angle %.0f)", eventName, intensity, angleX)
    local reqId = bhaptics.play_param(eventName, 0, intensity, duration or 1.0, angleX, offsetY or 0.0)
    if type(reqId) == "number" and reqId < 0 then
        LogOnce("Could not play '" .. eventName .. "' - does the event exist in the developer portal?")
    end
end

-- ─── Connect to bHaptics Player ───────────────────────────────────────────────

local function Connect()
    local initOk, initErr = bhaptics.registry_and_init(API_KEY, APP_ID, "{}")
    if not initOk then
        Log("ERROR: Init failed: " .. tostring(initErr))
        return
    end
    Log("Connected.")
    ExecuteInGameThreadWithDelay(500, function() Effect("HeartBeat") end)
end

if bhaptics.is_player_installed() and not bhaptics.is_player_running() then
    Log("bHaptics Player not running, launching it...")
    bhaptics.launch_player(true)
    ExecuteInGameThreadWithDelay(3000, Connect)
else
    Connect()
end

-- ─── General helpers ──────────────────────────────────────────────────────────

local function Clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

local function NowMs()
    return os.clock() * 1000
end

-- True if the same key was used less than ms ago
local lastUse = {}
local function Throttled(key, ms)
    local now = NowMs()
    if lastUse[key] and now - lastUse[key] < ms then return true end
    lastUse[key] = now
    return false
end

local function IsValid(obj)
    if obj == nil then return false end
    local ran, valid = pcall(function() return obj:IsValid() end)
    return ran and valid == true
end

-- Value of a hook parameter, nil if it can't be read
local function Get(param)
    if param == nil then return nil end
    local ran, value = pcall(function() return param:get() end)
    if ran then return value end
    return nil
end

-- Object property, nil if it isn't a valid object
local function Prop(obj, name)
    local ran, value = pcall(function() return obj[name] end)
    if ran and IsValid(value) then return value end
    return nil
end

-- Number property, nil if it can't be read
local function Number(obj, name)
    local ran, value = pcall(function() return obj[name] end)
    if ran and type(value) == "number" then return value end
    return nil
end

-- Result of a function without parameters, nil if the call fails
local function Call(obj, name)
    local ran, value = pcall(function() return obj[name](obj) end)
    if ran then return value end
    return nil
end

local function CallObject(obj, name)
    local value = Call(obj, name)
    return IsValid(value) and value or nil
end

-- Copies X/Y/Z out of whatever UE4SS hands us (struct userdata or table)
local function ToVector(v)
    if v == nil then return nil end
    local ran, x, y, z = pcall(function() return v.X, v.Y, v.Z end)
    if ran and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        return { X = x, Y = y, Z = z }
    end
    return nil
end

local function ActorLocation(actor)
    if not IsValid(actor) then return nil end
    return ToVector(Call(actor, "K2_GetActorLocation"))
end

local function ComponentLocation(component)
    if not IsValid(component) then return nil end
    return ToVector(Call(component, "K2_GetComponentLocation"))
end

local function ComponentYaw(component)
    if not IsValid(component) then return nil end
    local ran, yaw = pcall(function() return component:K2_GetComponentRotation().Yaw end)
    if ran and type(yaw) == "number" then return yaw end
    return nil
end

-- Full path of an object without the class name in front
local function PathOf(obj)
    if not IsValid(obj) then return nil end
    local ran, name = pcall(function() return obj:GetFullName() end)
    if not ran or type(name) ~= "string" then return nil end
    return name:match("^%S+%s+(.+)$") or name
end

local function LastName(path)
    return path and path:match("([^%.]+)$") or "?"
end

-- ─── Player ───────────────────────────────────────────────────────────────────
-- Only object paths are kept between frames, never the objects themselves: a
-- stale object reference can crash the game after a level change.
-- StaticFindObject takes about 30 ms if there is no such object, so nothing that
-- is missing may be looked up again and again.

local HANDS = { "Left", "Right" }
local playerPath  = nil
local playerSince = 0       -- time the current player pawn was found
local menuOpen    = false
local dead        = false
local playerLost  = false   -- pawn is gone, UpdatePlayer looks for the next one
local missing     = {}      -- names of components that the player doesn't have

local function Player()
    if playerPath == nil or playerLost then return nil end
    local player = StaticFindObject(playerPath)
    if IsValid(player) then return player end
    playerLost = true
    return nil
end

local function IsPlayer(obj)
    return playerPath ~= nil and PathOf(obj) == playerPath
end

-- One of the player's own components
local function PlayerPart(name)
    if missing[name] or Player() == nil then return nil end
    local part = StaticFindObject(playerPath .. "." .. name)
    if IsValid(part) then return part end
    missing[name] = true
    Log("The player has no component " .. name)
    return nil
end

local function IsPlayerPart(obj)
    if playerPath == nil then return false end
    local path = PathOf(obj)
    return path ~= nil and path:sub(1, #playerPath + 1) == playerPath .. "."
end

-- True while the game sets up a level and hands the player their items
local function IsQuiet()
    return playerPath == nil or playerLost or NowMs() - playerSince < QUIET_MS
end

-- True if the actor is worn or carried by the player: follows what it is attached
-- to (holster -> vest -> player), then who it belongs to. Items on a shelf are
-- attached to the shelf and don't count; neither do those of other players.
local function CarriedByPlayer(actor)
    for _ = 1, 8 do
        if not IsValid(actor) then return false end
        if IsPlayer(actor) then return true end
        local parent = CallObject(actor, "GetAttachParentActor") or CallObject(actor, "GetOwner")
        if parent == nil then return false end
        actor = Prop(parent, "Pawn") or parent      -- owner can also be the player controller
    end
    return false
end

-- ─── Hands ────────────────────────────────────────────────────────────────────

local gripped   = { Left = nil, Right = nil }       -- path of the actor held with the main grip
local secondary = { Left = false, Right = false }   -- hand supports what the other hand holds

-- "Left" / "Right" if it is one of the player's hands
local function HandOf(physicalHand)
    if playerPath == nil then return nil end
    local path = PathOf(physicalHand)
    for _, hand in ipairs(HANDS) do
        if path == playerPath .. ".PhysicsHand" .. hand then return hand end
    end
    return nil
end

local function OtherHand(hand)
    return hand == "Left" and "Right" or "Left"
end

local function HeldPath(hand)
    local container = PlayerPart(hand == "Left" and "HandContainer_L" or "HandContainer_R")
    return PathOf(container and Prop(container, "PrimaryHeldActor")) or gripped[hand]
end

-- The hand holding the gun and whether the other one supports it. Also finds a
-- grenade launcher that is mounted on the gun in the hand.
local function HandHolding(actor)
    local heldLeft, heldRight = HeldPath("Left"), HeldPath("Right")
    for _ = 1, 4 do
        local path = PathOf(actor)
        if path == nil then return nil end
        if path == heldLeft and path == heldRight then
            return secondary.Left and "Right" or "Left", true
        end
        if path == heldLeft  then return "Left",  secondary.Right end
        if path == heldRight then return "Right", secondary.Left end
        actor = CallObject(actor, "GetAttachParentActor")
    end
    return nil
end

local GRAB_EFFECT = { Left = "Grab_L", Right = "Grab_R" }

local function GrabEffect(hand)
    if IsQuiet() or Throttled("Grab" .. hand, 100) then return end
    Effect(GRAB_EFFECT[hand])
end

local function OnGripped(Context, GripInfo)
    local hand = HandOf(Get(Context))
    if hand == nil then return end
    local ran, object = pcall(function() return GripInfo:get().GrippedObject end)
    gripped[hand] = ran and PathOf(object) or nil
    Debug("%s hand grips %s", hand, LastName(gripped[hand]))
    GrabEffect(hand)
end

local function OnDropped(Context)
    local hand = HandOf(Get(Context))
    if hand == nil then return end
    local path = gripped[hand]
    Debug("%s hand drops %s", hand, LastName(path))
    gripped[hand] = nil
    -- The slide or bolt snaps back: feel it in the hand that holds the gun
    if path and LastName(path):find("Shutter", 1, true) then
        local other = OtherHand(hand)
        local gun = HeldPath(other)
        if gun and path:sub(1, #gun + 1) == gun .. "." then GrabEffect(other) end
    end
end

local function OnGrippedSecondary(Context)
    local hand = HandOf(Get(Context))
    if hand == nil then return end
    Debug("%s hand supports the other one", hand)
    secondary[hand] = true
    GrabEffect(hand)
end

local function OnDroppedSecondary(Context)
    local hand = HandOf(Get(Context))
    if hand == nil then return end
    secondary[hand] = false
end

-- ─── Direction helpers ────────────────────────────────────────────────────────

-- Location and yaw of the player's head
local function Head()
    local player = Player()
    if player == nil then return nil end
    local camera = Prop(player, "VRReplicatedCamera")
    local location, yaw = ComponentLocation(camera), ComponentYaw(camera)
    if location and yaw then return location, yaw end
    -- Same from the engine's camera
    local controller = Prop(player, "Controller")
    local manager = controller and Prop(controller, "PlayerCameraManager")
    if manager == nil then return nil end
    local ran, managerYaw = pcall(function() return manager:GetCameraRotation().Yaw end)
    location = ToVector(Call(manager, "GetCameraLocation"))
    if location and ran and type(managerYaw) == "number" then return location, managerYaw end
    LogOnce("Can't read where the player's head is.")
    return nil
end

local function AngleBetween(a, b)
    return math.abs((a - b + 180) % 360 - 180)
end

-- Location and yaw of the player's body. It follows the head, but not when the
-- player only glances to the side.
local function Body()
    local headLocation, headYaw = Head()
    if headLocation == nil then return nil end
    local body = Prop(Player(), "ParentRelativeAttachment")
    local location, yaw = ComponentLocation(body), ComponentYaw(body)
    if location == nil or yaw == nil then return headLocation, headYaw, headLocation, headYaw end
    -- Nobody can turn the head this far, so the component isn't what we expect
    if AngleBetween(yaw, headYaw) > 110 then yaw = headYaw end
    -- The component lags behind the head. The gear is best described by the direction
    -- halfway between both, seen from the middle of the body (measured in the game).
    local middle = yaw + ((headYaw - yaw + 180) % 360 - 180) / 2
    local rad = math.rad(middle)
    location = {
        X = location.X - BODY_BEHIND_HEAD * math.cos(rad),
        Y = location.Y - BODY_BEHIND_HEAD * math.sin(rad),
        Z = location.Z,
    }
    return location, middle, headLocation, headYaw
end

-- bHaptics angle: 0 = front, counter-clockwise: 90 = left, 180 = back, 270 = right
local function AngleTo(location, origin, yaw)
    return (yaw - math.deg(math.atan(location.Y - origin.Y, location.X - origin.X))) % 360
end

-- bHaptics angle of a location seen from the player, nil if it is too close to tell
local function VestAngleTo(location)
    local origin, yaw = Head()
    if location == nil or origin == nil then return nil end
    local dx, dy = location.X - origin.X, location.Y - origin.Y
    if math.sqrt(dx * dx + dy * dy) < 20 then return nil end
    return AngleTo(location, origin, yaw)
end

-- Angle of something worn on the body and how far it is below the head
local function BodyPosition(location)
    local origin, yaw, headLocation, headYaw = Body()
    if location == nil or origin == nil then return nil end
    local angle = AngleTo(location, origin, yaw)
    local below = headLocation.Z - location.Z
    if DEBUG then
        local dx, dy = location.X - origin.X, location.Y - origin.Y
        Debug("Position on the body: angle %.0f, %.0f cm below the head, %.0f cm from the center (from the head: angle %.0f; yaw body %.0f, head %.0f)",
            angle, below, math.sqrt(dx * dx + dy * dy), AngleTo(location, headLocation, headYaw), yaw, headYaw)
    end
    return angle, below
end

-- Same for the backpack, which hangs in the air: "Left", "Right" or "Back"
local function BodySide(location)
    local origin, yaw = Body()
    if location == nil or origin == nil then return nil end
    local dx, dy, rad = location.X - origin.X, location.Y - origin.Y, math.rad(yaw)
    local forward = dx * math.cos(rad) + dy * math.sin(rad)
    local right   = dy * math.cos(rad) - dx * math.sin(rad)
    Debug("Position on the body: %.0f cm forward, %.0f cm right", forward, right)
    if forward < BEHIND then return "Back" end
    return right < 0 and "Left" or "Right"
end

-- ─── Guns ─────────────────────────────────────────────────────────────────────

local function RecoilOf(gun)
    local ran, class = pcall(function() return gun:GetClass():GetFullName() end)
    if ran and type(class) == "string" then
        for _, entry in ipairs(RECOIL) do
            if class:find(entry[1], 1, true) then return entry[2], entry[3] end
        end
    end
    return RECOIL_DEFAULT[2], RECOIL_DEFAULT[3]
end

local function OnShotFired(Context)
    local gun = Get(Context)
    local path = PathOf(gun)
    if path == nil then return end
    local hand, twoHanded = HandHolding(gun)
    if hand == nil then
        Debug("Shot by %s, not in the player's hands", LastName(path))
        return
    end
    if Throttled("Shot" .. path, 30) then return end
    local intensity, duration = RecoilOf(gun)
    local suffix = twoHanded and "_TwoHanded" or (hand == "Left" and "_L" or "_R")
    Effect("Recoil" .. suffix, intensity, duration)
end

-- ─── Holsters, pouches and backpack ───────────────────────────────────────────

local function BackpackEffect(stored)
    if IsQuiet() or Throttled("Backpack", 500) then return end
    Effect(stored and "BackpackStore" or "BackpackRetrieve")
end

local function HolsterEffect(place, inserted)
    local name = (inserted and "HolsterInsert" or "HolsterRemove") .. place
    if place == "Left" or place == "Right" then name = name .. "Hand" end
    Effect(name)
end

-- Gear can be moved around the belt freely, so the effect is turned to where it is
-- place: "Chest" / "Waist" if it is known, otherwise the height decides
local function BodyEffect(location, inserted, place)
    local name = inserted and "HolsterInsert" or "HolsterRemove"
    local angle, below = BodyPosition(location)
    if angle == nil then
        Effect(name .. "Chest")
    elseif place == "Waist" or (place == nil and below > WAIST_BELOW_HEAD) then
        Effect(name .. "Waist", 1, 1, angle)
    elseif place == nil and angle > 100 and angle < 260 then
        Effect(name .. "Back")
    else
        Effect(name .. "Chest", 1, 1, angle)
    end
end

-- Where a slot holds its item. The module or vest it belongs to is only a fallback.
local function SlotLocation(slot, owner)
    local ran, location = pcall(function() return slot:GetAttachPointWorldTransform().Translation end)
    location = ran and ToVector(location) or nil
    if location ~= nil and (location.X ~= 0 or location.Y ~= 0 or location.Z ~= 0) then return location end
    Debug("Slot location unknown, using its owner")
    return ActorLocation(owner)
end

-- A parasite sits on one of 14 slots on the player's body. Reported by the slot and
-- by the parasites component, only the first one counts.
local function ParasiteEffect(attached, location, source)
    Debug("Parasite %s (%s)", attached and "attached" or "pulled off", source)
    if IsQuiet() or dead or Throttled("Parasite" .. tostring(attached), 300) then return end
    Effect(attached and "ParasiteAttach" or "ParasiteRemove", 1, 1, (BodyPosition(location)))
end

-- The slots of vest modules, the vest itself, the backpack and the forearms,
-- matched against the component name. First match counts.
local SLOTS = {
    { "Bandolier",       nil },         -- on guns
    { "ACM_Magazines",   nil },         -- ammo loader
    { "ParasiteSlot",    "Parasite" },
    { "LeftForearm",     "ArmLeft" },
    { "RightForearm",    "ArmRight" },
    { "RightWrist",      "ArmRight" },
    { "InvSlot_",        "Body" },      -- weapons, magazines, tablet, items, ammo, ...
}

local function SlotKind(name)
    for _, entry in ipairs(SLOTS) do
        if name:find(entry[1], 1, true) then return entry[2] end
    end
    return nil
end

-- Several of the game's functions report the same change, only the first one counts
local function SlotChanged(slot, inserted, source)
    local path = PathOf(slot)
    if path == nil then return end
    local name = LastName(path)
    local kind = SlotKind(name)
    if kind == nil then return end
    local owner = CallObject(slot, "GetOwner")
    if not CarriedByPlayer(owner) then return end
    Debug("Slot %s of %s: %s (%s)", name, LastName(PathOf(owner)), inserted and "item in" or "item out", source)
    if kind == "Parasite" then
        ParasiteEffect(inserted, SlotLocation(slot, nil), "slot")
        return
    end
    if IsQuiet() or Throttled("Slot" .. path .. tostring(inserted), 500) then return end

    if kind == "ArmLeft" then
        Effect(GRAB_EFFECT.Left)
    elseif kind == "ArmRight" then
        Effect(GRAB_EFFECT.Right)
    else
        -- The two item slots are always on the chest, the tablet and these holsters on the belt
        local place = nil
        if LastName(PathOf(owner)):find("ItemSlot", 1, true) then
            place = "Chest"
        elseif name:find("Tablet", 1, true) or name:find("SecondaryWeapon", 1, true)
            or name:find("PistolMagazines", 1, true) then
            place = "Waist"
        end
        BodyEffect(SlotLocation(slot, owner), inserted, place)
    end
end

local function OnSlotChanged(Context, AttachmentComponent, ItemActor, Attached)
    SlotChanged(Get(Context), Get(Attached) == true, "changed")
end

local function OnSlotAttaching(Context)
    SlotChanged(Get(Context), true, "attaching")
end

local function OnSlotItemGripped(Context)
    SlotChanged(Get(Context), false, "gripped")
end

-- Pouches and the inside of the backpack
local function HolderChanged(holder, inserted)
    if not CarriedByPlayer(holder) then return end
    local name = LastName(PathOf(holder))
    Debug("Holder %s: %s", name, inserted and "item in" or "item out")
    if IsQuiet() or Throttled("Holder" .. tostring(inserted), 200) then return end
    if name:find("Pouch", 1, true) then
        BodyEffect(ActorLocation(holder), inserted, "Waist")
    else
        HolsterEffect(BodySide(ActorLocation(holder)) or "Chest", inserted)
    end
end

local function OnHolderAttach(Context)
    HolderChanged(Get(Context), true)
end

local function OnHolderGripped(Context)
    HolderChanged(Get(Context), false)
end

-- The player's own holsters: backpack on the shoulder, vest, helmet
local function OnBodyHolster(Context, HolsterComponent, RadiusItem, Attached)
    local holster = Get(Context)
    if not IsPlayerPart(holster) then return end
    local name, attached = LastName(PathOf(holster)), Get(Attached) == true
    Debug("Holster %s: %s", name, attached and "item in" or "item out")
    if IsQuiet() then return end
    if name:find("Backpack", 1, true) then
        BackpackEffect(attached)
    elseif name:find("Vest", 1, true) then
        if Throttled("Vest", 500) then return end
        local effect = attached and "BackpackStore" or "BackpackRetrieve"
        Effect(effect)
        Effect(effect, 1, 1, 180)       -- back to front
    end
end

local function OnBackpackState(Context, Open)
    if not CarriedByPlayer(Get(Context)) then return end
    local open = Get(Open) == true
    Debug("Backpack %s", open and "opened" or "closed")
    BackpackEffect(not open)
end

-- ─── Health ───────────────────────────────────────────────────────────────────

local lastDamageEffect = -10000
local maxHealth = nil

local function MaxHealth()
    if maxHealth == nil then
        local config = StaticFindObject("/Game/ITR2/Configurations/DA_PlayerConfig.DA_PlayerConfig")
        local value = IsValid(config) and Number(config, "MaxHealth") or nil
        maxHealth = value and value > 0 and value or 100
        Debug("Max health: %.0f%s", maxHealth, value and "" or " (assumed)")
    end
    return maxHealth
end

-- kind: "bullet", "melee", "electric" or "other"
local function DamageEffect(damage, angle, kind)
    if IsQuiet() or dead then return end
    lastDamageEffect = NowMs()
    if Throttled("Damage", DAMAGE_PAUSE_MS) then return end
    local share = Clamp(damage / (MaxHealth() * DAMAGE_FULL_AT), 0, 1)
    local intensity = DAMAGE_MIN_INTENSITY + (1 - DAMAGE_MIN_INTENSITY) * share
    if kind == "bullet" then
        Effect("BulletHit", intensity, 1, angle)
    elseif kind == "melee" then
        Effect("BladeHit", intensity, 1, angle)
    elseif kind == "electric" then
        Effect("AnomalyDischarge", intensity, 1, angle)
    elseif angle then
        Effect("ImpactFront", intensity, 1, angle)
    else
        Effect("Impact", intensity)
    end
    Effect("ShotVisor", intensity)
end

-- "Class /Path/Name.Name_C" of an object, "" if it isn't valid
local function ClassName(obj)
    if not IsValid(obj) then return "" end
    local ran, name = pcall(function() return obj:GetClass():GetFullName() end)
    return ran and type(name) == "string" and name or ""
end

local function IsEnemy(actor)
    return IsValid(actor) and not IsPlayer(actor) and ClassName(actor):find("/AI/Enemies/", 1, true) ~= nil
end

local function HitKind(damageType, causer, enemy)
    local typeName, causerName = ClassName(damageType), ClassName(causer)
    if causerName:find("Anomaly_ElectricField", 1, true) then return "electric" end
    -- Everything that isn't a plain hit: explosions, anomalies, fire, water, falling, the Tide
    for _, other in ipairs({ "Explosion", "Anomaly", "Fire", "Water", "Fall", "Tide", "Environmental" }) do
        if typeName:find("DT_" .. other, 1, true) or typeName:find("DmgTypeBP_" .. other, 1, true) then return "other" end
    end
    if typeName:find("DT_Creep", 1, true) then return "melee" end
    if causerName:find("BulletProjectile", 1, true) or causerName:find("TraceProjectile", 1, true)
        or causerName:find("/Items/Firearms/", 1, true) then
        return "bullet"
    end
    if causerName:find("Projectile", 1, true) or enemy == nil then return "other" end
    local from, to = ActorLocation(enemy), ActorLocation(Player())
    if from == nil or to == nil then return "other" end
    local dx, dy = from.X - to.X, from.Y - to.Y
    return math.sqrt(dx * dx + dy * dy) < MELEE_RANGE and "melee" or "bullet"
end

local function OnAnyDamageTaken(Context, Actor, Damage, DamageType, InstigatedBy, DamageCauser)
    local damage = Get(Damage)
    if not IsPlayer(Get(Actor)) or type(damage) ~= "number" or damage <= 0 then return end
    local causer, instigator, damageType = Get(DamageCauser), Get(InstigatedBy), Get(DamageType)
    -- The enemy tells more than the bullet, which is already at the player
    local enemy = IsValid(instigator) and Prop(instigator, "Pawn") or nil
    if not IsEnemy(enemy) then enemy = IsEnemy(causer) and causer or nil end
    local kind = HitKind(damageType, causer, enemy)
    local angle = nil
    if enemy ~= nil and (kind == "bullet" or kind == "melee") then angle = VestAngleTo(ActorLocation(enemy)) end
    if angle == nil and IsValid(causer) and not IsPlayer(causer) then angle = VestAngleTo(ActorLocation(causer)) end
    Debug("Damage %.1f, %s: type %s, causer %s, enemy %s, %s", damage, kind, LastName(ClassName(damageType)),
        LastName(ClassName(causer)), LastName(PathOf(enemy)), angle and string.format("angle %.0f", angle) or "no direction")
    DamageEffect(damage, angle, kind)
end

local function HealEffect(source)
    Debug("Heal (%s)", source)
    if IsQuiet() or dead or Throttled("Heal", 1000) then return end
    Effect("Heal")
end

local function OnChangeHealth(Context, PlayerActor, CurrentHealth, ChangeDelta)
    if not IsPlayer(Get(PlayerActor)) then return end
    local health, delta = Get(CurrentHealth), Get(ChangeDelta)
    if type(health) ~= "number" or type(delta) ~= "number" then return end
    Debug("Health %.1f (%+.1f)", health, delta)
    if health <= 0 then
        if not dead then Effect("Death") end
        dead = true
        return
    end
    dead = false
    if delta > 0 then
        HealEffect("health")
    elseif delta < 0 then
        -- Damage that OnAnyDamageTaken didn't report, e.g. for the guest in co-op
        ExecuteInGameThreadWithDelay(50, function()
            if NowMs() - lastDamageEffect > 200 then DamageEffect(-delta, nil) end
        end)
    end
end

local function OnInject(Context, InjectedPlayer)
    if IsPlayer(Get(InjectedPlayer)) then HealEffect("injector") end
end

local function OnSleep()
    HealEffect("bed")
end

local function OnMouth(source)
    return function(Context)
        if not IsPlayerPart(Get(Context)) then return end
        Debug("Mouth: %s", source)
        if IsQuiet() or Throttled("Mouth", 300) then return end
        Effect("Drinking")
    end
end

-- ─── Explosions, parasites and anomalies ──────────────────────────────────────

-- Plays an effect that fades with the distance. Returns the distance if it played.
local function EffectAt(eventName, location, fade, directional)
    local playerLocation = ActorLocation(Player())
    if location == nil or playerLocation == nil or IsQuiet() or dead then return nil end
    local dx, dy, dz = location.X - playerLocation.X, location.Y - playerLocation.Y, location.Z - playerLocation.Z
    local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
    Debug("%s at %.1f m", eventName, distance / 100)
    if distance > fade[1] or Throttled(eventName, 150) then return nil end
    local intensity = fade[2] - (fade[2] - fade[3]) * (distance / fade[1])
    Effect(eventName, intensity, 1, directional and VestAngleTo(location) or 0)
    return distance
end

-- Grenades, launcher grenades, the Cube's projectiles, exploding Fragments, ...
-- all have the same explosion component.
-- The nearby effect is not directional on purpose, it belongs in the lower back.
local function OnExploded(Context)
    local component = Get(Context)
    if not IsValid(component) or Number(component, "ExplosionDamage") == 0 then return end
    local owner = CallObject(component, "GetOwner")
    Debug("Explosion of %s", LastName(PathOf(owner)))
    local distance = EffectAt("ExplosionNearby", ActorLocation(owner), EXPLOSION, false)
    if distance and distance < EXPLOSION_FACE then Effect("ExplosionFace") end
end

local function OnParasiteAttach(Context)
    local component = Get(Context)
    if not IsPlayerPart(component) then return end
    local slot = Prop(component, "CurrentSlot")
    ParasiteEffect(true, slot and SlotLocation(slot, nil), "component")
end

local function OnParasiteRemove(Context, TargetParasite)
    if not IsPlayerPart(Get(Context)) then return end
    ParasiteEffect(false, ActorLocation(Get(TargetParasite)), "component")
end

local function OnParasiteExplode(Context)
    EffectAt("ParasiteExplode", ActorLocation(Get(Context)), PARASITE_BLAST, true)
end

local function OnDischarge(Context)
    EffectAt("AnomalyDischarge", ActorLocation(Get(Context)), DISCHARGE, true)
end

-- ─── The Tide ─────────────────────────────────────────────────────────────────
-- Alarm in the last minutes, then the wave builds up and hits when the game's
-- event comes. Without shelter the player dies one second later.

local timePath   = nil      -- the game's clock, a new one in every level
local playedMs   = 0
local tideTested = TEST_TIDE_AFTER_MIN <= 0
local tideTries  = 0
local lastPulse  = 0
local tideState  = nil
local clock      = nil      -- last reading of the game clock: { real time, seconds to the Tide }
local clockSpeed = 1        -- game seconds per real second

local function TimeSubsystem()
    local time = timePath and StaticFindObject(timePath) or nil
    if not IsValid(time) then
        time = FindFirstOf("RadiusTimeSubsystem")
        timePath = PathOf(time)
    end
    return IsValid(time) and time or nil
end

-- How fast the game clock runs. Jumps (sleeping, the test cheat) don't count.
local function MeasureClock(seconds)
    local now = NowMs()
    if clock ~= nil and now - clock[1] < 5000 then return end
    if clock ~= nil then
        local speed = (clock[2] - seconds) / ((now - clock[1]) / 1000)
        if speed > 0.2 and speed < 100 then
            if math.abs(speed - clockSpeed) > 0.2 * clockSpeed then Debug("TIDE clock runs at %.1f x", speed) end
            clockSpeed = speed
        end
    end
    clock = { now, seconds }
end

local function SecondsText(seconds)
    return type(seconds) == "number" and string.format("%.0f s to the Tide", seconds) or "time to the Tide unknown"
end

-- The game doesn't show the Tide in the base
local function TideIsVisible()
    local fx = PlayerPart("BPC_PlayerPostProcess")
    if fx == nil then return false end
    local ran, visible = pcall(function() return fx.EnableTideVisuals end)
    return ran and visible == true
end

local function OnTide(Context)
    if not IsPlayerPart(Get(Context)) then return end
    Debug("TIDE hits")
    if IsQuiet() or dead or not TideIsVisible() then return end
    Effect("TideHit")
end

-- Logs what the Tide's visual effect is doing
local function LogTideState(seconds)
    local fx = PlayerPart("BPC_PlayerPostProcess")
    if fx == nil then return end
    if tideState == nil then
        for _, name in ipairs({ "TideFXTotalDuration", "TideFXAppearDuration", "TideWhiteoutDuration",
                                "AfterTideTimerDuration", "AfterTideFXClearDuration" }) do
            Debug("TIDE setting %s = %s", name, tostring(Number(fx, name)))
        end
    end
    local ran, state = pcall(function()
        return string.format("visuals %s, started %s, audio %s", tostring(fx.EnableTideVisuals),
            tostring(fx.TideHasStarted), tostring(fx.TideAudioStarted))
    end)
    if not ran then return end
    local running = state:find("started true", 1, true) ~= nil
    if state ~= tideState or running then
        Debug("TIDE state: %s, timer %s, after %s (%s)", state, tostring(Number(fx, "TideTimerBuffer")),
            tostring(Number(fx, "AfterTideTimer")), SecondsText(seconds))
    end
    tideState = state
end

-- Winds the game clock forward to shortly before the Tide
local function TestTide(time, seconds)
    if tideTested or playerPath:find("/Hub/", 1, true) then return end
    playedMs = playedMs + TIDE_TICK_MS
    if playedMs < TEST_TIDE_AFTER_MIN * 60000 then return end
    local skip = math.floor(seconds - TEST_TIDE_LEAD_S * clockSpeed)
    if skip <= 5 or tideTries >= 5 then
        Log("TEST: Tide cheat finished, " .. SecondsText(seconds))
        tideTested = true
        return
    end
    tideTries = tideTries + 1
    Log("TEST: Tide cheat, clock forward by " .. skip .. " s (" .. SecondsText(seconds) .. ")")
    clock = nil
    local ran, err = pcall(function() time:AddSeconds(skip) end)
    if not ran then
        Log("TEST: Tide cheat failed: " .. tostring(err))
        tideTested = true
    end
end

local function TideTick()
    if IsQuiet() or menuOpen or Player() == nil then return end
    local time = TimeSubsystem()
    local seconds = time and Call(time, "GetSecondsTillTide")
    if DEBUG then LogTideState(seconds) end
    if type(seconds) ~= "number" or seconds <= 0 then return end
    MeasureClock(seconds)
    TestTide(time, seconds)

    local realSeconds = seconds / clockSpeed
    if dead or realSeconds > TIDE_ALARM_S then return end
    if realSeconds <= TIDE_WAVE_S and TideIsVisible() then
        if NowMs() - lastPulse < 1000 - TIDE_TICK_MS / 2 then return end
        lastPulse = NowMs()
        Debug("Tide wave, %.1f real seconds left", realSeconds)
        Effect("TideWave", 1.0 - 0.7 * realSeconds / TIDE_WAVE_S)
        return
    end
    local left = realSeconds / TIDE_ALARM_S     -- 1 when the alarm starts, 0 when the Tide comes
    local interval = TIDE_ALARM_FAST_MS + (TIDE_ALARM_SLOW_MS - TIDE_ALARM_FAST_MS) * left
    -- Half a tick of tolerance, otherwise every pulse would come up to a tick late
    if NowMs() - lastPulse < interval - TIDE_TICK_MS / 2 then return end
    lastPulse = NowMs()
    Debug("Tide alarm, %s", SecondsText(seconds))
    Effect("TideAlarm", 1.0 - 0.5 * left)
end

-- ─── Menu ─────────────────────────────────────────────────────────────────────

local function OnMenu(open)
    return function(Context)
        if IsPlayer(Get(Context)) then menuOpen = open end
    end
end

-- ─── Hook list ────────────────────────────────────────────────────────────────
-- Each hook is registered as soon as its class is loaded.

local BPS = "/Game/ITR2/BPs/"
local PAWN = BPS .. "Player/BP_RadiusPlayerCharacter_Gameplay.BP_RadiusPlayerCharacter_Gameplay_C:"

local HOOKS = {
    -- Health
    { "/Script/IntoTheRadius2.PlayerStatsComponent:OnAnyDamageTaken",                   OnAnyDamageTaken },
    { BPS .. "Player/BPC_PlayerBracelet.BPC_PlayerBracelet_C:ChangeHealth",             OnChangeHealth },
    { BPS .. "Items/Consumable/BPA_Injector.BPA_Injector_C:OnInject",                   OnInject },
    { BPS .. "LevelObjects/BP_Bed.BP_Bed_C:DoSleep",                                    OnSleep },
    { BPS .. "Player/BPC_PlayerMouth.BPC_PlayerMouth_C:Multicast_PlayEatingSound",      OnMouth("eating") },
    { BPS .. "Player/BPC_PlayerMouth.BPC_PlayerMouth_C:StartSmokingTimer",              OnMouth("smoking") },

    -- Hands
    { "/Script/IntoTheRadius2.RadiusPhysicalHand:OnGripped",                            OnGripped },
    { "/Script/IntoTheRadius2.RadiusPhysicalHand:OnDropped",                            OnDropped },
    { "/Script/IntoTheRadius2.RadiusPhysicalHand:OnGrippedSecondary",                   OnGrippedSecondary },
    { "/Script/IntoTheRadius2.RadiusPhysicalHand:OnDroppedSecondary",                   OnDroppedSecondary },

    -- Guns
    { BPS .. "Items/Firearms/BPA_RadiusFirearmBase.BPA_RadiusFirearmBase_C:OnShotFired", OnShotFired },

    -- Holsters, pouches and backpack
    { "/Script/IntoTheRadius2.AttachmentSlotComponent:EventOnChildrenAttachmentChanged", OnSlotChanged },
    { "/Script/IntoTheRadius2.AttachmentSlotComponent:Multicast_StartAttaching",        OnSlotAttaching },
    { "/Script/IntoTheRadius2.AttachmentSlotComponent:HandleHolsteredActorGrip",        OnSlotItemGripped },
    { BPS .. "HolstersAndHolders/BP_HolderVolume.BP_HolderVolume_C:DoAttachItem",       OnHolderAttach },
    { BPS .. "HolstersAndHolders/BP_HolderVolume.BP_HolderVolume_C:OnGrippedAttachedActor", OnHolderGripped },
    { BPS .. "HolstersAndHolders/BPC_ItemHolster.BPC_ItemHolster_C:OnItemHolsterAttachChanged_Event", OnBodyHolster },
    { BPS .. "Items/Equipment/Backpacks/BPA_Backpack_Base.BPA_Backpack_Base_C:Change Backpack State", OnBackpackState },

    -- Explosions, parasites and anomalies
    { "/Script/IntoTheRadius2.RadiusExplosionComponent:MulticastOnExploded",            OnExploded },
    { "/Script/IntoTheRadius2.RadiusExplosionComponent:Explode",                        OnExploded },
    { BPS .. "Anomalies/Parasites/BP_ParasitesComponent.BP_ParasitesComponent_C:AttachParasite", OnParasiteAttach },
    { BPS .. "Anomalies/Parasites/BP_ParasitesComponent.BP_ParasitesComponent_C:RemoveOnGripped", OnParasiteRemove },
    { BPS .. "Anomalies/Parasites/BP_Parasite.BP_Parasite_C:Explode",                   OnParasiteExplode },
    { BPS .. "Anomalies/BP_Anomaly_Statica.BP_Anomaly_Statica_C:Multicast_Discharge",   OnDischarge },

    -- The Tide
    { BPS .. "Player/BPC_PlayerPostProcess.BPC_PlayerPostProcess_C:OnTide",             OnTide },

    -- Menu
    { PAWN .. "Locally_OnIngameMenuOpened",                                             OnMenu(true) },
    { PAWN .. "Locally_OnIngameMenuClosed",                                             OnMenu(false) },
}

-- ─── Deferred hook registration ───────────────────────────────────────────────
-- Nothing is hooked at startup. A poll loop waits until the player exists, then
-- registers every hook whose class is loaded. Classes that load later are picked
-- up on a later pass.
-- Every hook is registered only once: UE4SS 4 finds hooks by the function's name,
-- so they keep working when a level change reloads the class. Registering them
-- again would play every effect twice.

local registered = {}   -- path -> true
local failed     = {}   -- path -> class address at the time registration failed

local function ObjectAddress(obj)
    local ran, addr = pcall(function() return obj:GetAddress() end)
    if ran and addr ~= nil then return addr end
    return 1   -- unknown: treat the class as unchanged
end

-- Errors in a callback are logged once. Never returns a value, because UE4SS
-- would use it as the return value of the hooked function.
local function Safe(path, callback)
    return function(...)
        local ran, err = pcall(callback, ...)
        if not ran then LogOnce("Error in hook " .. path .. ": " .. tostring(err)) end
    end
end

local function RegisterAvailableHooks()
    local added = 0
    for _, entry in ipairs(HOOKS) do
        local path, callback = entry[1], entry[2]
        local cls = not registered[path] and StaticFindObject(path:match("^(.-):")) or nil
        if IsValid(cls) then
            local addr = ObjectAddress(cls)
            if failed[path] ~= addr then
                local ran, err = pcall(RegisterHook, path, Safe(path, callback))
                if ran then
                    registered[path] = true
                    failed[path] = nil
                    added = added + 1
                    Debug("Hooked %s", path)
                else
                    failed[path] = addr
                    Log("Hook failed: " .. path .. " (" .. tostring(err) .. ")")
                end
            end
        end
    end
    if added > 0 then
        local total = 0
        for _ in pairs(registered) do total = total + 1 end
        Log("Registered " .. added .. " new hooks (" .. total .. "/" .. #HOOKS .. " active).")
    end
end

-- ─── Jumping and landing ──────────────────────────────────────────────────────

local FALLING = 3       -- EMovementMode::MOVE_Falling
local airborne, jumped, fallSpeed = nil, false, 0

local function MoveTick()
    local player = Player()
    local movement = player and Prop(player, "CharacterMovement")
    local mode = movement and Number(movement, "MovementMode")
    if mode == nil then return end
    local ran, speed = pcall(function() return movement.Velocity.Z end)
    if not ran or type(speed) ~= "number" then return end

    local falling = mode == FALLING
    if falling and airborne == false then
        jumped, fallSpeed = speed > JUMP_MIN_SPEED, 0
        if jumped and not IsQuiet() and not dead then Effect("OnJump") end
    elseif not falling and airborne then
        Debug("Landed at %.0f cm/s%s", fallSpeed, jumped and " after a jump" or "")
        if fallSpeed > (jumped and LAND_JUMP_SPEED or LAND_MIN_SPEED) and not IsQuiet() and not dead then Effect("LandAfterJump") end
    end
    if falling then fallSpeed = math.max(fallSpeed, -speed) end
    airborne = falling
end

-- ─── Heartbeat and breath ──────────────────────────────────────────────────────

local healthBeats, staminaBeats = 0, 0

local function HeartbeatTick()
    if menuOpen or IsQuiet() then return end
    local stats = PlayerPart("PlayerStats")
    if stats == nil then return end
    local health, stamina, hunger = Call(stats, "GetHealth"), Call(stats, "GetStamina"), Call(stats, "GetHunger")
    if type(health) ~= "number" or type(stamina) ~= "number" or type(hunger) ~= "number" then
        LogOnce("Can't read the player's health and stamina.")
        return
    end
    if health > 0 then dead = false end     -- respawned
    if dead then return end

    local beat, breath = false, false
    if health >= LOW_HEALTH then
        healthBeats = 0
    elseif health > 0 and healthBeats < LOW_HEALTH_BEATS then
        healthBeats = healthBeats + 1
        beat = true
    end
    if stamina >= LOW_STAMINA or hunger <= MIN_HUNGER then
        staminaBeats = 0
    elseif staminaBeats < LOW_STAMINA_BEATS then
        staminaBeats = staminaBeats + 1
        breath = true
    end
    if beat or breath then
        Debug("Health %.0f, stamina %.0f, hunger %.0f", health, stamina, hunger)
        if beat then Effect("HeartBeat") end
        if breath then Effect("StaminaLow") end
    end
end

-- ─── Grabbing from a distance ─────────────────────────────────────────────────
-- The actor that draws the markers on the items knows what each hand points at.
-- There is no event for the lock, so we watch for the state to change.

local DISTANCE_LOCKED = 3       -- EGripState::DistanceLocked
local LOCK_EFFECT     = { Left = "Grab_Lock_L", Right = "Grab_Lock_R" }
local markerPath      = nil
local gripState       = {}

-- Only called with the slow poll, searching is expensive
local function FindGripMarkers()
    if markerPath ~= nil or playerPath == nil or playerLost then return end
    local level = playerPath:match("^(.*PersistentLevel%.)")
    for _, markers in pairs(FindAllOf("BP_GripSelectorsController_C") or {}) do
        local path = PathOf(markers)
        if path and level and path:sub(1, #level) == level then
            markerPath = path
            Debug("Grip markers found: %s", LastName(path))
            return
        end
    end
end

local function LockTick()
    if markerPath == nil or playerPath == nil or playerLost then return end
    local markers = StaticFindObject(markerPath)
    if not IsValid(markers) then
        markerPath = nil
        return
    end
    for _, hand in ipairs(HANDS) do
        local state = Number(markers, hand .. "GripStateCached")
        if state == nil then
            LogOnce("Can't read what the hands point at.")
        elseif state ~= gripState[hand] then
            gripState[hand] = state
            if state == DISTANCE_LOCKED and not menuOpen and not dead and not IsQuiet() then
                Debug("%s hand locks on to something", hand)
                Effect(LOCK_EFFECT[hand])
            end
        end
    end
end

-- ─── Finding the player ───────────────────────────────────────────────────────

local function IsLocal(pawn)
    return IsValid(pawn) and Call(pawn, "IsLocallyControlled") == true
end

local function UpdatePlayer()
    local current = Player()
    if IsLocal(current) then return true end

    -- In co-op there is one pawn per player
    local path = nil
    for _, pawn in pairs(FindAllOf("BP_RadiusPlayerCharacter_Gameplay_C") or {}) do
        if IsLocal(pawn) then
            path = PathOf(pawn)
            break
        end
    end
    if path == nil and current ~= nil then return true end      -- not possessed at the moment
    if path == playerPath then
        if path ~= nil then playerLost = false end
        return path ~= nil
    end

    playerPath, playerSince = path, NowMs()
    menuOpen, dead = false, false
    gripped, secondary = {}, { Left = false, Right = false }
    playerLost, missing = false, {}
    airborne, jumped, fallSpeed = nil, false, 0
    healthBeats, staminaBeats = 0, 0
    timePath, tideState, clock = nil, nil, nil
    markerPath, gripState = nil, {}
    if path == nil then
        Debug("Player gone, waiting for the next one.")
        return false
    end
    Debug("Player found: %s", path)
    return true
end

local function PollTick()
    if UpdatePlayer() then
        RegisterAvailableHooks()
        FindGripMarkers()
    end
end

-- ─── Loops ────────────────────────────────────────────────────────────────────

local function Loop(name, intervalMs, tick)
    LoopInGameThreadWithDelay(intervalMs, function()
        local ran, err = pcall(tick)
        if not ran then LogOnce(name .. " failed: " .. tostring(err)) end
    end)
end

Loop("Poll",      POLL_INTERVAL_MS, PollTick)
Loop("Heartbeat", HEARTBEAT_MS,     HeartbeatTick)
Loop("Move",      MOVE_TICK_MS,     MoveTick)
Loop("Tide",      TIDE_TICK_MS,     TideTick)
Loop("Lock",      LOCK_TICK_MS,     LockTick)

Log("Version " .. MOD_VERSION .. " loaded" .. (DEBUG and " (debug logging on)" or "") .. ", waiting for the player...")
