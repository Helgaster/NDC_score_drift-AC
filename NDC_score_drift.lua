-- ДРИФТ-ХУД + БОНУС ЗА ПОГОНЮ -------------------------------------------
-- Файл: assettocorsa/apps/lua/drift_chase_hud.lua
-- Дрифт-очки идут всегда (соло / лидер / погоня).
-- Плашка CHASE появляется, только когда едешь за кем-то,
-- и добавляет бонус поверх общих очков дрифта.

local FONT = 'Segoe UI;Weight=Bold' -- можно заменить на любой установленный,
                                    -- например 'Orbitron;Weight=Bold'

--============================== НАСТРОЙКИ ==============================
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

--============================== СОСТОЯНИЕ ==============================
local S = {
  total = 0, current = 0, combo = 1,
  sinceDrift = 99, driftTime = 0,
  pointsRate = 0, angle = 0,
  chaseBonus = 0, chaseGained = 0, chaseHold = 0, chaseAlpha = 0,
  spinFlash = 0,
}

local function clamp(v, a, b) return math.min(b, math.max(a, v)) end

--============================== ФИЗИКА =================================
local function script.update(dt)
  -- индекс машины игрока (в мультиплеере не всегда 0)
  local idx = 0
  local ok, sim = pcall(ac.getSim)
  if ok and sim and sim.focusedCar ~= nil then idx = sim.focusedCar end
  local car = ac.getCarState(idx)
  if not car then return end

  local speedMs = car.velocity:length()
  local speedKmh = speedMs * 3.6
  local drifting, angle = false, 0

  if speedMs > C.minSpeedKmh / 3.6 and not car.isInPitlane then
    local sinA = car.side:dot(car.velocity) / speedMs
    local cosA = car.look:dot(car.velocity) / speedMs
    angle = math.deg(math.atan2(sinA, cosA))
    local a = math.abs(angle)

    if a > C.maxAngle then
      -- разворот: текущий дрифт сгорает, множитель сбрасывается
      if S.combo > 1 then S.spinFlash = 1.2 end
      S.current, S.combo, S.driftTime = 0, 1, 0
      S.sinceDrift = C.comboHold -- очки сразу зачисляются в общий счёт
    elseif a >= C.minAngle and car.velocity:dot(car.look) > 0 then
      drifting = true -- едем вперёд и скользим
    end
  end

  -- очки за дрифт
  if drifting then
    local a = math.abs(angle)
    local angleFactor  = clamp((a - C.minAngle) / (C.angleFull - C.minAngle), 0, 1)
    local speedFactor  = clamp((speedKmh - C.minSpeedKmh) / 100, 0.15, 1.4)
    S.pointsRate = C.pointsBase * angleFactor * speedFactor * S.combo
    S.current    = S.current + S.pointsRate * dt
    S.combo      = math.min(C.comboMax, S.combo + C.comboRise * dt)
    S.sinceDrift = 0
    S.driftTime  = S.driftTime + dt
  else
    S.sinceDrift = S.sinceDrift + dt
    if S.sinceDrift > C.comboHold then
      S.total  = S.total + S.current
      S.current = 0
      S.combo   = math.max(1, S.combo - C.comboDecay * dt)
    end
    S.pointsRate = 0
  end

  -- поиск цели впереди (мы — ведомый)
  local target, dist = nil, math.huge
  for i = 0, ac.getCarCount() - 1 do
    if i ~= idx then
      local c = ac.getCarState(i)
      if c and (c.isConnected == nil or c.isConnected) then
        local rel = c.position - car.position
        local d = rel:length()
        if d > 2 and d < C.chaseMaxDist and rel:dot(car.look) > 0
           and c.speedKmh > C.chaseNeedSpeed and d < dist then
          target, dist = c, d
        end
      end
    end
  end

  -- бонус за погоню
  if target and S.pointsRate > 0 then
    local t = clamp(1 - (dist - C.chaseMinDist) / (C.chaseMaxDist - C.chaseMinDist), 0, 1)
    S.chaseBonus = C.chaseBonusMin + (C.chaseBonusMax - C.chaseBonusMin) * t
    S.chaseHold  = C.comboHold
    local extra  = S.pointsRate * S.chaseBonus * dt
    S.current    = S.current + extra
    S.chaseGained = S.chaseGained + extra
  elseif S.chaseHold > 0 then
    S.chaseHold = math.max(0, S.chaseHold - dt)
  else
    S.chaseBonus = 0
  end

  -- плавное появление плашки
  local want = (target and speedKmh > C.minSpeedKmh * 0.5) and 1 or 0
  if want > S.chaseAlpha then
    S.chaseAlpha = math.min(1, S.chaseAlpha + dt / C.chaseFade)
  else
    S.chaseAlpha = math.max(0, S.chaseAlpha - dt / C.chaseFade)
  end
  S.spinFlash = math.max(0, S.spinFlash - dt)
end

--============================== ОТРИСОВКА ==============================
local function centerText(text, size, cx, y, color)
  ui.pushDWriteFont(FONT)
  local ok, ts = pcall(ui.dwriteGetTextSize, text, size)
  if not ok or not ts then ts = vec2(#text * size * 0.6, size) end
  ui.dwriteDrawText(text, size, vec2(cx - ts.x / 2, y), color)
  ui.popDWriteFont()
end

local function script.window(dt)
  local w, h = ui.windowWidth(), ui.windowHeight()
  local cx = w * 0.5
  local yMain, pw, ph = h * 0.40, 420, 118

  ui.beginTransparentWindowDisplay('drift_chase_hud', vec2(0, 0), vec2(w, h), false)

  -- основная плашка (всегда при дрифте)
  ui.drawRectFilled(vec2(cx - pw/2, yMain), vec2(cx + pw/2, yMain + ph), rgbm(0.05, 0.05, 0.09, 0.60), 14)

  centerText('DRIFT', 18, cx, yMain + 8,  rgbm(0.7, 0.8, 1.0, 0.9))
  centerText(string.format('%d', math.floor(S.total + S.current)),
             46, cx, yMain + 28, rgbm(1, 1, 1, 1))
  centerText(string.format('+%.0f   ×%.1f', S.current, S.combo),
             22, cx, yMain + 82, S.current > 0 and rgbm(0.3, 1.0, 0.5, 0.95) or rgbm(1, 1, 1, 0.5))

  -- плашка погони (только когда едешь за кем-то)
  if S.chaseAlpha > 0.01 then
    local a = S.chaseAlpha
    local yC, cpw, cph = yMain + ph + 12, 300, 58
    ui.drawRectFilled(vec2(cx - cpw/2, yC), vec2(cx + cpw/2, yC + cph), rgbm(1.0, 0.45, 0.05, 0.70 * a), 10)
    centerText(string.format('CHASE  +%d%%', math.floor(S.chaseBonus * 100 + 0.5)),
               30, cx, yC + 14, rgbm(1, 1, 1, a))
    if S.chaseGained > 1 then
      centerText(string.format('бонус: +%.0f', S.chaseGained),
                 18, cx, yC + cph + 4, rgbm(1.0, 0.8, 0.4, a))
    end
  end

  -- предупреждение о развороте
  if S.spinFlash > 0 then
    centerText('SPIN OUT', 26, cx, yMain + ph + (S.chaseAlpha > 0.01 and 78 or 14), rgbm(1, 0.25, 0.2, S.spinFlash))
  end

  ui.endTransparentWindowDisplay()
end
