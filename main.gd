extends Node2D
## قافلة الرمال: لعبة بقاء واقعية (Godot 4.x)
## كل شيء يُرسم بالكود، فلا حاجة لأي ملفات فنية لتشغيلها.

const Events = preload("res://events.gd")

const HOURS_PER_SEC := 0.05   # اليوم الكامل = 480 ثانية حقيقية
const CELL := 600.0           # حجم خلية توليد العالم (وحدة = 10 أمتار)
const WIN_RADIUS := 100.0
const START_CREW := 6
const START_CAMELS := 5

var font: Font
var state := "title"          # title, play, event, result, end
var won := false
var end_reason := ""

# ---- العالم والملاحة ----
var seed_val := 0
var pos := Vector2.ZERO
var heading := 0.0            # الاتجاه المقصود (راديان، 0 = شرق، يزيد مع عقارب الساعة)
var drift := 0.0              # الانحراف الخفي عن الاتجاه المقصود
var drift_bias := 0.0
var speed_mode := 1           # 0 متوقف، 1 بطيء، 2 عادي
var camping := false
var total_hours := 4.0
var dist_walked := 0.0
var dest := Vector2.ZERO
var rumor_text := ""
var hint_text := ""
var has_ref := false
var ref_compass_deg := 0.0
var ref_heading := 0.0
var last_sight_hours := 0.0

# ---- الموارد ----
var water := 140.0
var food := 70.0
var crew := START_CREW
var camels := START_CAMELS
var crew_health := 100.0
var camel_health := 100.0
var camel_thirst := 100.0
var morale := 80.0

# ---- الاكتشافات والأحداث ----
var discovered := {}
var used := {}
var near_key = null
var trail: Array = []
var last_trail_pos := Vector2.ZERO
var cur_event := {}
var result_text := ""
var result_lines: Array = []
var event_cd := 3.0
var hour_accum := 0.0
var mutiny_done := false
var storm_vis := 0.0
var msgs: Array = []


func _ready() -> void:
	randomize()
	font = ThemeDB.fallback_font
	if ResourceLoader.exists("res://fonts/arabic.ttf"):
		font = load("res://fonts/arabic.ttf") as Font


# ======================================================================
#  بدء اللعبة
# ======================================================================
func new_game() -> void:
	seed_val = randi()
	pos = Vector2.ZERO
	heading = randf() * TAU
	drift = 0.0
	drift_bias = randf_range(-0.012, 0.012)
	speed_mode = 1
	camping = false
	total_hours = 4.0
	dist_walked = 0.0
	water = 140.0
	food = 70.0
	crew = START_CREW
	camels = START_CAMELS
	crew_health = 100.0
	camel_health = 100.0
	camel_thirst = 100.0
	morale = 80.0
	discovered.clear()
	used.clear()
	near_key = null
	trail.clear()
	last_trail_pos = Vector2.ZERO
	event_cd = 3.0
	hour_accum = 0.0
	mutiny_done = false
	storm_vis = 0.0
	msgs.clear()
	has_ref = false
	hint_text = ""
	var ang := randf() * TAU
	var dist_units := randf_range(24000.0, 30000.0)
	dest = Vector2.from_angle(ang) * dist_units
	var comp := fposmod(rad_to_deg(ang) + 90.0, 360.0) + randf_range(-18.0, 18.0)
	var km := int(round(dist_units / 100.0 * randf_range(0.8, 1.2)))
	rumor_text = "قال الدليل العجوز قبل موته: الواحة نحو %s، وتبعد قرابة %d كم." % [dir_name(comp), km]
	state = "play"
	add_msg("بدأت الرحلة. ما زال الليل، والنجوم ساطعة. ارصدوا الاتجاه (Q).", 12.0)


# ======================================================================
#  حلقة اللعب
# ======================================================================
func _process(delta: float) -> void:
	if state == "play":
		update_play(delta)
	if storm_vis > 0.0:
		storm_vis -= delta
	for m in msgs:
		m["ttl"] -= delta
	msgs = msgs.filter(func(m): return m["ttl"] > 0.0)
	queue_redraw()


func update_play(delta: float) -> void:
	var steer := 0.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		steer -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		steer += 1.0
	heading += steer * 1.2 * delta

	var time_mult := 4.0 if Input.is_key_pressed(KEY_SHIFT) else 1.0
	var dt_h := delta * HOURS_PER_SEC * time_mult
	var walking := speed_mode > 0 and not camping

	if walking:
		var step := speed_per_hour() * dt_h
		pos += Vector2.from_angle(heading + drift) * step
		dist_walked += step
		drift += drift_bias * dt_h + randfn(0.0, 0.035) * sqrt(dt_h)
		if pos.distance_to(last_trail_pos) > 45.0:
			trail.append(pos)
			last_trail_pos = pos
			if trail.size() > 400:
				trail.pop_front()

	sim(dt_h, walking)
	total_hours += dt_h
	check_features()

	if walking:
		hour_accum += dt_h
		while hour_accum >= 1.0:
			hour_accum -= 1.0
			event_cd -= 1.0
			if event_cd <= 0.0 and randf() < 0.08:
				event_cd = 4.0
				start_event(pick_random_event())
				break

	if morale > 40.0:
		mutiny_done = false
	if state == "play" and morale < 15.0 and not mutiny_done:
		mutiny_done = true
		start_event(Events.mutiny())

	if state == "play":
		check_end()


func speed_per_hour() -> float:
	var base := 450.0 if speed_mode == 2 else 300.0
	var f := (0.55 + 0.45 * camel_health / 100.0) * (0.6 + 0.4 * float(camels) / float(START_CAMELS)) * (0.5 + 0.5 * crew_health / 100.0)
	return base * f


func temperature() -> float:
	var hod := fposmod(total_hours, 24.0)
	return 31.0 + 14.0 * sin(TAU * (hod - 9.0) / 24.0)


func is_night() -> bool:
	var hod := fposmod(total_hours, 24.0)
	return hod >= 19.0 or hod < 5.0


func visibility() -> float:
	return 110.0 if is_night() else 260.0


# محاكاة الاستهلاك والإنهاك خلال dt ساعة لعبية
func sim(dt: float, walking: bool) -> void:
	var temp := temperature()
	var hot := maxf(0.0, temp - 36.0)
	var wmult := 1.0 + hot * 0.06
	if walking:
		wmult *= 1.25 if speed_mode == 2 else 1.1
	else:
		wmult *= 0.8

	water -= float(crew) * 3.0 * wmult * dt / 24.0
	food -= float(crew) * 0.8 * dt / 24.0
	camel_thirst -= (8.0 + hot * (2.0 if walking else 0.6)) * dt / 24.0

	if walking and hot > 0.0:
		crew_health -= hot * 0.12 * dt
		camel_health -= hot * 0.10 * dt

	if water <= 0.0:
		water = 0.0
		crew_health -= 5.0 * dt
		morale -= 2.0 * dt
	if food <= 0.0:
		food = 0.0
		crew_health -= 1.5 * dt
	if camel_thirst <= 0.0:
		camel_thirst = 0.0
		camel_health -= 4.0 * dt

	if not walking:
		if water > 0.0 and food > 0.0:
			crew_health += 1.2 * dt
			morale += 0.8 * dt
		if camel_thirst > 20.0:
			camel_health += 0.8 * dt

	if water < float(crew) * 6.0:
		morale -= 0.5 * dt
	if crew_health < 40.0:
		morale -= 0.4 * dt

	crew_health = clampf(crew_health, 0.0, 100.0)
	camel_health = clampf(camel_health, 0.0, 100.0)
	camel_thirst = clampf(camel_thirst, 0.0, 100.0)
	morale = clampf(morale, 0.0, 100.0)

	if crew_health <= 0.0 and crew > 0:
		crew -= 1
		crew_health = 55.0
		morale = maxf(0.0, morale - 12.0)
		add_msg("توفي أحد أفراد القافلة...", 10.0)
	if camel_health <= 0.0 and camels > 0:
		camels -= 1
		camel_health = 60.0
		morale = maxf(0.0, morale - 6.0)
		add_msg("نفق أحد الجمال.", 8.0)


func pass_time(h: float) -> void:
	var steps := maxi(1, int(ceil(h / 0.5)))
	var dt := h / float(steps)
	for i in steps:
		sim(dt, false)
		total_hours += dt


# ======================================================================
#  توليد العالم
# ======================================================================
func h2(x: int, y: int, s: int) -> float:
	var n: int = x * 374761393 + y * 668265263 + s * 2246822519 + seed_val * 3266489917
	n = (n ^ (n >> 13)) * 1274126177
	n = n ^ (n >> 16)
	return float(n & 0xFFFFFF) / 16777216.0


func feature_at(cx: int, cy: int) -> Dictionary:
	if h2(cx, cy, 1) > 0.24:
		return {}
	var p := Vector2((float(cx) + h2(cx, cy, 2)) * CELL, (float(cy) + h2(cx, cy, 3)) * CELL)
	var t := h2(cx, cy, 4)
	var kind := "ruins"
	if t < 0.28:
		kind = "well"
	elif t < 0.50:
		kind = "bones"
	elif t < 0.70:
		kind = "camp"
	elif t < 0.88:
		kind = "rock"
	return {"kind": kind, "pos": p}


func kind_name(kind: String) -> String:
	match kind:
		"well":
			return "بئر"
		"bones":
			return "بقايا مسافرين"
		"camp":
			return "مخيم مهجور"
		"rock":
			return "صخرة ظليلة"
	return "أطلال قديمة"


func check_features() -> void:
	var vis := visibility()
	var cx0 := int(floor(pos.x / CELL))
	var cy0 := int(floor(pos.y / CELL))
	near_key = null
	var best := 1e9
	for cx in range(cx0 - 1, cx0 + 2):
		for cy in range(cy0 - 1, cy0 + 2):
			var f := feature_at(cx, cy)
			if f.is_empty():
				continue
			var key := Vector2i(cx, cy)
			var d := pos.distance_to(f["pos"])
			if d <= vis and not discovered.has(key):
				discovered[key] = f
				add_msg("لمحتم شيئاً في الأفق: %s" % kind_name(f["kind"]), 6.0)
			if discovered.has(key) and not used.has(key) and d < 80.0 and d < best:
				best = d
				near_key = key


func interact() -> void:
	if near_key == null:
		add_msg("لا يوجد ما يمكن تفتيشه هنا.", 3.0)
		return
	var f: Dictionary = discovered[near_key]
	used[near_key] = true
	start_event(Events.feature_event(f["kind"]))


# ======================================================================
#  الملاحة: رصد الشمس والنجوم
# ======================================================================
func do_sight() -> void:
	var hod := fposmod(total_hours, 24.0)
	var err := 0.0
	if is_night():
		err = 3.0
	elif hod >= 6.5 and hod <= 17.5:
		err = 12.0
	else:
		add_msg("الضوء لا يكفي للرصد الآن (فجر أو غروب). انتظروا قليلاً.", 5.0)
		return
	# الاتجاه الحقيقي الذي تسيرون فيه فعلاً
	heading += drift
	drift = 0.0
	var actual := fposmod(rad_to_deg(heading) + 90.0, 360.0)
	ref_compass_deg = actual + randf_range(-err, err)
	ref_heading = heading
	has_ref = true
	last_sight_hours = total_hours
	var src := "النجوم" if is_night() else "الشمس"
	add_msg("رصد %s: القافلة تتجه نحو %s (≈%d°) بهامش خطأ ±%d°." % [src, dir_name(ref_compass_deg), int(fposmod(ref_compass_deg, 360.0)), int(err)], 10.0)
	pass_time(0.25)


func est_bearing() -> float:
	return fposmod(ref_compass_deg + rad_to_deg(heading - ref_heading), 360.0)


func dir_name(deg: float) -> String:
	var names := ["الشمال", "الشمال الشرقي", "الشرق", "الجنوب الشرقي", "الجنوب", "الجنوب الغربي", "الغرب", "الشمال الغربي"]
	var idx := int(round(fposmod(deg, 360.0) / 45.0)) % 8
	return names[idx]


func set_hint(precision: float) -> void:
	var v := dest - pos
	var err_deg := 5.0 if precision <= 1.0 else 9.0
	var km_err := 0.1 if precision <= 1.0 else 0.15
	var comp := fposmod(rad_to_deg(v.angle()) + 90.0, 360.0) + randf_range(-err_deg, err_deg)
	var km := int(round(v.length() / 100.0 * randf_range(1.0 - km_err, 1.0 + km_err)))
	hint_text = "معلومة جديدة: الواحة نحو %s (≈%d°) وتبعد قرابة %d كم." % [dir_name(comp), int(fposmod(comp, 360.0)), km]


func water_camels() -> void:
	if water < 20.0:
		add_msg("لا يكفي الماء لسقي الجمال.", 4.0)
		return
	water -= 20.0
	camel_thirst = minf(100.0, camel_thirst + 45.0)
	add_msg("سقيتم الجمال 20 لتراً.", 4.0)


# ======================================================================
#  الأحداث
# ======================================================================
func pick_random_event() -> Dictionary:
	var pool: Array = []
	var total := 0.0
	for e in Events.random_events():
		var c: String = e["cond"]
		if c == "night" and not is_night():
			continue
		if c == "day" and is_night():
			continue
		var w: float = e["weight"]
		if e["id"] == "argument" and morale < 60.0:
			w *= 3.0
		pool.append([e, w])
		total += w
	var r := randf() * total
	for pw in pool:
		r -= pw[1]
		if r <= 0.0:
			return pw[0]
	return pool[0][0]


func start_event(e: Dictionary) -> void:
	cur_event = e
	state = "event"


func choose_option(i: int) -> void:
	var opts: Array = cur_event["options"]
	if i < 0 or i >= opts.size():
		return
	var outcomes: Array = opts[i]["outcomes"]
	var r := randf()
	var acc := 0.0
	var pick: Dictionary = outcomes[outcomes.size() - 1]
	for oc in outcomes:
		acc += float(oc["p"])
		if r <= acc:
			pick = oc
			break
	result_text = pick["text"]
	result_lines = apply_fx(pick["fx"])
	if cur_event["id"] == "storm":
		storm_vis = 4.0
	state = "result"


func delta_line(label: String, v: float, unit: String) -> String:
	var sign_s := "+" if v >= 0.0 else "-"
	return "%s: %s%d %s" % [label, sign_s, int(round(absf(v))), unit]


func apply_fx(fx: Dictionary) -> Array:
	var lines: Array = []
	for k in fx.keys():
		var v := float(fx[k])
		if k == "hours":
			pass_time(v)
			lines.append("الوقت: +%s ساعة" % str(snappedf(v, 0.1)))
		elif k == "water":
			water = clampf(water + v, 0.0, 400.0)
			lines.append(delta_line("الماء", v, "لتر"))
		elif k == "food":
			food = clampf(food + v, 0.0, 300.0)
			lines.append(delta_line("الطعام", v, "كغ"))
		elif k == "crew_health":
			crew_health = clampf(crew_health + v, 0.0, 100.0)
			lines.append(delta_line("صحة الطاقم", v, "%"))
		elif k == "camel_health":
			camel_health = clampf(camel_health + v, 0.0, 100.0)
			lines.append(delta_line("صحة الجمال", v, "%"))
		elif k == "camel_thirst":
			camel_thirst = clampf(camel_thirst + v, 0.0, 100.0)
			lines.append(delta_line("ارتواء الجمال", v, "%"))
		elif k == "morale":
			morale = clampf(morale + v, 0.0, 100.0)
			lines.append(delta_line("المعنويات", v, "%"))
		elif k == "crew":
			crew = maxi(0, crew + int(v))
			lines.append(delta_line("أفراد الطاقم", v, ""))
		elif k == "camels":
			camels = maxi(0, camels + int(v))
			lines.append(delta_line("الجمال", v, ""))
		elif k == "drift":
			drift += randf_range(-1.0, 1.0) * v
		elif k == "hint":
			set_hint(v)
			lines.append("حصلتم على معلومة عن موقع الواحة.")
	return lines


func after_result() -> void:
	check_end()
	if state == "result":
		state = "play"


func check_end() -> void:
	if crew <= 0:
		finish(false, "هلك آخر أفراد القافلة في الصحراء. ابتلعت الرمال آثارهم.")
	elif pos.distance_to(dest) < WIN_RADIUS:
		finish(true, "بعد رحلة مضنية بلا خريطة، لاحت النخيل والماء أمامكم. نجوتم.")


func finish(w: bool, reason: String) -> void:
	won = w
	end_reason = reason
	state = "end"


func add_msg(text: String, ttl: float) -> void:
	msgs.append({"text": text, "ttl": ttl})
	if msgs.size() > 6:
		msgs.pop_front()


# ======================================================================
#  الإدخال
# ======================================================================
func _unhandled_key_input(event: InputEvent) -> void:
	var ke := event as InputEventKey
	if ke == null or not ke.pressed or ke.echo:
		return
	var k: int = ke.keycode
	if state == "title":
		if k == KEY_ENTER or k == KEY_KP_ENTER or k == KEY_SPACE:
			new_game()
	elif state == "play":
		handle_play_key(k)
	elif state == "event":
		if k >= KEY_1 and k <= KEY_9:
			choose_option(k - KEY_1)
	elif state == "result":
		if k == KEY_SPACE or k == KEY_ENTER or k == KEY_KP_ENTER:
			after_result()
	elif state == "end":
		if k == KEY_R:
			state = "title"


func handle_play_key(k: int) -> void:
	if k == KEY_W or k == KEY_UP:
		speed_mode = mini(speed_mode + 1, 2)
		camping = false
	elif k == KEY_S or k == KEY_DOWN:
		speed_mode = maxi(speed_mode - 1, 0)
	elif k == KEY_SPACE:
		camping = not camping
		if camping:
			add_msg("نصبتم الخيام وبدأتم الاستراحة.", 4.0)
		else:
			speed_mode = maxi(speed_mode, 1)
			add_msg("رفعتم الخيام وتابعتم المسير.", 4.0)
	elif k == KEY_Q:
		do_sight()
	elif k == KEY_E:
		interact()
	elif k == KEY_C:
		water_camels()


# ======================================================================
#  الرسم
# ======================================================================
func txt(text: String, x: float, y: float, size: int = 18, col: Color = Color.WHITE, w: float = -1.0, align: HorizontalAlignment = HORIZONTAL_ALIGNMENT_LEFT) -> void:
	draw_string(font, Vector2(x, y), text, align, w, size, col, TextServer.JUSTIFICATION_NONE, TextServer.DIRECTION_RTL)


func mtxt(text: String, x: float, y: float, w: float, size: int, col: Color, align: HorizontalAlignment = HORIZONTAL_ALIGNMENT_RIGHT) -> void:
	draw_multiline_string(font, Vector2(x, y), text, align, w, size, -1, col, TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND, TextServer.JUSTIFICATION_NONE, TextServer.DIRECTION_RTL)


func msize(text: String, w: float, size: int, align: HorizontalAlignment = HORIZONTAL_ALIGNMENT_RIGHT) -> Vector2:
	return font.get_multiline_string_size(text, align, w, size, -1, TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND, TextServer.JUSTIFICATION_NONE, TextServer.DIRECTION_RTL)


# العالم يدور حول القافلة: اتجاه سيرها الفعلي دائماً إلى الأعلى،
# فلا يعرف اللاعب الاتجاه المطلق إلا بالرصد.
func w2s(p: Vector2, sz: Vector2) -> Vector2:
	return sz * 0.5 + Vector2(0.0, 120.0) + (p - pos).rotated(-PI * 0.5 - (heading + drift))


func _draw() -> void:
	var sz := get_viewport_rect().size
	if state == "title":
		draw_rect(Rect2(Vector2.ZERO, sz), Color(0.1, 0.09, 0.14))
		draw_panel(sz, title_blocks())
		return
	draw_world(sz)
	draw_hud(sz)
	if state == "event":
		draw_panel(sz, event_blocks())
	elif state == "result":
		draw_panel(sz, result_blocks())
	elif state == "end":
		draw_panel(sz, end_blocks())


func gold() -> Color:
	return Color(1.0, 0.82, 0.4)


func title_blocks() -> Array:
	return [
		{"t": "قافلة الرمال", "s": 44, "c": gold(), "gap": 18.0},
		{"t": "فقدتم دليلكم العجوز في عاصفة رملية وضاعت معه الخريطة. تقودون الآن ستة رجال وخمسة جمال عبر صحراء لا ترحم نحو واحة لا تعرفون موضعها بدقة. لا خريطة، لا بوصلة، لا إشارة هاتف. معكم ما تحملونه من ماء وطعام، وحدس القائد، وما تقوله الشمس والنجوم.", "s": 22, "c": Color.WHITE, "gap": 18.0},
		{"t": "A / D  أو  ← →  :  توجيه القافلة\nW / S  أو  ↑ ↓  :  تغيير السرعة\nSpace  :  التخييم / المتابعة\nQ  :  رصد الشمس (نهاراً) أو النجوم (ليلاً)\nE  :  تفتيش ما وجدتموه\nC  :  سقي الجمال من مخزونكم\nShift  :  تسريع الوقت", "s": 20, "c": Color(0.85, 0.85, 0.9), "gap": 18.0},
		{"t": "اضغط Enter للبدء", "s": 24, "c": gold(), "gap": 0.0},
	]


func event_blocks() -> Array:
	var blocks: Array = [
		{"t": cur_event["title"], "s": 30, "c": gold(), "gap": 14.0},
		{"t": cur_event["text"], "s": 22, "c": Color.WHITE, "gap": 20.0},
	]
	var opts: Array = cur_event["options"]
	for i in opts.size():
		blocks.append({"t": "%d - %s" % [i + 1, opts[i]["label"]], "s": 21, "c": Color(0.75, 0.9, 1.0), "gap": 10.0})
	return blocks


func result_blocks() -> Array:
	var blocks: Array = [
		{"t": "النتيجة", "s": 28, "c": gold(), "gap": 12.0},
		{"t": result_text, "s": 22, "c": Color.WHITE, "gap": 14.0},
	]
	if result_lines.size() > 0:
		blocks.append({"t": "\n".join(result_lines), "s": 19, "c": Color(0.8, 0.95, 0.8), "gap": 14.0})
	blocks.append({"t": "اضغط Space للمتابعة", "s": 20, "c": gold(), "gap": 0.0})
	return blocks


func end_blocks() -> Array:
	var days := int(total_hours / 24.0) + 1
	var stats := "الأيام: %d\nالناجون: %d من %d\nالجمال المتبقية: %d\nالماء المتبقي: %d لتر\nالمسافة المقطوعة: %.1f كم" % [days, crew, START_CREW, camels, int(water), dist_walked / 100.0]
	return [
		{"t": "وصلتم الواحة!" if won else "انتهت الرحلة", "s": 40, "c": Color(0.5, 0.95, 0.5) if won else Color(1.0, 0.45, 0.4), "gap": 16.0},
		{"t": end_reason, "s": 22, "c": Color.WHITE, "gap": 16.0},
		{"t": stats, "s": 20, "c": Color(0.9, 0.9, 0.95), "gap": 16.0},
		{"t": "اضغط R للعودة إلى الشاشة الرئيسية", "s": 20, "c": gold(), "gap": 0.0},
	]


func draw_panel(sz: Vector2, blocks: Array) -> void:
	draw_rect(Rect2(Vector2.ZERO, sz), Color(0, 0, 0, 0.55))
	var pw := minf(sz.x - 60.0, 860.0)
	var iw := pw - 60.0
	var heights: Array = []
	var total := 60.0
	for b in blocks:
		var hh: float = msize(b["t"], iw, b["s"]).y
		heights.append(hh)
		total += hh + float(b["gap"])
	var px := (sz.x - pw) * 0.5
	var py := maxf(10.0, (sz.y - total) * 0.5)
	draw_rect(Rect2(px, py, pw, total), Color(0.13, 0.1, 0.07, 0.96))
	draw_rect(Rect2(px, py, pw, total), Color(0.8, 0.6, 0.3), false, 2.0)
	var y := py + 30.0
	for i in blocks.size():
		var blk: Dictionary = blocks[i]
		var s: int = blk["s"]
		mtxt(blk["t"], px + 30.0, y + font.get_ascent(s), iw, s, blk["c"])
		y += float(heights[i]) + float(blk["gap"])


func draw_world(sz: Vector2) -> void:
	var hod := fposmod(total_hours, 24.0)
	var light := 0.15
	if hod > 6.0 and hod < 18.0:
		light = 0.15 + 0.85 * sin(PI * (hod - 6.0) / 12.0)
	var base := Color(0.10, 0.11, 0.19).lerp(Color(0.87, 0.73, 0.46), light)
	draw_rect(Rect2(Vector2.ZERO, sz), base)
	draw_dunes(sz, base)

	var rad := sz.length() * 0.5 + 200.0
	for p in trail:
		if pos.distance_to(p) < rad:
			draw_circle(w2s(p, sz), 2.5, Color(0.35, 0.27, 0.15, 0.55))

	for key in discovered.keys():
		var f: Dictionary = discovered[key]
		if pos.distance_to(f["pos"]) < rad:
			draw_feature(f, sz, used.has(key))

	var dd := pos.distance_to(dest)
	if dd < visibility() * 1.8:
		var s := w2s(dest, sz)
		draw_circle(s, 46.0, Color(0.2, 0.45, 0.25, 0.9))
		draw_circle(s, 24.0, Color(0.25, 0.55, 0.8))
		for a in range(5):
			draw_circle(s + Vector2.from_angle(float(a) * 1.3) * 34.0, 9.0, Color(0.15, 0.6, 0.2))

	draw_caravan(sz)

	if storm_vis > 0.0:
		var a := minf(1.0, storm_vis / 2.0)
		draw_rect(Rect2(Vector2.ZERO, sz), Color(0.8, 0.6, 0.35, 0.6 * a))
		for i in 40:
			var y := randf() * sz.y
			var x := randf() * sz.x
			draw_line(Vector2(x, y), Vector2(x + 90.0, y + 10.0), Color(0.95, 0.85, 0.6, 0.5 * a), 2.0)


func draw_dunes(sz: Vector2, base: Color) -> void:
	var cs := 280.0
	var rad := sz.length() * 0.5 + 250.0
	var x0 := int(floor((pos.x - rad) / cs))
	var x1 := int(floor((pos.x + rad) / cs))
	var y0 := int(floor((pos.y - rad) / cs))
	var y1 := int(floor((pos.y + rad) / cs))
	var dark := base.darkened(0.16)
	var lite := base.lightened(0.1)
	for cx in range(x0, x1 + 1):
		for cy in range(y0, y1 + 1):
			var r1 := h2(cx, cy, 11)
			var r2 := h2(cx, cy, 12)
			var r3 := h2(cx, cy, 13)
			var c := Vector2((float(cx) + r1) * cs, (float(cy) + r2) * cs)
			var dv := Vector2.from_angle(-0.45 + (r3 - 0.5) * 0.4)
			var nv := dv.orthogonal()
			var ln := 90.0 + r1 * 120.0
			var pts := PackedVector2Array()
			var pts2 := PackedVector2Array()
			for i in range(-2, 3):
				var tt := float(i) / 2.0
				var off := nv * sin(tt * PI) * 16.0 * (r2 - 0.3)
				var wp := c + dv * tt * ln + off
				pts.append(w2s(wp, sz))
				pts2.append(w2s(wp + nv * 5.0, sz))
			draw_polyline(pts, dark, 2.5, true)
			draw_polyline(pts2, lite, 1.5, true)


func draw_feature(f: Dictionary, sz: Vector2, is_used: bool) -> void:
	var s := w2s(f["pos"], sz)
	var kind: String = f["kind"]
	var a := 0.5 if is_used else 1.0
	if kind == "well":
		draw_circle(s, 14.0, Color(0.35, 0.3, 0.25, a))
		draw_circle(s, 9.0, Color(0.2, 0.45, 0.7, a))
	elif kind == "bones":
		var bc := Color(0.95, 0.93, 0.85, a)
		draw_line(s + Vector2(-10, -4), s + Vector2(10, 4), bc, 3.0)
		draw_line(s + Vector2(-10, 4), s + Vector2(10, -4), bc, 3.0)
		draw_circle(s + Vector2(0, -10), 5.0, bc)
	elif kind == "camp":
		draw_colored_polygon(PackedVector2Array([s + Vector2(-14, 10), s + Vector2(14, 10), s + Vector2(0, -14)]), Color(0.45, 0.3, 0.2, a))
	elif kind == "rock":
		draw_colored_polygon(PackedVector2Array([s + Vector2(-16, 10), s + Vector2(-8, -10), s + Vector2(8, -12), s + Vector2(16, 10)]), Color(0.4, 0.38, 0.36, a))
	else:
		draw_rect(Rect2(s + Vector2(-14, -10), Vector2(10, 20)), Color(0.5, 0.45, 0.4, a))
		draw_rect(Rect2(s + Vector2(4, -4), Vector2(10, 14)), Color(0.5, 0.45, 0.4, a))
	txt(kind_name(kind), s.x - 60.0, s.y + 32.0, 14, Color(1, 1, 1, 0.85 * a), 120.0, HORIZONTAL_ALIGNMENT_CENTER)


func draw_caravan(sz: Vector2) -> void:
	var c := sz * 0.5 + Vector2(0.0, 120.0)
	for i in camels:
		var p := c + Vector2(0.0, float(i) * 28.0)
		draw_circle(p, 9.0, Color(0.42, 0.28, 0.16))
		draw_circle(p + Vector2(0.0, -10.0), 5.0, Color(0.5, 0.35, 0.2))
	for j in crew:
		var side := -18.0 if j % 2 == 0 else 18.0
		var p2 := c + Vector2(side, float(floori(j * 0.5)) * 38.0 + 8.0)
		draw_circle(p2, 4.0, Color(0.92, 0.9, 0.85))


func bar(label: String, ratio: float, valtxt: String, x: float, y: float) -> void:
	var r := clampf(ratio, 0.0, 1.0)
	txt(label, x, y + 14.0, 16, Color(1, 1, 1, 0.95), 120.0, HORIZONTAL_ALIGNMENT_RIGHT)
	var bx := x + 130.0
	draw_rect(Rect2(bx, y, 170.0, 18.0), Color(0, 0, 0, 0.5))
	var col := Color(0.85, 0.25, 0.2).lerp(Color(0.3, 0.8, 0.35), r)
	draw_rect(Rect2(bx, y, 170.0 * r, 18.0), col)
	txt(valtxt, bx, y + 14.0, 14, Color.WHITE, 170.0, HORIZONTAL_ALIGNMENT_CENTER)


func draw_hud(sz: Vector2) -> void:
	# أشرطة الموارد (أعلى اليسار)
	draw_rect(Rect2(6.0, 6.0, 312.0 + 6.0, 6.0 * 31.0 + 10.0), Color(0, 0, 0, 0.38))
	var y := 14.0
	bar("الماء", water / 140.0, "%d لتر" % int(water), 12.0, y)
	y += 30.0
	bar("الطعام", food / 70.0, "%d كغ" % int(food), 12.0, y)
	y += 30.0
	bar("صحة الطاقم", crew_health / 100.0, "%d%%" % int(crew_health), 12.0, y)
	y += 30.0
	bar("صحة الجمال", camel_health / 100.0, "%d%%" % int(camel_health), 12.0, y)
	y += 30.0
	bar("ارتواء الجمال", camel_thirst / 100.0, "%d%%" % int(camel_thirst), 12.0, y)
	y += 30.0
	bar("المعنويات", morale / 100.0, "%d%%" % int(morale), 12.0, y)

	# معلومات عامة (أعلى اليمين)
	var day := int(total_hours / 24.0) + 1
	var hod := fposmod(total_hours, 24.0)
	var hh := int(hod)
	var mm := int((hod - float(hh)) * 60.0)
	var speed_names: Array = ["متوقفة", "بطيئة", "عادية"]
	var speed_label: String = "التخييم" if camping else String(speed_names[speed_mode])
	var compass := "الاتجاه: مجهول (اضغط Q للرصد)"
	if has_ref:
		var est := est_bearing()
		compass = "الاتجاه: %s (%d°) - قبل %d س" % [dir_name(est), int(est), int(total_hours - last_sight_hours)]
	var info := "اليوم %d - %02d:%02d\nالحرارة: %d°م\nالطاقم: %d   الجمال: %d\nالمقطوع: %.1f كم\nالسرعة: %s\n%s" % [day, hh, mm, int(temperature()), crew, camels, dist_walked / 100.0, speed_label, compass]
	draw_rect(Rect2(sz.x - 396.0, 6.0, 390.0, 178.0), Color(0, 0, 0, 0.38))
	mtxt(info, sz.x - 386.0, 30.0, 370.0, 18, Color.WHITE)

	# الرسائل (أسفل اليسار)
	var my := sz.y - 50.0
	for i in range(msgs.size() - 1, -1, -1):
		var m: Dictionary = msgs[i]
		var a := minf(1.0, float(m["ttl"]))
		draw_rect(Rect2(6.0, my - 20.0, 520.0, 26.0), Color(0, 0, 0, 0.4 * a))
		txt(m["text"], 12.0, my - 1.0, 16, Color(1, 1, 1, a), 508.0, HORIZONTAL_ALIGNMENT_RIGHT)
		my -= 30.0

	# شائعة الدليل والمعلومات (أسفل اليمين)
	var note := rumor_text
	if hint_text != "":
		note += "\n" + hint_text
	var nh := msize(note, 400.0, 16).y + 16.0
	draw_rect(Rect2(sz.x - 426.0, sz.y - 40.0 - nh, 420.0, nh), Color(0, 0, 0, 0.4))
	mtxt(note, sz.x - 416.0, sz.y - 40.0 - nh + 8.0 + font.get_ascent(16), 400.0, 16, Color(1.0, 0.9, 0.65))

	if near_key != null and state == "play":
		var f: Dictionary = discovered[near_key]
		txt("اضغط E لتفتيش: %s" % kind_name(f["kind"]), 0.0, sz.y - 76.0, 22, gold(), sz.x, HORIZONTAL_ALIGNMENT_CENTER)

	txt("A/D توجيه  -  W/S السرعة  -  Space تخييم  -  Q رصد  -  E تفتيش  -  C سقي الجمال  -  Shift تسريع", 0.0, sz.y - 12.0, 14, Color(1, 1, 1, 0.75), sz.x, HORIZONTAL_ALIGNMENT_CENTER)
