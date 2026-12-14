class_name DrawBackground
extends Node2D

# Самый нижний слой полотна. Вся логика рисования заднего фона живёт здесь.
#
# Порядок слоёв полотна (снизу вверх):
#   1. фон заполнения   — заливка целых клеток (DrawBackground, _draw)
#   2. фон текстурой    — чанки-маски с шейдером (DrawBackground, дети-чанки)
#   3. сетка            — GridBackground (рисует только линии сетки)
#   4. токены           — DrawingCanvas (MapToken, z_index 0)
#   5. рисование кистью — DrawingCanvas (Line2D, z_index 10 — поверх токенов)
#
# Слой 2 построен по идее наброска InfiniteCanvas/Chunk/reveal_shader:
# растр не хранится «пиксель в пиксель», а собирается шейдером из МАСОК.
# Каждый чанк 256×256 — это Sprite2D с шейдером (см. TextureChunk.gd):
#   * live-маска   — активная текстура, которой рисуют сейчас; мягкая круглая
#                    кисть blend_rect'ится прямо в изображение маски;
#   * baked-снимок — всё, что нарисовано ниже (RGBA): запекается при смене
#                    активной текстуры, повторяя математику шейдера на CPU.
# Текстуры повторяются по миру прямо в шейдере (мир-фиксированное бесшовное
# тайлирование) — штрих обновляет лишь несколько пикселей маски. «Запекание +
# активный слой» позволяют рисовать любое число текстур без артефактов (в
# наброске было ровно 2 слота A/B + маска приоритета).
#
# Каждый штрих — это действие bg_draw (список точек, ширина, прозрачность,
# текстура байтами); стирание — bg_erase (точки, ширина). Откат/повтор и загрузка
# сохранёнки переигрывают весь список применённых действий (_applied) в порядке
# применения — пиксели всегда совпадают на всех устройствах.

const CHUNK_SIZE: int = 256
const REVEAL_SHADER: Shader = preload("res://scripts/reveal_shader.gdshader")

# Слой 1: заливка клеток (инструмент «заливка клетки» добавим позже — слой готов).
# Ключ: "cx,cy" в координатах клеток сетки.
const FILL_CELL_SIZE: float = 128.0
var fill_cells: Dictionary = {}  # "cx,cy" -> {"texture": Texture2D, "opacity": float}

# --- Слой 2: чанки текстурного фона ---
var chunks: Dictionary = {}        # Vector2i -> TextureChunk
var _applied: Array = []           # применённые действия (bg_draw / bg_erase) в порядке применения
var _brush_cache: Dictionary = {}  # "radius@opacity" -> Image (круглая мягкая кисть)
var _tex_cache: Dictionary = {}    # texture_rel -> {"img": Image, "tex": ImageTexture}

# Незавершённые локальные штрихи: рисуются в маски сразу (для мгновенного отклика),
# а в _applied регистрируются только по окончании жеста (end_paint / end_erase).
var _paintings: Dictionary = {}    # handle -> {"trec": ..., "points": Array, ...}
var _paint_counter: int = 0
var _legacy_n: int = 0

func _draw() -> void:
	# Базовая заливка — цвет берём из GridBackground, чтобы настройки не дублировались
	var bg_c := Color(0.15, 0.15, 0.18, 1.0)
	var grid_bg := get_node_or_null("../GridBackground") as GridBackground
	if grid_bg:
		bg_c = grid_bg.bg_color
	var camera = get_viewport().get_camera_2d()
	if camera:
		var viewport_size = get_viewport_rect().size / camera.zoom
		var cam_pos = camera.global_position
		draw_rect(Rect2(cam_pos - viewport_size / 2, viewport_size), bg_c)

	# Слой 1: заливка клеток (под текстурными чанками)
	for key in fill_cells:
		var parts := String(key).split(",")
		if parts.size() != 2:
			continue
		var cx := int(parts[0])
		var cy := int(parts[1])
		var rec: Dictionary = fill_cells[key]
		var tex: Texture2D = rec.get("texture")
		if tex == null:
			continue
		var half := FILL_CELL_SIZE * 0.5
		var a := clampf(rec.get("opacity", 1.0), 0.0, 1.0)
		draw_texture_rect(tex,
			Rect2(cx * FILL_CELL_SIZE - half, cy * FILL_CELL_SIZE - half, FILL_CELL_SIZE, FILL_CELL_SIZE),
			false, Color(1, 1, 1, a))

	# Слой 2 (чанки) рисуется спрайтами-детьми — двигается вместе с камерой сам,
	# перерисовка здесь не нужна.

# Фон движется вместе с камерой (зум/пан) — перерисовка каждый кадр.
func _process(_delta: float) -> void:
	queue_redraw()

func fill_cell_key_at(pos: Vector2) -> String:
	return "%d,%d" % [floori(pos.x / FILL_CELL_SIZE), floori(pos.y / FILL_CELL_SIZE)]

func set_fill_cell(cx: int, cy: int, texture: Texture2D, opacity: float = 1.0) -> void:
	fill_cells["%d,%d" % [cx, cy]] = {"texture": texture, "opacity": opacity}
	queue_redraw()

func clear_fill_cell(cx: int, cy: int) -> void:
	fill_cells.erase("%d,%d" % [cx, cy])
	queue_redraw()

# --- Слой 2: чанки ---

# Декодирование текстуры штриха: сначала байты PNG (локальное рисование и сеть),
# затем файл в папке textures (если байтов нет — например, из сохранёнки).
func _decode_texture_image(texture_rel: String, texture_bytes: PackedByteArray) -> Image:
	if texture_bytes.size() > 0:
		var img := Image.new()
		if img.load_png_from_buffer(texture_bytes) == OK:
			return img
	if texture_rel != "":
		var path := NetworkManager.get_texture_path(texture_rel)
		if FileAccess.file_exists(path):
			var from_file := Image.load_from_file(path)
			if from_file != null and from_file.get_width() > 0:
				return from_file
	return null

# Кэш декодированных текстур: картинка (для запекания) и ImageTexture (для шейдера).
func _get_texture(texture_rel: String, texture_bytes: PackedByteArray) -> Dictionary:
	if _tex_cache.has(texture_rel):
		return _tex_cache[texture_rel]
	if texture_rel == "":
		return {}
	var img := _decode_texture_image(texture_rel, texture_bytes)
	if img == null or img.get_width() <= 0:
		return {}
	var tex := ImageTexture.create_from_image(img)
	var rec := {"img": img, "tex": tex}
	_tex_cache[texture_rel] = rec
	return rec

# Круглая кисть: белый круг («сколько активной текстуры видно») с мягким краем.
# Прозрачность штриха заложена в альфу кисти, поэтому blend_rect накапливает
# её в маске, и перекрывающиеся отпечатки не дают «колец».
func _build_brush(radius: int, opacity: float) -> Image:
	var key := "%d@%.3f" % [radius, opacity]
	if _brush_cache.has(key):
		return _brush_cache[key]
	var size := maxi(2, radius * 2)
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var c := Vector2(radius, radius)
	for y in size:
		for x in size:
			var d := Vector2(x, y).distance_to(c) / float(maxi(radius, 1))
			var t := clampf(1.0 - d, 0.0, 1.0)
			var a := t * t * (3.0 - 2.0 * t) * opacity  # smoothstep(1,0,d) * opacity
			img.set_pixel(x, y, Color(1, 1, 1, a))
	_brush_cache[key] = img
	return img

# Чанк по координатам тайла; при отсутствии — лениво создаётся.
func _get_or_create_chunk(tc: Vector2i, tex: ImageTexture, img: Image) -> TextureChunk:
	var ch: TextureChunk = chunks.get(tc)
	if ch == null or not is_instance_valid(ch):
		ch = TextureChunk.new()
		ch.position = Vector2(tc) * CHUNK_SIZE
		add_child(ch)
		ch.init_chunk(CHUNK_SIZE, tex, img, REVEAL_SHADER)
		chunks[tc] = ch
	return ch

# Впечатывает кисть в чанки, которых касается отпечаток. Если в чанке активен
# другой слой — сначала запекает композит (set_live_layer), затем красит маску.
func _paint_point(pos: Vector2, rel: String, trec: Dictionary, size: float, opacity: float) -> void:
	if trec.is_empty():
		return
	var img: Image = trec.get("img")
	var tex: ImageTexture = trec.get("tex")
	var radius := maxi(1, int(roundf(size * 0.5)))
	var brush := _build_brush(radius, clampf(opacity, 0.0, 1.0))
	var half := size * 0.5
	var t0 := Vector2i(floori((pos.x - half) / CHUNK_SIZE), floori((pos.y - half) / CHUNK_SIZE))
	var t1 := Vector2i(floori((pos.x + half) / CHUNK_SIZE), floori((pos.y + half) / CHUNK_SIZE))
	for ty in range(t0.y, t1.y + 1):
		for tx in range(t0.x, t1.x + 1):
			var tc := Vector2i(tx, ty)
			var ch := _get_or_create_chunk(tc, tex, img)
			if ch.live_rel != rel:
				ch.set_live_layer(rel, tex, img)
			ch.paint(pos - Vector2(tc * CHUNK_SIZE), brush, radius)

# Ластик фона: стирает только в уже нарисованных чанках (пустые не создаёт).
func erase_disk(pos: Vector2, width: float) -> void:
	var radius := maxf(1.0, width * 0.5)
	var t0 := Vector2i(floori((pos.x - radius) / CHUNK_SIZE), floori((pos.y - radius) / CHUNK_SIZE))
	var t1 := Vector2i(floori((pos.x + radius) / CHUNK_SIZE), floori((pos.y + radius) / CHUNK_SIZE))
	for ty in range(t0.y, t1.y + 1):
		for tx in range(t0.x, t1.x + 1):
			var tc := Vector2i(tx, ty)
			var ch: TextureChunk = chunks.get(tc)
			if ch != null and is_instance_valid(ch):
				ch.erase_circle(pos - Vector2(tc * CHUNK_SIZE), radius)

# Полный пересбор слоя из списка применённых действий (откат/повтор, отмена штриха,
# загрузка сохранёнки). Переигрывание точек воспроизводит и запекания — состояние
# чанков на всех устройствах получается идентичным.
func _rebuild_chunks() -> void:
	for ch in chunks.values():
		if is_instance_valid(ch):
			ch.free()
	chunks.clear()
	for a in _applied:
		match a.get("type", ""):
			"bg_draw":
				_paint_action(a)
			"bg_erase":
				_erase_action(a)

func _paint_action(action: Dictionary) -> void:
	var rel: String = action.get("texture_rel", "")
	var trec := _get_texture(rel, action.get("texture_bytes", PackedByteArray()))
	if trec.is_empty():
		return
	# Заливка замкнутого контура: вместо отпечатков — растровая заливка полигона
	if action.get("fill", false):
		var pts := PackedVector2Array(action.get("points", []))
		if pts.size() >= 3:
			_fill_mask_polygon(pts, rel, trec, clampf(action.get("opacity", 0.6), 0.0, 1.0))
		return
	var size: float = action.get("width", 64.0)
	var opacity: float = action.get("opacity", 0.6)
	for p in action.get("points", []):
		_paint_point(p, rel, trec, size, opacity)

func _erase_action(action: Dictionary) -> void:
	var width: float = action.get("width", 24.0)
	for p in action.get("points", []):
		erase_disk(p, width)

# --- Заливка замкнутого контура текстурой (инструмент «Фон» + чекбокс «Контур») ---
# Вершины полигона прижаты к узлам сетки (кратны FILL_CELL_SIZE). Заливка
# растровая: пиксели внутри полигона получают полную прозрачность маски
# (альфа = opacity), края — ровные по границе полигона, без отпечатков кисти.

# Завершение полигона: пиксели уже в масках — регистрируем bg_draw с fill=true.
func end_fill_polygon(points: PackedVector2Array, texture_rel: String, texture_bytes: PackedByteArray, opacity: float) -> Dictionary:
	var trec := _get_texture(texture_rel, texture_bytes)
	if trec.is_empty() or points.size() < 3:
		return {}
	var action := {
		"id": NetworkManager.new_action_id(),
		"type": "bg_draw",
		"stroke_id": NetworkManager.new_action_id(),
		"points": points,
		"texture_rel": texture_rel,
		"texture_bytes": texture_bytes,
		"width": 0.0,
		"opacity": clampf(opacity, 0.0, 1.0),
		"fill": true,
	}
	_paint_action(action)  # применяем сразу (пиксели в масках чанков)
	_applied.append(action)
	return action

# Растровая заливка полигона в маски затрагиваемых чанков.
func _fill_mask_polygon(points: PackedVector2Array, rel: String, trec: Dictionary, opacity: float) -> void:
	var img: Image = trec.get("img")
	var tex: ImageTexture = trec.get("tex")
	var min_p := points[0]
	var max_p := points[0]
	for p in points:
		min_p = min_p.min(p)
		max_p = max_p.max(p)
	var t0 := Vector2i(floori(min_p.x / CHUNK_SIZE), floori(min_p.y / CHUNK_SIZE))
	var t1 := Vector2i(floori(max_p.x / CHUNK_SIZE), floori(max_p.y / CHUNK_SIZE))
	for ty in range(t0.y, t1.y + 1):
		for tx in range(t0.x, t1.x + 1):
			var tc := Vector2i(tx, ty)
			var ch := _get_or_create_chunk(tc, tex, img)
			if ch.live_rel != rel:
				ch.set_live_layer(rel, tex, img)
			var ox := tc.x * CHUNK_SIZE
			var oy := tc.y * CHUNK_SIZE
			var x0 := maxi(0, floori(min_p.x - ox))
			var x1 := mini(CHUNK_SIZE - 1, ceili(max_p.x - ox))
			var y0 := maxi(0, floori(min_p.y - oy))
			var y1 := mini(CHUNK_SIZE - 1, ceili(max_p.y - oy))
			var changed := false
			for y in range(y0, y1 + 1):
				for x in range(x0, x1 + 1):
					var wp := Vector2(ox + x + 0.5, oy + y + 0.5)
					if Geometry2D.is_point_in_polygon(wp, points):
						var prev: Color = ch.live_img.get_pixel(x, y)
						if prev.a < opacity:
							ch.live_img.set_pixel(x, y, Color(1, 1, 1, opacity))
							changed = true
			if changed:
				ch.live_mask_tex.update(ch.live_img)

func _has_applied(id: String) -> bool:
	for a in _applied:
		if a.get("id", "") == id:
			return true
	return false

# --- Локальное рисование штрихом (палец/мышь) ---

func start_paint(texture_rel: String, texture_bytes: PackedByteArray, size: float, opacity: float, first_point: Vector2) -> String:
	var trec := _get_texture(texture_rel, texture_bytes)
	if trec.is_empty():
		return ""
	_paint_counter += 1
	var handle := "p%d" % _paint_counter
	_paintings[handle] = {
		"trec": trec,
		"points": [first_point],
		"texture_rel": texture_rel,
		"texture_bytes": texture_bytes,
		"width": size,
		"opacity": opacity,
	}
	_paint_point(first_point, texture_rel, trec, size, opacity)
	return handle

# Продолжение штриха: точки интерполируются между последней и текущей позицией —
# при быстром жесте между отпечатками не остаётся дыр (шаг ~1/5 диаметра).
func paint_extend(handle: String, pos: Vector2) -> void:
	if not _paintings.has(handle):
		return
	var rec: Dictionary = _paintings[handle]
	var pts: Array = rec.get("points", [])
	if pts.is_empty():
		return
	var last: Vector2 = pts[-1]
	var dist := last.distance_to(pos)
	if dist < 1.0:
		return
	var size: float = rec.get("width", 64.0)
	var step := maxf(4.0, size * 0.2)
	var n := int(dist / step)
	if n <= 0:
		return
	var dir := (pos - last) / dist
	var trec: Dictionary = rec.get("trec")
	var rel: String = rec.get("texture_rel", "")
	var opacity: float = rec.get("opacity", 0.6)
	for i in range(1, n + 1):
		var p := last + dir * step * i
		pts.append(p)
		_paint_point(p, rel, trec, size, opacity)

# Завершение штриха: пиксели уже в масках — только регистрируем действие.
# Возвращает bg_draw для отправки по сети ({} — штрих слишком короткий).
func end_paint(handle: String) -> Dictionary:
	if not _paintings.has(handle):
		return {}
	var rec: Dictionary = _paintings[handle]
	_paintings.erase(handle)
	var pts: Array = rec.get("points", [])
	if pts.size() < 2:
		# Короткий штрих (тап без движения) — убираем уже впечатанные пиксели
		_rebuild_chunks()
		return {}
	var action: Dictionary = {
		"id": NetworkManager.new_action_id(),
		"type": "bg_draw",
		"stroke_id": NetworkManager.new_action_id(),
		"points": pts,
		"texture_rel": rec.get("texture_rel", ""),
		"texture_bytes": rec.get("texture_bytes", PackedByteArray()),
		"width": rec.get("width", 64.0),
		"opacity": rec.get("opacity", 0.6),
	}
	_applied.append(action)
	return action

# Отмена текущего штриха (второй палец = жест): неотправленные пиксели снимаем
# пересборкой слоя из уже зарегистрированных действий.
func cancel_paint(handle: String) -> void:
	_paintings.erase(handle)
	_rebuild_chunks()

# --- Ластик фона (стирает только текстурный слой) ---

func end_erase(points: Array, width: float) -> Dictionary:
	if points.is_empty():
		return {}
	var action: Dictionary = {
		"id": NetworkManager.new_action_id(),
		"type": "bg_erase",
		"points": points,
		"width": width,
	}
	_applied.append(action)
	return action

# --- Сеть: применение / откат действий ---

func apply_bg_draw(action: Dictionary) -> void:
	var id: String = action.get("id", "")
	if id == "" or _has_applied(id):
		return
	if action.get("texture_bytes", PackedByteArray()).size() > 0:
		NetworkManager.save_texture_file(action.get("texture_rel", ""), action.get("texture_bytes", PackedByteArray()))
	_applied.append(action)
	_paint_action(action)

func revert_bg_draw(id: String) -> void:
	_remove_applied(id)
	_rebuild_chunks()

func apply_bg_erase(action: Dictionary) -> void:
	var id: String = action.get("id", "")
	if id == "" or _has_applied(id):
		return
	_applied.append(action)
	_erase_action(action)

func revert_bg_erase(id: String) -> void:
	_remove_applied(id)
	_rebuild_chunks()

# Убирает действие из списка. Для bg_draw дополнительно снимает «тени» старых
# фоновых ластиков (bg_erase с тем же stroke_id), чтобы они не рисовали пустоту.
func _remove_applied(id: String) -> void:
	var idx := -1
	for i in range(_applied.size()):
		if _applied[i].get("id", "") == id:
			idx = i
			break
	if idx < 0:
		return
	var entry: Dictionary = _applied[idx]
	if entry.get("type", "") == "bg_draw":
		var sid: String = entry.get("stroke_id", "")
		if sid != "":
			# Убираем и сам штрих, и «тени» старых фоновых ластиков этого штриха
			var kept: Array = []
			for a in _applied:
				if a.get("id", "") == id:
					continue
				if a.get("type", "") == "bg_erase" and a.get("stroke_id", "") == sid:
					continue
				kept.append(a)
			_applied = kept
		else:
			_applied.remove_at(idx)
	else:
		_applied.remove_at(idx)

# Ширина штриха по stroke_id (для приближённого восстановления старых ластиков).
func get_stroke_width(stroke_id: String) -> float:
	for a in _applied:
		if a.get("type", "") == "bg_draw" and a.get("stroke_id", "") == stroke_id:
			return a.get("width", 64.0)
	return 64.0

# --- Старые сохранёнки/клиенты: фоновый ластик по спискам точек ---
# Такие действия приходят как "erase" с kind=texture (old_points/segments).
# Удалённые точки превращаем в растровое стирание кругами по их позициям.

func apply_legacy_texture_erase(stroke_id: String, removed_points: Array, stroke_width: float) -> void:
	if stroke_id == "" or removed_points.is_empty():
		return
	_legacy_n += 1
	var action: Dictionary = {
		"id": "legacy_tex_%s_%d" % [stroke_id, _legacy_n],
		"type": "bg_erase",
		"stroke_id": stroke_id,
		"points": removed_points,
		"width": stroke_width,
	}
	_applied.append(action)
	_erase_action(action)

func revert_legacy_texture_erase(stroke_id: String) -> void:
	var kept: Array = []
	var changed := false
	for a in _applied:
		if a.get("type", "") == "bg_erase" and a.get("stroke_id", "") == stroke_id:
			changed = true
			continue
		kept.append(a)
	if changed:
		_applied = kept
		_rebuild_chunks()

# Очистка всего фонового слоя (при загрузке сохранённой сцены)
func free_all() -> void:
	for ch in chunks.values():
		if is_instance_valid(ch):
			ch.free()
	chunks.clear()
	fill_cells.clear()
	_applied.clear()
	_tex_cache.clear()
	_brush_cache.clear()
	_paintings.clear()
	queue_redraw()

# --- Снимок фона для сохранения сцены (состояние «как на поле», не шаги) ---
# Каждый существующий чанк превращается в PNG (запечённый композит + активный
# слой). Возвращает список {"tx","ty","img": base64}. Загрузка собирает чанки
# ровно в такое же состояние, поэтому пиксели после load совпадают.
func build_snapshot() -> Array:
	var out: Array = []
	for key in chunks:
		var ch: TextureChunk = chunks[key]
		if not is_instance_valid(ch):
			continue
		var tc: Vector2i = key
		var png := ch.composite_image().save_png_to_buffer()
		if not png.is_empty():
			out.append({"tx": tc.x, "ty": tc.y, "img": Marshalls.raw_to_base64(png)})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return (int(a.ty) < int(b.ty)) or (int(a.ty) == int(b.ty) and int(a.tx) < int(b.tx))
	)
	return out

func load_snapshot(list: Array) -> void:
	for rec in list:
		var tx: int = int(rec.get("tx", 0))
		var ty: int = int(rec.get("ty", 0))
		var png: PackedByteArray = Marshalls.base64_to_raw(str(rec.get("img", "")))
		if png.is_empty():
			continue
		var img := Image.new()
		if img.load_png_from_buffer(png) != OK:
			continue
		if chunks.has(Vector2i(tx, ty)):
			continue
		var ch := TextureChunk.new()
		ch.position = Vector2(tx * CHUNK_SIZE, ty * CHUNK_SIZE)
		add_child(ch)
		ch.init_from_image(CHUNK_SIZE, img, REVEAL_SHADER)
		chunks[Vector2i(tx, ty)] = ch
	queue_redraw()
