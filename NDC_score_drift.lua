-- NDC Drift Score — дрифт-худ с бонусом за погоню -------------------------
-- Файл: assettocorsa/apps/lua/ndc_drift_score.lua
-- Дрифт-очки идут всегда (соло / лидер / погоня).
-- Плашка CHASE появляется, только когда едешь за кем-то,
-- и добавляет бонус поверх общих очков дрифта.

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
chaseMaxDist  = 60,    -- дальше цели бонус не идёт (м)
chaseMinDist  = 8,
chaseBonusMin = 0.15,  -- +15% очков на дистанции chaseMaxDist
chaseBonusMax = 1.00,  -- +100% очков вплотную
chaseNeedSpeed= 20,    -- цель должна ехать быстрее (км/ч), чтобы дать бонус
chaseFade     = 0.5,   -- плавность появления/скрытия плашки, сек
}

-- Внешний вид:
local bgAlpha     = 0.32  -- прозрачность фона основной плашки (меньше = прозрачнее)
local chaseAlphaBg = 0.45 -- прозрачность фона плашки CHASE
local colorTitle  = rgbm(0.30, 0.55, 1.0, 1.0)  -- синее название
local colorValue  = rgbm(1.0, 1.0, 1.0, 1.0)    -- белые очки
local colorRate   = rgbm(0.35, 1.0, 0.45, 1.0)  -- насыщенный зелёный прирост
local colorIdle   = rgbm(0.85, 0.85, 0.90, 0.9) -- приглушённый, когда дрифта нет
local colorChase  = rgbm(1.0, 0.80, 0.35, 1.0)  -- тёплый бонус погони
local colorSpin   = rgbm(1.0, 0.28, 0.22, 1.0)  -- красный при развороте

--============================== СОСТОЯНИЕ ==============================
local S = {
total = 0, current = 0, combo = 1,
sinceDrift = 99, driftTime = 0,
pointsRate = 0,
chaseBonus = 0, chaseGained = 0, chaseHold = 0, chaseAlpha = 0,
spinFlash = 0,
}

local function clamp(v, a, b) return math.min(b, math.max(a, v)) end

-- Индекс машины игрока: в мультиплеере игрок не всегда под номером 0
local function playerIndex()
local ok, sim = pcall(ac.getSim)
if ok and sim then
  local ok2, idx = pcall(function() return sim.focusedCar end)
  if ok2 and idx ~= nil and idx >= 0 then return idx end
end
return 0
end

function script.update(dt)
local idx = playerIndex()
local car = ac.getCar(idx)
if not car then return end

-- Курс машины: по нему считаем угол заноса (работает во всех сборках CSP)
local fx, fz = 0, 1
local okH, heading = pcall(function() return car.heading end)
if okH and heading then
  fx, fz = math.sin(heading), math.cos(heading)
end

local speedMs = car.velocity:length()
local speedKmh = speedMs * 3.6

local inPit = false
local okP, pit = pcall(function() return car.isInPitlane end)
if okP then inPit = pit == true end

local drifting = false
local angle = 0

if speedMs > C.minSpeedKmh / 3.6 and not inPit then
  local vx, vz = car.velocity.x, car.velocity.z
  local long = vx * fx + vz * fz
  local lat = vx * fz - vz * fx
  angle = math.deg(math.atan2(lat, long))
  local a = math.abs(angle)

  if a > C.maxAngle then
    -- Разворот: текущий дрифт сгорает, множитель сбрасывается
    if S.combo > 1 then S.spinFlash = 1.2 end
    S.current = 0
    S.combo = 1
    S.driftTime = 0
    S.sinceDrift = C.comboHold
  elseif a >= C.minAngle and long > 0 then
    drifting = true
  end
end

-- Очки за дрифт
if drifting then
  local a = math.abs(angle)
  local angleFactor = clamp((a - C.minAngle) / (C.angleFull - C.minAngle), 0, 1)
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

-- Поиск цели впереди (мы — ведомый)
local target, dist = nil, math.huge
local okN, carCount = pcall(ac.getCarCount)
local count = (okN and carCount) or 1
for i = 0, count - 1 do
  if i ~= idx then
    local c = ac.getCar(i)
    if c then
      local okC, connected = pcall(function() return c.isConnected end)
      local connectedOk = (not okC) or (connected ~= false)
      if connectedOk then
        local rel = c.position - car.position
        local d = rel:length()
        if d > 2 and d < C.chaseMaxDist
           and (rel.x * fx + rel.z * fz) > 0
           and c.speedKmh > C.chaseNeedSpeed
           and d < dist then
          target = c
          dist = d
        end
      end
    end
  end
end

-- Бонус за погоню
if target and S.pointsRate > 0 then
  local t = clamp(1 - (dist - C.chaseMinDist) / (C.chaseMaxDist - C.chaseMinDist), 0, 1)
  S.chaseBonus = C.chaseBonusMin + (C.chaseBonusMax - C.chaseBonusMin) * t
  S.chaseHold = C.comboHold
  local extra = S.pointsRate * S.chaseBonus * dt
  S.current = S.current + extra
  S.chaseGained = S.chaseGained + extra
elseif S.chaseHold > 0 then
  S.chaseHold = math.max(0, S.chaseHold - dt)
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

-- Текст с тенью: читается на прозрачном фоне и на светлой дороге
local function centerTextShadowed(text, font, cx, y, color)
centerText(text, font, cx + 1, y + 1, rgbm(0, 0, 0, 0.9))
centerText(text, font, cx, y, color)
end

function script.drawUI()
local w = ui.windowWidth()
local h = ui.windowHeight()
local cx = w * 0.5
local pw, ph = 420, 118
-- Панель поднята выше зеркала заднего вида: 20% высоты экрана от верха
local yMain = h * 0.20

ui.beginTransparentWindow("ndcDrift", vec2(math.floor(cx - pw / 2), math.floor(yMain)), vec2(pw, ph))

-- Полупрозрачный фон и тонкая светлая рамка по краю
ui.drawRectFilled(vec2(0, 0), vec2(pw, ph), rgbm(0.05, 0.05, 0.09, bgAlpha), 0, 14)
ui.drawRect(vec2(0, 0), vec2(pw, ph), rgbm(0.3, 0.55, 1.0, 0.35), 1, 14)

centerText(pluginName, ui.Font.Main, pw / 2, 8, colorTitle)
centerTextShadowed(string.format("%d", math.floor(S.total + S.current)), ui.Font.Title, pw / 2, 26, colorValue)
local rateColor = colorIdle
if S.current > 0 then rateColor = colorRate end
centerTextShadowed(string.format("+%.0f   ×%.1f", S.current, S.combo), ui.Font.Main, pw / 2, 84, rateColor)

ui.endTransparentWindow()

-- Плашка погони (только когда едем за кем-то)
local a = S.chaseAlpha
if a > 0.01 then
  ui.beginTransparentWindow("ndcDriftChase", vec2(math.floor(cx - 150), math.floor(yMain + ph + 12)), vec2(300, 58))
  ui.drawRectFilled(vec2(0, 0), vec2(300, 58), rgbm(0.90, 0.40, 0.05, chaseAlphaBg * a), 0, 10)
  ui.drawRect(vec2(0, 0), vec2(300, 58), rgbm(1.0, 0.7, 0.3, 0.5 * a), 1, 10)
  centerTextShadowed(string.format("CHASE  +%d%%", math.floor(S.chaseBonus * 100 + 0.5)), ui.Font.Title, 150, 14, rgbm(1, 1, 1, a))
  if S.chaseGained > 1 then
    centerTextShadowed(string.format("бонус: +%.0f", S.chaseGained), ui.Font.Main, 150, 40, rgbm(1.0, 0.8, 0.4, a))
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
