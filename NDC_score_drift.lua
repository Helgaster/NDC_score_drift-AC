-- Chase: очки за движение за машиной впереди
-- Работает независимо от порядка подключения:
-- цель — ближайшая машина ПЕРЕДИ игроком (по геометрии, не по индексам)

local MIN_CHASE_DISTANCE = 10   -- очки капают только если ближе 10 м (можно поставить 8)
local MAX_AHEAD_DISTANCE = 150  -- дальше 150 м машина вперёд не считается целью
local MIN_SPEED_KMH     = 20    -- ниже этой скорости очки не идут (обе машины стоят — очков нет)

local score = 0
local scoring = false

local function findTargetAhead(player)
  local sim = ac.getSimState()
  local best, bestDist

  for i = 0, sim.carsCount - 1 do
    if i ~= player.index then
      local car = ac.getCarState(i)
      local rel = car.position - player.position

      -- "впереди" = проекция на вектор направления носа машины игрока
      local ahead = rel:dot(player.look)
      if ahead > 0 then
        local dist = rel:length()
        if dist < MAX_AHEAD_DISTANCE and (bestDist == nil or dist < bestDist) then
          best, bestDist = car, dist
        end
      end
    end
  end

  return best, bestDist
end

function script.windowMain(dt)
  local player = ac.getCarState(0)
  local target, dist = findTargetAhead(player)

  scoring = false

  if target == nil then
    ui.text('Chase: цели впереди нет')
    ui.text(string.format('Очки: %d', math.floor(score)))
    return
  end

  -- очки только в зоне до MIN_CHASE_DISTANCE метров
  if dist <= MIN_CHASE_DISTANCE and player.speedKmh >= MIN_SPEED_KMH then
    local closeness = 1 - dist / MIN_CHASE_DISTANCE  -- 0..1: чем ближе, тем больше
    score = score + dt * (5 + 25 * closeness)        -- до ~30 очков/с вплотную
    scoring = true
  end

  ui.text(string.format('Дистанция: %.1f м', dist))
  ui.text(string.format('Очки: %d', math.floor(score)))

  if scoring then
    ui.text('Режим погони: очки идут')
  else
    ui.text('Слишком далеко — очки не идут')
  end
end
