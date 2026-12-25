-- NDC Drift Score — дрифт-худ в стиле спидометра с дугой -----------------
-- Файл: assettocorsa/apps/lua/ndc_drift_score.lua
-- Центральная цифра — очки ТЕКУЩЕГО заезда: при срыве дрифта обнуляется.
-- Множитель при срыве тоже сбрасывается мгновенно.
-- Плашка CHASE: очки капают вплоть до нулевого зазора, защита от контакта снята.
-- Без рамок: фон полностью прозрачный, гамма сине-голубая.

--============================== НАСТРОЙКИ ==============================
-- Название плагина (отображается на плашке)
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

latSpeedDrift = 2.0,   -- боковая скорость (м/с), при которой дрифт считается даже без угла

chaseMaxDist  = 60,    -- дальше цели плашка не показывается (м, между центрами)
distanceOffset= 4.0,   -- вычет габаритов двух машин: зазор = дистанция центров минус это
aheadBack     = -1.5,  -- цель считается, пока её центр не ушёл позади вашего дальше этого (м)
pointZone     = 10,    -- очки за погоню, когда зазор меньше этого (м)
chaseBonusMin = 0.15,  -- +15% очков на границе зоны pointZone
chaseBonusMax = 1.00,  -- +100% очков при зазоре около нуля
chaseNeedSpeed= 20,    -- цель должна ехать быстрее (км/ч), чтобы дать бонус
chaseFade     = 0.5,   -- плавность появления/скрытия плашки, сек
}

--============================== ОФОРМЛЕНИЕ ==============================
local A = {
gauge      = rgbm(0.55, 0.62, 0.78, 0.55),-- дуга шкалы, холодный серо-синий
gaugeGlow  = rgbm(0.45, 0.60, 0.85, 0.12),-- ореол дуги
tick       = rgbm(0.65, 0.72, 0.85, 0.55),-- деления
needle     = rgbm(0.40, 0.70, 1.00, 1.00),-- маркер угла, синий
needleHot  = rgbm(1.00, 0.60, 0.10, 1.00),-- маркер в сильном заносе
colorAngle = rgbm(0.50, 0.75, 1.00, 0.95),-- градусы, голубой
colorValue = rgbm(1.00, 1.00, 1.00, 1.00),-- очки текущего заезда
colorCombo = rgbm(0.40, 0.70, 1.00, 1.00),-- комбо, синий
colorRate  = rgbm(0.70, 0.85, 1.00, 0.90),-- прирост слева
colorBest  = rgbm(1.00, 0.85, 0.30, 1.00),-- BEST, жёлтый акцент
colorTotal = rgbm(0.75, 0.85, 0.95, 0.90),-- TOTAL
colorSpin  = rgbm(1.00, 0.28, 0.22, 1.00),-- срыв дрифта
colorDiag  = rgbm(0.70, 0.80, 0.95, 0.60),-- диагностика, приглушённый синий
colorError = rgbm(1.00, 0.30, 0.30, 1.00),-- ошибка
chaseTitle = rgbm(1.00, 0.75, 0.30, 1.00),-- заголовок CHASE
chaseBonus = rgbm(1.00, 0.80, 0.40, 1.00),-- процент бонуса
chasePts   = rgbm(0.55, 1.00, 0.55, 1.00),-- набранные очки погони
}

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
total = 0, current = 0, best = 0, combo = 1,
sinceDrift = 99, driftTime = 0,
pointsRate = 0, angle = 0,
chaseBonus = 0, chaseGap = nil, chaseHold = 0, chaseAlpha = 0,
chaseGained = 0,
spinFlash = 0,
}

local diagText = "диагностика запускается…"

local function clamp(v, a, b) return math.min(b, math.max(a, v)) end

-- Красивый формат числа: 0 / 980 / 1.5k / 3.7m
local function fmtScore(n)
if n >= 1000000 then return string.format("%.1fm", n / 1000000) end
if n >= 1000 then return string.format("%.1fk", n / 1000) end
return string.format("%d", math.floor(n + 0.5))
end

-- Заезд завершён: очки уходят в общий счёт и в рекорд,
-- заезд и множитель обнуляются мгновенно
local function closeRun()
if S.current > S.best then S.best = S.current end
S.total = S.total + S.current
S.current = 0
S.combo = 1
S.chaseGained = 0
end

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

-- Курс машины: сначала heading, запасной вариант — look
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
    -- Разворот: заезд сгорает ЦЕЛИКОМ, множитель падает до ×1.0 сразу
    if S.combo > 1 then S.spinFlash = 1.2 end
    S.current = 0
    S.combo = 1
    S.driftTime = 0
    S.sinceDrift = C.comboHold
    S.chaseGained = 0
  elseif a >= C.minAngle and long > 0 then
    -- Обычный дрифт: угол заноса достаточный
    drifting = true
  elseif latSpeed >= C.latSpeedDrift and S.sinceDrift < C.comboHold then
    -- Перекладка: угол провалился, но машина всё ещё скользит боком
    drifting = true
  end
end

-- Очки за дрифт
if drifting then
  local a = math.abs(angle)
  local angleFactor = clamp((a - 5) / (C.angleFull - 5), 0.15, 1)
  local speedFactor = clamp((speedKmh - C.minSpeedKmh) / 100, 0.15, 1.4)
  S.pointsRate = C.pointsBase * angleFactor * speedFactor * S.combo
  S.current = S.current + S.pointsRate * dt
  S.combo = math.min(C.comboMax, S.combo + C.comboRise * dt)
  S.sinceDrift = 0
  S.driftTime = S.driftTime + dt
  -- Живой рекорд: если текущий заезд уже лучше лучшего — обновляем сразу
  if S.current > S.best then S.best = S.current end
else
  S.sinceDrift = S.sinceDrift + dt
  if S.sinceDrift > C.comboHold then
    -- Пауза затянулась: заезд завершён, счётчик в TOTAL, множитель — в ×1.0
    closeRun()
  end
  S.pointsRate = 0
end

-- Поиск цели: машина ВПЕРЕДИ ПО ХОДУ ДВИЖЕНИЯ или РЯДОМ ВПЛОТНУЮ
local target, dist = nil, math.huge
local carsCount = 1
pcall(function() carsCount = sim.carsCount end)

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

-- Бонус за погоню: зазор меньше pointZone.
-- Защиты от контакта нет: вплотную очки идут на максимуме.
if gap ~= nil and gap <= C.pointZone and S.pointsRate > 0 then
  local t = clamp(1 - gap / C.pointZone, 0, 1)
  S.chaseBonus = C.chaseBonusMin + (C.chaseBonusMax - C.chaseBonusMin) * t
  S.chaseHold = C.comboHold
  local extra = S.pointsRate * S.chaseBonus * dt
  S.current = S.current + extra
  S.chaseGained = S.chaseGained + extra
  if S.current > S.best then S.best = S.current end
elseif S.chaseHold > 0 then
  S.chaseHold = math.max(0, S.chaseHold - dt)
  if S.chaseHold <= 0 then
    S.chaseBonus = 0
    S.chaseGained = 0
  end
else
  S.chaseBonus = 0
  S.chaseGained = 0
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
S.angle = angle

-- Диагностика для панели
local gapText = "нет"
if gap ~= nil then gapText = string.format("%.1f м", gap) end
diagText = string.format("ск %d | угл %d | дрифт:%s | машин:%d | цель:%s",
  math.floor(speedKmh), math.floor(math.abs(angle)),
  drifting and "да" or "нет", carsCount - 1, gapText)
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

local function centerTextShadowed(text, font, cx, y, color)
centerText(text, font, cx + 1, y + 1, rgbm(0, 0, 0, 0.9))
centerText(text, font, cx + 2, y + 2, rgbm(0, 0, 0, 0.5))
centerText(text, font, cx, y, color)
end

local function leftText(text, font, x, y, color)
ui.pushFont(font)
ui.setCursor(vec2(x, y))
ui.textColored(text, color)
ui.popFont()
end

local function leftTextShadowed(text, font, x, y, color)
leftText(text, font, x + 1, y + 1, rgbm(0, 0, 0, 0.9))
leftText(text, font, x, y, color)
end

local function rightText(text, font, x, y, color)
ui.pushFont(font)
local ok, ts = pcall(ui.measureText, text)
if not ok or not ts then ts = vec2(#text * 10, 20) end
ui.setCursor(vec2(x - ts.x, y))
ui.textColored(text, color)
ui.popFont()
end

local function rightTextShadowed(text, font, x, y, color)
rightText(text, font, x + 1, y + 1, rgbm(0, 0, 0, 0.9))
rightText(text, font, x, y, color)
end

-- Безопасная линия: в разных сборках CSP бывает разный набор функций
local function safeLine(p1, p2, color, width)
local ok = pcall(ui.drawLine, p1, p2, color, width)
if not ok then
  pcall(ui.drawRectFilled,
    vec2(math.min(p1.x, p2.x), math.min(p1.y, p2.y)),
    vec2(math.max(p1.x, p2.x) + 1, math.max(p1.y, p2.y) + 1), color)
end
end

-- Безопасная точка-маркер
local function safeDot(p, r, color)
local ok = pcall(ui.drawCircleFilled, p, r, color)
if not ok then
  pcall(ui.drawRectFilled, vec2(p.x - r, p.y - r), vec2(p.x + r, p.y + r), color)
end
end

-- Точка на дуге: t = 0 слева, 0.5 сверху, 1 справа
local function arcPoint(cx, cy, r, t)
local ang = math.pi * (1 + t)   -- 180° .. 360°
return vec2(cx + r * math.cos(ang), cy + r * math.sin(ang))
end

-- Дуга из коротких отрезков
local function drawArc(cx, cy, r, color, width, segments)
local n = segments or 40
for i = 0, n - 1 do
  local p1 = arcPoint(cx, cy, r, i / n)
  local p2 = arcPoint(cx, cy, r, (i + 1) / n)
  safeLine(p1, p2, color, width)
end
end

local function drawGauge(cx, cy, r, angle)
-- Ореол и основная дуга
drawArc(cx, cy, r + 3, A.gaugeGlow, 10, 40)
drawArc(cx, cy, r, A.gauge, 7, 40)

-- Деления: 9 штук от левого края до правого
for i = 0, 8 do
  local t = 0.11 + i * (0.78 / 8)
  local p1 = arcPoint(cx, cy, r - 9, t)
  local p2 = arcPoint(cx, cy, r + 9, t)
  safeLine(p1, p2, A.tick, 1.5)
end

-- Маркер угла: 0° сверху, занос уводит его влево/вправо по знаку
local t = clamp(0.5 + (angle / C.maxAngle) * 0.39, 0.11, 0.89)
local p = arcPoint(cx, cy, r, t)
local col = math.abs(angle) >= C.minAngle and A.needleHot or A.needle
safeDot(p, 4.5, col)
end

local function drawInner()
local w = ui.windowWidth()
local h = ui.windowHeight()
local cx = w * 0.5
local pw, ph = 460, 230
-- Панель выше зеркала: 10% высоты экрана от верха
local yMain = h * 0.10

ui.beginTransparentWindow("ndcDrift", vec2(math.floor(cx - pw / 2), math.floor(yMain)), vec2(pw, ph))

local gcx, gcy, gr = pw / 2, 108, 78

-- Дуга шкалы с делениями и маркером угла
drawGauge(gcx, gcy, gr, S.angle)

-- Градусы под вершиной дуги
centerTextShadowed(string.format("%d°", math.floor(math.abs(S.angle) + 0.5)), ui.Font.Main, gcx, 34, A.colorAngle)

-- Крупная цифра: очки ТЕКУЩЕГО заезда (сбрасывается при срыве)
centerTextShadowed(string.format("%d", math.floor(S.current)), ui.Font.Title, gcx, 60, A.colorValue)

-- Комбо по центру, синее
centerTextShadowed(string.format("×%.1f", S.combo), ui.Font.Main, gcx, 104, A.colorCombo)

-- Прирост слева, BEST (лучший заезд) справа
leftTextShadowed(string.format("+%d/СЕК", math.floor(S.pointsRate)), ui.Font.Main, 14, 104, A.colorRate)
rightTextShadowed("BEST " .. fmtScore(S.best), ui.Font.Main, pw - 14, 104, A.colorBest)

-- TOTAL внизу: общий счёт за сессию
centerTextShadowed("TOTAL " .. fmtScore(S.total), ui.Font.Main, gcx, 132, A.colorTotal)

-- Диагностика: ошибка — красным, обычное состояние — приглушённым синим
if string.find(diagText, "ОШИБКА") then
  centerTextShadowed(diagText, ui.Font.Main, gcx, 158, A.colorError)
else
  centerTextShadowed(diagText, ui.Font.Main, gcx, 158, A.colorDiag)
end

ui.endTransparentWindow()

-- Плашка погони: три состояния, без фона и рамки
local a = S.chaseAlpha
if a > 0.01 then
  ui.beginTransparentWindow("ndcDriftChase", vec2(math.floor(cx - 160), math.floor(yMain + ph + 12)), vec2(320, 74))
  local gapPart = "—"
  if S.chaseGap ~= nil then gapPart = string.format("%.1f м", S.chaseGap) end
  centerTextShadowed("CHASE · " .. gapPart, ui.Font.Title, 160, 4, rgbm(A.chaseTitle.r, A.chaseTitle.g, A.chaseTitle.b, a))
  if S.chaseGap == nil then
    -- Цели нет вообще
    centerTextShadowed("цели нет", ui.Font.Main, 160, 34, rgbm(1, 1, 1, 0.6 * a))
  elseif S.chaseBonus > 0 then
    centerTextShadowed(string.format("бонус +%d%% к очкам", math.floor(S.chaseBonus * 100 + 0.5)),
      ui.Font.Main, 160, 34, rgbm(A.chaseBonus.r, A.chaseBonus.g, A.chaseBonus.b, a))
    centerTextShadowed(string.format("набрано +%d", math.floor(S.chaseGained)),
      ui.Font.Main, 160, 54, rgbm(A.chasePts.r, A.chasePts.g, A.chasePts.b, a))
  elseif S.chaseGap > C.pointZone then
    centerTextShadowed("очков нет — дальше " .. C.pointZone .. " м",
      ui.Font.Main, 160, 34, rgbm(1, 1, 1, 0.65 * a))
  else
    -- В зоне, но дрифта нет
    centerTextShadowed("дрифтуй — очки поедут",
      ui.Font.Main, 160, 34, rgbm(1, 1, 1, 0.65 * a))
  end
  ui.endTransparentWindow()
end

-- Предупреждение о срыве дрифта: только текст с тенью
if S.spinFlash > 0 then
  local fa = math.min(1, S.spinFlash)
  local yS = yMain + ph + (a > 0.01 and 96 or 14)
  ui.beginTransparentWindow("ndcDriftSpin", vec2(math.floor(cx - 160), math.floor(yS)), vec2(320, 36))
  centerTextShadowed("СРЫВ ДРИФТА", ui.Font.Title, 160, 3, rgbm(A.colorSpin.r, A.colorSpin.g, A.colorSpin.b, fa))
  ui.endTransparentWindow()
end
end

function script.drawUI()
local ok, err = pcall(drawInner)
if not ok then
  pcall(function()
    ui.beginTransparentWindow("ndcDrift", vec2(40, 40), vec2(560, 60))
    ui.textColored("NDC Drift Score: ошибка " .. tostring(err), A.colorError)
    ui.endTransparentWindow()
  end)
end
end
