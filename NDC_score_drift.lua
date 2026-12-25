-- NDC Drift Score — дрифт-худ с бонусом за погоню -------------------------
-- Файл: assettocorsa/apps/lua/ndc_drift_score.lua
-- Дрифт-очки идут всегда (соло / лидер / погоня).
-- Перекладка не рвёт начисление: дрифт считается и по боковой скорости.
-- Плашка CHASE: цель — машина впереди или сбоку вплотную.

--============================== НАСТРОЙКИ ==============================
-- Название плагина (отображается на плашке, синим цветом)
local pluginName = "NDC Drift Score"

local C = {
minSpeedKmh   = 25,    -- ниже этой скорости дрифт не считается
minAngle      = 12,    -- минимальный угол заноса, градусов
maxAngle      = 145,   -- выше — разворот: сброс текущего дрифта
angleFull     = 55,    -- при этом угле очки идут на максимум
pointsBase    = 120,   -- очков/сек при полном угле и 100 км/ч
comboRise     = 0.25,  -- прирост множителя за секунду дрифта
comboMax      = 10,
comboHold     = 2.0,   -- пауза (сек), в течение которой дрифт можно продолжить
comboDecay    = 0.5,   -- скорость спада множителя после паузы

latSpeedDrift = 2.0,   -- машина боком едет быстрее этого (м/с) — дрифт считается
                       -- даже если угол провалился (перекладка из поворота в поворот)

chaseMaxDist  = 60,    -- дальше цели плашка не показывается (м, между центрами)
distanceOffset= 4.0,   -- вычет габаритов двух машин: зазор = дистанция центров минус это
aheadBack     = -1.5,  -- цель считается, пока её центр не ушёл позади вашего дальше этого (м)
pointZone     = 10,    -- очки за погоню, когда зазор меньше этого (м)
contactZone   = 0.5,   -- зазор меньше этого = контакт, очки за погоню замирают
chaseBonusMin = 0.15,  -- +15% очков на границе зоны pointZone
chaseBonusMax = 1.00,  -- +100% очков при зазоре около нуля
chaseNeedSpeed= 20,    -- цель должна ехать быстрее (км/ч), чтобы дать бонус
chaseFade     = 0.5,   -- плавность появления/скрытия плашки, сек
}

-- Внешний вид:
local bgAlpha      = 0.32  -- прозрачность фона основной плашки
local chaseAlphaBg = 0.45  -- прозрачность фона плашки CHASE
local colorTitle   = rgbm(0.30, 0.55, 1.0, 1.0)  -- синее название
local colorValue   = rgbm(1.0, 1.0, 1.0, 1.0)    -- белые очки
local colorRate    = rgbm(0.35, 1.0, 0.45, 1.0)  -- насыщенный зелёный прирост
local colorIdle    = rgbm(0.85, 0.85, 0.90, 0.9) -- приглушённый, когда дрифта нет
local colorSpin    = rgbm(1.0, 0.28, 0.22, 1.0)  -- красный при развороте
local colorDiag    = rgbm(1.0, 0.6, 0.1, 1.0)    -- оранжевая диагностика
local colorError   = rgbm(1.0, 0.3, 0.3, 1.0)    -- красный текст ошибки

-- Совместимость: в новых версиях Lua math.atan2 убрали
local atan2 = math.atan2 or math.atan
if not atan2 then
atan2 = function(y, x)
  if x == 0 and y == 0 then return 0 end
  local r = math.asin(y / math.sqrt(x * x + y * y))
  if x < 0 then r = math.pi - r end
  return r
end
end

--============================== СОСТОЯНИЕ ==============================
local S = {
total = 0, current = 0, combo = 1,
sinceDrift = 99, driftTime = 0,
pointsRate = 0,
chaseBonus = 0, chaseGap = nil, chaseHold = 0, chaseAlpha = 0,
spinFlash = 0,
}

local diagText = "диагностика запускается…"

local function clamp(v, a, b) return math.min(b, math.max(a, v)) end

-- Индекс машины игрока: в мультиплеере игрок не всегда под номером 0
local function playerIndex()
local ok, sim = pcall(ac.getSimState)
if ok and sim then
  local ok2, idx = pcall(function() return sim.playerIndex end)
  if ok2 and type(idx) == "number" and idx >= 0 then return idx end
end
return 0
end

--============================== ФИЗИКА =================================
local function updateInner(dt)
local sim = ac.getSimState()
if not sim then diagText = "нет sim" return end

local idx = playerIndex()
local car = ac.getCar(idx)
if not car then diagText = "машина не найдена" return end

local okV, vel = pcall(function() return car.velocity end)
if not okV or vel == nil then diagText = "нет velocity" return end

local speedMs = vel:length()
local speedKmh = speedMs * 3.6

-- Курс машины (для угла заноса): сначала heading, запасной вариант — look
local fx, fz = 0, 1
local okH, heading = pcall(function() return car.heading end)
if okH and heading ~= nil then
  fx, fz = math.sin(heading), math.cos(heading)
else
  local okL, look = pcall(function() return car.look end)
  if okL and look ~= nil then
    fx, fz = look.x, look.z
  end
end

-- Направление движения: «впереди» меряем по нему (в дрифте нос повёрнут)
local dirX, dirZ = fx, fz
if speedMs > 3 then
  dirX, dirZ = vel.x / speedMs, vel.z / speedMs
end

local inPit = false
pcall(function() inPit = car.isInPitlane == true end)

local drifting = false
local angle = 0
local latSpeed = 0

if speedMs > C.minSpeedKmh / 3.6 and not inPit then
  local vx, vz = vel.x, vel.z
  local long = vx * fx + vz * fz
  local lat = vx * fz - vz * fx
  latSpeed = math.abs(lat)
  angle = math.deg(atan2(lat, long))
  local a = math.abs(angle)

  if a > C.maxAngle then
    -- Разворот: текущий дрифт сгорает, множитель сбрасывается
    if S.combo > 1 then S.spinFlash = 1.2 end
    S.current = 0
    S.combo = 1
    S.driftTime = 0
    S.sinceDrift = C.comboHold
  elseif a >= C.minAngle and long > 0 then
    -- Обычный дрифт: угол заноса достаточный
    drifting = true
  elseif latSpeed >= C.latSpeedDrift and S.sinceDrift < C.comboHold then
    -- Перекладка: угол провалился, но машина всё ещё скользит боком.
    -- Продолжаем начисление без разрыва, пока не прошло comboHold секунд.
    drifting = true
  end
end

-- Очки за дрифт
if drifting then
  local a = math.max(math.abs(angle), 0)
  -- При перекладке (угол мал) фактор угла держим на минимуме,
  -- чтобы очки капали, но слабее, чем в полном заносе
  local angleFactor = clamp((a - 5) / (C.angleFull - 5), 0.15, 1)
  local speedFactor = clamp((speedKmh - C.minSpeedKmh) / 100, 0.15, 1.4)
  S.pointsRate = C.pointsBase * angleFactor * speedFactor * S.combo
  S.current = S.current + S.pointsRate * dt
  S.combo = math.min(C.comboMax, S.combo + C.comboRise * dt)
  S.sinceDrift = 0
  S.driftTime = S.driftTime + dt
else
  S.sinceDrift = S.sinceDrift + dt
  if S.sinceDrift > C.comboHold then
    S.total = S.total + S.current
    S.current = 0
    S.combo = math.max(1, S.combo - C.comboDecay * dt)
  end
  S.pointsRate = 0
end

-- Поиск цели: машина ВПЕРЕДИ ПО ХОДУ ДВИЖЕНИЯ или РЯДОМ ВПЛОТНУЮ.
local target, dist = nil, math.huge
local carsCount = 1
pcall(function() carsCount = sim.carsCount end)
local nearestAny, nearestAnyDist = nil, math.huge
local nearestAhead = false
local nearestSpd = 0

for i = 0, carsCount - 1 do
  if i ~= idx then
    local c = ac.getCar(i)
    if c then
      local okC, connected = pcall(function() return c.isConnected end)
      local connectedOk = (not okC) or (connected ~= false)
      if connectedOk then
        local okPos, cpos = pcall(function() return c.position end)
        if okPos and cpos ~= nil then
          local rel = cpos - car.position
          local d = rel:length()
          local proj = rel.x * dirX + rel.z * dirZ
          local isAhead = proj > C.aheadBack
          if d < nearestAnyDist then
            nearestAnyDist = d
            nearestAny = c
            nearestAhead = isAhead
            local okSpd, cSpd = pcall(function() return c.speedKmh end)
            if okSpd and cSpd then nearestSpd = cSpd else nearestSpd = 0 end
          end
          if isAhead and d < C.chaseMaxDist then
            local okSpd2, cSpd2 = pcall(function() return c.speedKmh end)
            if okSpd2 and cSpd2 and cSpd2 > C.chaseNeedSpeed and d < dist then
              target = c
              dist = d
            end
          end
        end
      end
    end
  end
end

-- Зазор: дистанция центров минус габариты машин
local gap = nil
if target ~= nil and dist < math.huge then
  gap = math.max(0, dist - C.distanceOffset)
end
S.chaseGap = gap

-- Бонус за погоню: зазор меньше pointZone
if gap ~= nil and gap <= C.pointZone and S.pointsRate > 0 and gap >= C.contactZone then
  local t = clamp(1 - (gap - C.contactZone) / (C.pointZone - C.contactZone), 0, 1)
  S.chaseBonus = C.chaseBonusMin + (C.chaseBonusMax - C.chaseBonusMin) * t
  S.chaseHold = C.comboHold
  local extra = S.pointsRate * S.chaseBonus * dt
  S.current = S.current + extra
elseif S.chaseHold > 0 then
  S.chaseHold = math.max(0, S.chaseHold - dt)
  if S.chaseHold <= 0 then S.chaseBonus = 0 end
else
  S.chaseBonus = 0
end

-- Плавное появление плашки
local want = 0
if target and speedKmh > C.minSpeedKmh * 0.5 then want = 1 end
if want > S.chaseAlpha then
  S.chaseAlpha = math.min(1, S.chaseAlpha + dt / C.chaseFade)
else
  S.chaseAlpha = math.max(0, S.chaseAlpha - dt / C.chaseFade)
end
S.spinFlash = math.max(0, S.spinFlash - dt)

-- Диагностика для панели
local carsText = tostring(carsCount - 1)
local nearText = "нет"
if nearestAny ~= nil then
  local where = nearestAhead and "впереди" or "сзади"
  nearText = math.floor(nearestAnyDist) .. " м, " .. where .. ", " .. math.floor(nearestSpd) .. " км/ч"
end
local gapText = "нет"
if gap ~= nil then gapText = string.format("%.1f м", gap) end
diagText = string.format("ск %d | угл %d | бок %.1f | дрифт:%s | машин:%s | цель:%s",
  math.floor(speedKmh), math.floor(math.abs(angle)), latSpeed,
  drifting and "да" or "нет", carsText, gapText)
end

function script.update(dt)
local ok, err = pcall(updateInner, dt)
if not ok then
  diagText = "ОШИБКА: " .. tostring(err)
end
end

--============================== ОТРИСОВКА ==============================
local function centerText(text, font, cx, y, color)
ui.pushFont(font)
local ok, ts = pcall(ui.measureText, text)
if not ok or not ts then ts = vec2(#text * 10, 20) end
ui.setCursor(vec2(cx - ts.x / 2, y))
ui.textColored(text, color)
ui.popFont()
end

-- Текст с тенью: читается на прозрачном фоне
local function centerTextShadowed(text, font, cx, y, color)
centerText(text, font, cx + 1, y + 1, rgbm(0, 0, 0, 0.9))
centerText(text, font, cx, y, color)
end

local function drawInner()
local w = ui.windowWidth()
local h = ui.windowHeight()
local cx = w * 0.5
local pw, ph = 460, 150
-- Панель выше зеркала: 10% высоты экрана от верха
local yMain = h * 0.10

ui.beginTransparentWindow("ndcDrift", vec2(math.floor(cx - pw / 2), math.floor(yMain)), vec2(pw, ph))

-- Полупрозрачный фон и тонкая синяя рамка
ui.drawRectFilled(vec2(0, 0), vec2(pw, ph), rgbm(0.05, 0.05, 0.09, bgAlpha), 0, 14)
ui.drawRect(vec2(0, 0), vec2(pw, ph), rgbm(0.3, 0.55, 1.0, 0.35), 1, 14)

centerText(pluginName, ui.Font.Main, pw / 2, 8, colorTitle)
centerTextShadowed(string.format("%d", math.floor(S.total + S.current)), ui.Font.Title, pw / 2, 28, colorValue)
local rateColor = colorIdle
if S.current > 0 then rateColor = colorRate end
centerTextShadowed(string.format("+%.0f   ×%.1f", S.current, S.combo), ui.Font.Main, pw / 2, 84, rateColor)

-- Диагностика: ошибка — красным, обычное состояние — оранжевым
if string.find(diagText, "ОШИБКА") then
  centerText(diagText, ui.Font.Main, pw / 2, 112, colorError)
else
  centerText(diagText, ui.Font.Main, pw / 2, 112, colorDiag)
end

ui.endTransparentWindow()

-- Плашка погони: показывает зазор в метрах
local a = S.chaseAlpha
if a > 0.01 then
  ui.beginTransparentWindow("ndcDriftChase", vec2(math.floor(cx - 150), math.floor(yMain + ph + 12)), vec2(300, 58))
  ui.drawRectFilled(vec2(0, 0), vec2(300, 58), rgbm(0.90, 0.40, 0.05, chaseAlphaBg * a), 0, 10)
  ui.drawRect(vec2(0, 0), vec2(300, 58), rgbm(1.0, 0.7, 0.3, 0.5 * a), 1, 10)
  local gapPart = "—"
  if S.chaseGap ~= nil then gapPart = string.format("%.1f м", S.chaseGap) end
  centerTextShadowed("CHASE  " .. gapPart, ui.Font.Title, 150, 14, rgbm(1, 1, 1, a))
  if S.chaseBonus > 0 then
    centerTextShadowed(string.format("бонус +%d%% к очкам", math.floor(S.chaseBonus * 100 + 0.5)),
      ui.Font.Main, 150, 40, rgbm(1.0, 0.8, 0.4, a))
  else
    centerTextShadowed("очков нет — зазор больше " .. C.pointZone .. " м",
      ui.Font.Main, 150, 40, rgbm(1, 1, 1, 0.7 * a))
  end
  ui.endTransparentWindow()
end

-- Предупреждение о развороте
if S.spinFlash > 0 then
  local yS = yMain + ph + (a > 0.01 and 78 or 14)
  ui.beginTransparentWindow("ndcDriftSpin", vec2(math.floor(cx - 150), math.floor(yS)), vec2(300, 30))
  centerTextShadowed("SPIN OUT", ui.Font.Title, 150, 0, rgbm(colorSpin.r, colorSpin.g, colorSpin.b, math.min(1, S.spinFlash)))
  ui.endTransparentWindow()
end
end

function script.drawUI()
local ok, err = pcall(drawInner)
if not ok then
  pcall(function()
    ui.beginTransparentWindow("ndcDrift", vec2(40, 40), vec2(560, 60))
    ui.textColored("NDC Drift Score: ошибка " .. tostring(err), colorError)
    ui.endTransparentWindow()
  end)
end
end
