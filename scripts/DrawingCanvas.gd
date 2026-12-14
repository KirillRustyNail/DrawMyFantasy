class_name DrawingCanvas
extends Node2D

enum ToolMode { BRUSH, ERASER, TEXTURE, WALL }

@export var current_mode: ToolMode = ToolMode.BRUSH

var brush_color: Color = Color.BLACK
var brush_width: float = 6.0
var brush_cap_mode: Line2D.LineCapMode = Line2D.LINE_CAP_ROUND
var eraser_width: float = 24.0

# Режим «рисование по клеткам»: точки штриха прижимаются к граням клеток сетки.
# Привязка МЯГКАЯ: координата залипает на линии сетки только когда указатель
# рядом с ней (в пределах SNAP_TOLERANCE). Это позволяет ВЕСТИ линию вдоль грани
# клетки, не заполняя её: перпендикулярная координата фиксируется, вдоль грани
# движение свободное.
const GRID_CELL: float = 128.0  # размер клетки сетки (совпадает с GridBackground.cell_size)
const SNAP_TOLERANCE: float = 16.0  # зона притяжения к линии сетки (мировые единицы)
var snap_to_cells: bool = false

# Режим «замкнутый контур»: клики ставят вершины полигона (прижимаются к УЗЛАМ
# сетки — пересечениям линий), по замыкании область заливается цветом кисти
# (кисть) или выбранной текстурой (фон). Чекбоксы для кисти и фона раздельные.
var contour_mode: bool = false               # кисть: контур с заливкой цветом
var background_contour_mode: bool = false    # фон: контур с заливкой текстурой
var _contour_points: Array = []              # текущие вершины контура (мировые, у узлов сетки)
var _contour_tool: int = -1                  # ToolMode, которому принадлежит контур

# --- Текстурный фон (инструмент «Фон») ---
var texture_stamp: Texture2D               # выбранная текстура
var texture_rel: String = ""               # относительный путь в папке textures
var texture_bytes: PackedByteArray = PackedByteArray()  # для передачи по сети
var texture_opacity: float = 0.6
var texture_width: float = 64.0            # размер отпечатка

# --- Стены (инструмент «Стены») ---
# Рисование наподобии кисти: Line2D-штрих по граням сетки (мягкий снэп можно
# выключить чекбоксом «По клеткам» в окне стен), текстура стены тайлится вдоль
# линии (LINE_TEXTURE_TILE: высота текстуры = толщина стены). Действие "wall":
# точки, ширина, текстура байтами, тип соединения. Стираются обычным ластиком
# кисти (режет все Line2D с line_id).
var wall_stamp: Texture2D = null           # выбранная текстура стены
var wall_rel: String = ""                  # относительный путь в папке walls
var wall_bytes: PackedByteArray = PackedByteArray()  # для передачи по сети
var wall_width: float = 24.0               # толщина стены
var wall_contour_mode: bool = false        # «Контур»: замкнутая ломаная без заливки
var wall_snap_to_cells: bool = true        # «По клеткам»: прижимать штрих к граням клеток
enum WallJoinMode { NONE, ROUND, SQUARE, BEVEL }
var wall_join_mode: WallJoinMode = WallJoinMode.SQUARE  # соединение стен в углах
const WALL_Z_INDEX: int = 5                # слой: сетка(0) < стены < кисть(z 10)

# Слой фона (DrawBackground) — текстуры и заливка живут ТАМ, под сеткой.
# Порядок слоёв: заливка -> фон текстурой -> сетка -> токены -> рисование кистью.
var background: DrawBackground
var background_erase_mode: bool = false    # ластик фона (переключатель в панели «Фон»)

# Незавершённый локальный штрих «Фон»: handle в DrawBackground + точки ластика фона
var _paint_handle: String = ""
var _pending_erase_points: Array = []

var current_line: Line2D

var mouse_local_pos: Vector2 = Vector2.ZERO
var mouse_inside: bool = false
var mouse_has_moved: bool = false

# Мультитач: рисуем/стираем только одним пальцем, а 2+ пальца — это жест (зум/пан)
var active_touches: int = 0
var _touch_gesture_locked: bool = false

var token_ui: TokenUI
var object_ui: ObjectUI
var wall_ui: WallsUI           # библиотека стен (инструмент «Стены»)
var palette_ui: PaletteUI      # глобальная панель «Цвета» (UI-слой, левый нижний угол экрана)

# Режим размещения объекта (инструмент «Объекты»): объект выбран в библиотеке,
# но ещё не создан. Курсор — полупрозрачный силуэт (placing_ghost), объект
# появляется по клику на поле в точке клика. Повторный клик ставит ещё один.
var placing_object: String = ""        # относительный путь выбранного объекта
var placing_ghost: Control            # полупрозрачный силуэт под курсором
# Настройки «копии» (кнопка 📋 на объекте): цвет, поворот, размер и поцветная
# палитра сохраняются в режиме размещения — новые экземпляры создаются такими же
var placing_color: Color = Color.WHITE
var placing_rotation: float = 0.0
var placing_scale: Vector2 = MapObject.DEFAULT_OBJECT_SCALE
var placing_palette_sources: Array = []
var placing_palette_targets: Array = []

# UI-режим: при нажатии H скрываем весь интерфейс, кроме имён токенов
var ui_hidden: bool = false

# --- Реестры действий (что создано/изменено действием на ЭТОМ устройстве) ---
var applied_ids: Dictionary = {}        # action_id -> true (действие применено)
var nodes_by_action: Dictionary = {}    # action_id -> Array[Node]
var lines_by_id: Dictionary = {}        # line_id -> Line2D (канонический узел линии)
var tokens_by_id: Dictionary = {}       # token_id -> MapToken
var objects_by_id: Dictionary = {}      # object_id -> MapObject
var erased_lines: Dictionary = {}       # action_id -> Array[{node, old_points}]
var delete_graveyard: Dictionary = {}   # action_id -> данные удалённого токена
var object_graveyard: Dictionary = {}   # action_id -> данные удалённого объекта

# --- Ластик: накопление изменений за один жест (один экшен на весь штрих) ---
var erase_drag: Dictionary = {}         # line_id -> {"old_points": Array, "segments": Array}
var erase_drag_extras: Array = []

func _ready() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_HIDDEN)
	# Слой фона — соседний узел в сцене (стоит ДО GridBackground, рисуется под сеткой)
	background = get_parent().get_node_or_null("DrawBackground") as DrawBackground
	# Все изменения (рисование и токены) приходят как "действия"
	NetworkManager.action_received.connect(_on_action_received)
	NetworkManager.undo_command_received.connect(_on_undo_command_received)
	NetworkManager.redo_command_received.connect(_on_redo_command_received)
	NetworkManager.clear_scene_requested.connect(_clear_scene)
	NetworkManager.scene_snapshot_requested.connect(apply_snapshot)
	# Панель «Цвета» создаём отдельно: UI-слой (CanvasLayer) добавляется в сцену
	# ПОСЛЕ холста, поэтому ждём кадр, чтобы он уже существовал
	_setup_palette_ui.call_deferred()

func _setup_palette_ui() -> void:
	var scene_root = get_tree().current_scene
	if scene_root == null:
		return
	var ui_layer = scene_root.get_node_or_null("UI")
	if not ui_layer is CanvasLayer:
		return
	palette_ui = PaletteUI.new()
	palette_ui.name = "PalettePanel"
	palette_ui.visible = false
	ui_layer.add_child(palette_ui)
	# Позицию/размер панель считает сама: левый нижний угол, высота под список

# --- Палитра объекта: глобальная панель в левом нижнем углу экрана (НЕ привязана к объекту) ---

# Кнопка «🎨» на объекте: показать/скрыть палитру этого объекта
func toggle_object_palette(obj: MapObject) -> void:
	if palette_ui == null or obj == null:
		return
	palette_ui.toggle_for(obj)

# Скрыть палитру, если она показывала именно этот объект (снятие выделения/удаление)
func close_palette_for(obj: MapObject) -> void:
	if palette_ui and palette_ui.target == obj:
		palette_ui.close()

# Клик по самой глобальной палитре (UI-слой, экранные координаты) не должен
# снимать выделение с объекта
func is_click_on_palette_ui(screen_pos: Vector2) -> bool:
	if palette_ui == null or not palette_ui.visible:
		return false
	return palette_ui.get_global_rect().has_point(screen_pos)

# H — скрыть/показать весь интерфейс, кроме имён токенов
func toggle_ui_visibility() -> void:
	ui_hidden = not ui_hidden
	var scene_root = get_tree().current_scene
	if scene_root:
		var ui_layer = scene_root.get_node_or_null("UI")
		if ui_layer is CanvasLayer:
			ui_layer.visible = not ui_hidden
	for child in get_children():
		if child is MapToken or child is MapObject:
			child.set_ui_minimal(ui_hidden)

func _unhandled_input(event: InputEvent) -> void:
	var local_pos = get_local_mouse_position()
	mouse_local_pos = local_pos

	# Режим размещения объекта: клик ставит объект, ESC/инструменты — выход
	if placing_object != "":
		_handle_placement_input(event)
		return

	if event is InputEventMouseMotion:
		mouse_has_moved = true
		mouse_inside = true
		queue_redraw()
		if current_line:
			_continue_action(local_pos)
		elif Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			if current_mode == ToolMode.ERASER:
				_apply_eraser(local_pos)
			elif current_mode == ToolMode.TEXTURE:
				# Продолжаем как рисование текстурой, так и стирание фона
				# (ветку выбирает сам _continue_action по background_erase_mode)
				_continue_action(local_pos)
			
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				mouse_inside = true
				_start_action(local_pos)
			else:
				_end_action()
				
	elif event is InputEventScreenTouch:
		var touch_local = get_canvas_transform().affine_inverse() * event.position
		mouse_local_pos = touch_local
		if event.pressed:
			active_touches += 1
			mouse_inside = true
			if active_touches == 1 and not _any_token_touching():
				_start_action(touch_local)
			else:
				# Второй палец или уже удерживаемый токен — это жест, а не рисование:
				# отменяем недоведённую линию и блокируем рисование до конца всех касаний
				_touch_gesture_locked = true
				_cancel_current_stroke()
		else:
			active_touches = max(0, active_touches - 1)
			if active_touches == 0:
				_touch_gesture_locked = false
				mouse_inside = false
				_end_action()
		queue_redraw()
		
	elif event is InputEventScreenDrag:
		var drag_local = get_canvas_transform().affine_inverse() * event.position
		mouse_local_pos = drag_local
		mouse_inside = true
		if _any_token_touching():
			# Палец держит токен (двигает/пинчит его) — рисование при этом не нужно
			_touch_gesture_locked = true
			_cancel_current_stroke()
		elif (not _touch_gesture_locked and active_touches == 1
				and (current_line or current_mode == ToolMode.ERASER
					or current_mode == ToolMode.TEXTURE)):
			_continue_action(drag_local)
		queue_redraw()

	elif event is InputEventKey:
		if event.pressed and not event.echo and event.physical_keycode == KEY_H:
			toggle_ui_visibility()
		elif event.pressed and not event.echo:
			# Контур кисти/фона: Enter замыкает и заливает, ESC отменяет
			if _contour_points.size() > 0:
				if event.physical_keycode == KEY_ENTER or event.physical_keycode == KEY_KP_ENTER:
					_close_and_fill_contour()
				elif event.physical_keycode == KEY_ESCAPE:
					_cancel_contour()
					queue_redraw()

# --- Режим размещения объектов (инструмент «Объекты») ---

func _handle_placement_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_update_ghost_position()
		return
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			_place_object_at(get_local_mouse_position())
		return
	if event is InputEventScreenTouch:
		# Первый палец по пустому полотну ставит объект; второй палец — жест (пан)
		if event.pressed and active_touches == 0 and not _any_token_touching():
			_place_object_at(get_canvas_transform().affine_inverse() * event.position)
		return
	if event is InputEventKey:
		if event.pressed and not event.echo:
			if event.physical_keycode == KEY_ESCAPE:
				cancel_placing_object()
			elif event.physical_keycode == KEY_H:
				toggle_ui_visibility()

# Поставить экземпляр выбранного объекта в точку клика (объект остаётся «в руке»
# для повторной установки; выход — ESC, смена инструмента, открытие библиотеки)
func _place_object_at(world_pos: Vector2) -> void:
	if placing_object == "":
		return
	var img = _load_object_image(placing_object)
	if img == null:
		return
	var action = {
		"id": NetworkManager.new_action_id(),
		"type": "o_spawn",
		"object_id": str(multiplayer.get_unique_id()) + "_" + str(Time.get_ticks_msec()),
		"file_path_rel": placing_object,
		"image_bytes": img.save_png_to_buffer(),
		"pos": world_pos - (Vector2(32.0, 32.0) * placing_scale),  # центр — в точке клика
		"scale": placing_scale,
		"rotation": placing_rotation,
		"color": placing_color,
		"palette": ({"sources": placing_palette_sources, "targets": placing_palette_targets}
			if not placing_palette_sources.is_empty() else {}),
	}
	apply_action(action)
	NetworkManager.send_action(action)

# Выбрать объект из библиотеки для размещения: без изменений (белый цвет,
# без поворота, стандартный размер). Вместо курсора — полупрозрачный силуэт.
func set_placing_object(rel_path: String) -> void:
	set_placing_object_with_options(rel_path, 0.0, MapObject.DEFAULT_OBJECT_SCALE, Color.WHITE, {})

# Выбрать объект для размещения (из библиотеки или копия существующего — с его
# цветом, поворотом, размером и поцветной палитрой): вместо курсора —
# полупрозрачный силуэт, показывающий итоговый вид будущей копии
func set_placing_object_with_options(rel_path: String, rotation: float, scale_v: Vector2, color: Color, palette: Dictionary) -> void:
	cancel_placing_object()
	if rel_path == "":
		return
	var img = _load_object_image(rel_path)
	if img == null:
		return
	placing_color = color
	placing_rotation = rotation
	placing_scale = scale_v
	placing_palette_sources = palette.get("sources", []) if palette is Dictionary else []
	placing_palette_targets = palette.get("targets", []) if palette is Dictionary else []
	# Силуэт повторяет структуру MapObject (внешний Control без поворота +
	# вращающаяся картинка внутри), поэтому показывает ровно то, где и как
	# появится созданный объект — без смещения при повороте/масштабе
	var ghost = Control.new()
	ghost.name = "PlacingGhost"
	ghost.custom_minimum_size = Vector2(64, 64)
	ghost.size = Vector2(64, 64)
	ghost.pivot_offset = Vector2(32, 32)
	ghost.scale = placing_scale
	ghost.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var ghost_tex = TextureRect.new()
	ghost_tex.name = "GhostTexture"
	ghost_tex.texture = ImageTexture.create_from_image(img)
	ghost_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ghost_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ghost_tex.custom_minimum_size = Vector2(64, 64)
	ghost_tex.size = Vector2(64, 64)
	ghost_tex.pivot_offset = Vector2(32, 32)
	ghost_tex.rotation = placing_rotation
	ghost_tex.modulate = Color(1, 1, 1, 0.55)
	ghost_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Силуэт показывает итоговый вид копии: тонировка и поцветная палитра
	var gmat = ShaderMaterial.new()
	gmat.shader = preload("res://scripts/object_color.gdshader")
	gmat.set_shader_parameter("tint", placing_color)
	gmat.set_shader_parameter("tint_strength", 0.0 if placing_color.is_equal_approx(Color.WHITE) else 0.9)
	gmat.set_shader_parameter("palette_count", placing_palette_sources.size())
	if placing_palette_sources.size() > 0:
		gmat.set_shader_parameter("from_colors", MapObject._colors_to_vec4_array(placing_palette_sources))
		gmat.set_shader_parameter("to_colors", MapObject._colors_to_vec4_array(placing_palette_targets))
	ghost_tex.material = gmat
	ghost.add_child(ghost_tex)
	add_child(ghost)
	placing_ghost = ghost
	placing_object = rel_path
	_update_ghost_position()

func cancel_placing_object() -> void:
	placing_object = ""
	placing_color = Color.WHITE
	placing_rotation = 0.0
	placing_scale = MapObject.DEFAULT_OBJECT_SCALE
	placing_palette_sources = []
	placing_palette_targets = []
	_cancel_contour()
	if placing_ghost and is_instance_valid(placing_ghost):
		placing_ghost.queue_free()
	placing_ghost = null
	queue_redraw()

func _update_ghost_position() -> void:
	if placing_ghost == null or not is_instance_valid(placing_ghost):
		return
	var world_pos = get_canvas_transform().affine_inverse() * get_viewport().get_mouse_position()
	# Центр силуэта (pivot 32×32 с учётом масштаба) — под курсором
	placing_ghost.global_position = world_pos - (Vector2(32.0, 32.0) * placing_scale)

func _load_object_image(rel_path: String) -> Image:
	var target_path = NetworkManager.get_object_path(rel_path)
	if FileAccess.file_exists(target_path):
		var img = Image.load_from_file(target_path)
		if img:
			return img
	return null

func _draw() -> void:
	# Превью строящегося контура — рисуем всегда, даже когда мышь вне холста
	if _contour_points.size() > 0:
		_draw_contour_preview()
	if not mouse_inside:
		return
	# В режиме размещения объекта курсор — полупрозрачный силуэт (узел-призрак)
	if placing_object != "":
		return
	if current_mode == ToolMode.TEXTURE:
		if background_erase_mode:
			# Курсор ластика фона — красное кольцо. «Размер ластика» — это
			# ДИАМЕТР: радиус зоны стирания = eraser_width * 0.5, как у
			# erase_disk и резки линий
			var er_radius = eraser_width * 0.5
			draw_circle(mouse_local_pos, er_radius, Color(1.0, 0.25, 0.25, 0.25))
			draw_arc(mouse_local_pos, er_radius, 0, TAU, 32, Color(1.0, 0.3, 0.3, 0.85), 1.5, true)
			return
		var radius = texture_width * 0.5
		var circle_color = Color(0.45, 0.85, 0.5)
		draw_circle(mouse_local_pos, radius, Color(circle_color, 0.25))
		draw_arc(mouse_local_pos, radius, 0, TAU, 32, Color(circle_color, 0.8), 1.5, true)
		return
	if current_mode == ToolMode.WALL:
		# Курсор стен: коричневое кольцо толщиной стены; прижим к граням клеток —
		# по чекбоксу «По клеткам»
		var wall_cursor := _snap_to_cell(mouse_local_pos) if wall_snap_to_cells else mouse_local_pos
		var wall_col := Color(0.78, 0.58, 0.35)
		var wall_radius = wall_width * 0.5
		draw_circle(wall_cursor, wall_radius, Color(wall_col, 0.25))
		draw_arc(wall_cursor, wall_radius, 0, TAU, 32, Color(wall_col, 0.8), 1.5, true)
		return
	# «Размер ластика» — это ДИАМЕТР зоны стирания: радиус = eraser_width * 0.5.
	# Кисть — радиус = половина толщины линии. Кольцо-курсор совпадает с зоной.
	var radius = eraser_width * 0.5 if current_mode == ToolMode.ERASER else brush_width * 0.5
	var circle_color = Color.RED if current_mode == ToolMode.ERASER else brush_color
	# Курсор тоже прижимаем к граням клеток (только кисть в режиме «по клеткам»),
	# чтобы было видно, куда ляжет следующая точка линии.
	var cursor_pos = _snap_to_cell(mouse_local_pos) if (current_mode == ToolMode.BRUSH and snap_to_cells) else mouse_local_pos
	draw_circle(cursor_pos, radius, Color(circle_color, 0.25))
	draw_arc(cursor_pos, radius, 0, TAU, 32, Color(circle_color, 0.8), 1.5, true)

# Курсор: показываем системный курсор над любым Control (тулбар, панели, токены и их
# кнопки), прячем над чистым полотном. Делаем это в _process, потому что Control'ы
# перехватывают движение мыши, и событие не доходит до _unhandled_input холста.
func _process(_delta: float) -> void:
	var viewport = get_viewport()
	if not viewport:
		return

	# Силуэт размещаемого объекта следует за курсором (каждый кадр — надёжно
	# и для мыши, и для тача)
	if placing_object != "" and placing_ghost and is_instance_valid(placing_ghost):
		_update_ghost_position()

	var mouse_pos = viewport.get_mouse_position()
	var in_window = Rect2(Vector2.ZERO, viewport.get_visible_rect().size).has_point(mouse_pos)

	if not in_window:
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
		if mouse_inside:
			mouse_inside = false
			queue_redraw()
		return

	var over_control = viewport.gui_get_hovered_control() != null or _is_over_any_hud_control(mouse_pos)

	# Во время работы модального диалога (сохранение/загрузка) наш курсор-сюррогат
	# рисуется на холсте ПОД окном диалога — поэтому показываем системный курсор.
	if NetworkManager.dialog_open:
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
		if mouse_inside:
			mouse_inside = false
			queue_redraw()
		return

	if over_control:
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
		if mouse_inside:
			mouse_inside = false
			queue_redraw()
	elif mouse_has_moved:
		Input.set_mouse_mode(Input.MOUSE_MODE_HIDDEN)
		if not mouse_inside:
			mouse_inside = true
			queue_redraw()

# Ручная проверка токенов: они лежат в мировых координатах (Control под Node2D),
# и gui_get_hovered_control() может их не видеть — проверяем прямоугольники сами.
func _is_over_any_hud_control(screen_pos: Vector2) -> bool:
	var world_pos = get_canvas_transform().affine_inverse() * screen_pos
	for child in get_children():
		if (child is MapToken or child is MapObject) and is_instance_valid(child) and _control_tree_contains(child, world_pos):
			return true
	return false

func _control_tree_contains(node: Control, world_pos: Vector2) -> bool:
	if node.visible and node.get_global_rect().has_point(world_pos):
		return true
	for child in node.get_children():
		if child is Control and _control_tree_contains(child, world_pos):
			return true
	return false

# Есть ли токен, который сейчас держат пальцем (двигают/масштабируют)?
# Такие события токен поглощает сам, и холст не должен рисовать параллельно.
func _any_token_touching() -> bool:
	for child in get_children():
		if child is MapToken:
			var t: MapToken = child
			if t.touch_points.size() > 0 or t.is_dragging or t.is_resizing:
				return true
	return false

func _start_action(pos: Vector2) -> void:
	# Режим «замкнутый контур»: клик/тап ставит вершину (со снэпом к узлам сетки)
	if _contour_active_for_current_tool():
		_contour_add_vertex(pos)
		return
	if current_mode == ToolMode.BRUSH:
		_start_drawing(pos)
	elif current_mode == ToolMode.ERASER:
		_apply_eraser(pos)
	elif current_mode == ToolMode.TEXTURE:
		if background_erase_mode:
			_apply_background_eraser(pos)
		else:
			_start_texture_paint(pos)
	elif current_mode == ToolMode.WALL:
		_start_wall_draw(pos)

func _contour_active_for_current_tool() -> bool:
	if current_mode == ToolMode.BRUSH:
		return contour_mode
	if current_mode == ToolMode.TEXTURE:
		return background_contour_mode and not background_erase_mode
	if current_mode == ToolMode.WALL:
		return wall_contour_mode
	return false

func _continue_action(pos: Vector2) -> void:
	if _contour_active_for_current_tool():
		return
	if current_mode == ToolMode.BRUSH and current_line:
		if current_line.points.size() > 0 and pos.distance_to(current_line.points[-1]) < 2.0:
			return
		current_line.add_point(_snap_to_cell(pos) if snap_to_cells else pos)
	elif current_mode == ToolMode.ERASER:
		_apply_eraser(pos)
	elif current_mode == ToolMode.TEXTURE:
		if background_erase_mode:
			_apply_background_eraser(pos)
		elif _paint_handle != "":
			# Отпечатки интерполируются внутри DrawBackground (шаг ~1/5 диаметра),
			# чтобы фон был сплошным даже при быстром жесте
			background.paint_extend(_paint_handle, pos)
	elif current_mode == ToolMode.WALL and current_line:
		# Прижимание к граням клеток — по чекбоксу «По клеткам» в окне стен
		if current_line.points.size() > 0 and pos.distance_to(current_line.points[-1]) < 2.0:
			return
		current_line.add_point(_snap_to_cell(pos) if wall_snap_to_cells else pos)

func _end_action() -> void:
	if _contour_active_for_current_tool():
		return
	if current_mode == ToolMode.BRUSH and current_line:
		var pts = Array(current_line.points)
		if pts.size() > 1:
			# Локальная линия регистрируется как созданная действием "draw"
			var line_id = NetworkManager.new_action_id()
			current_line.set_meta("line_id", line_id)
			var action = {
				"id": NetworkManager.new_action_id(),
				"type": "draw",
				"line_id": line_id,
				"points": pts,
				"color": current_line.default_color,
				"width": current_line.width,
			}
			nodes_by_action[action.id] = [current_line]
			lines_by_id[line_id] = current_line
			NetworkManager.send_action(action)
		else:
			current_line.queue_free()
		current_line = null
	elif current_mode == ToolMode.ERASER:
		_end_erase_drag()
	elif current_mode == ToolMode.TEXTURE:
		if background_erase_mode:
			_end_background_eraser()
		else:
			_end_texture_paint()
	elif current_mode == ToolMode.WALL and current_line:
		var pts = Array(current_line.points)
		if pts.size() > 1:
			var line_id = NetworkManager.new_action_id()
			var action := {
				"id": NetworkManager.new_action_id(),
				"type": "wall",
				"line_id": line_id,
				"points": pts,
				"closed": false,
				"texture_rel": wall_rel,
				"texture_bytes": wall_bytes,
				"width": current_line.width,
				"join": int(wall_join_mode),
			}
			# Нарисованная линия была только превью (одна Line2D). Настоящую
			# стену — с учётом выбранного типа соединений — по точкам действия
			# строит apply_action (для «Нет/Круглые/Квадратные» — отдельными
			# стенами по прямым участкам, для «Под 45°» — одной ломаной с фасками)
			current_line.queue_free()
			apply_action(action)
			NetworkManager.send_action(action)
		else:
			current_line.queue_free()
		current_line = null
	queue_redraw()

# Отмена текущего штриха (при появлении второго пальца — это жест, а не рисование).
# Кисть: недоведённую линию просто убираем. Ластик кисти и ластик фона: фиксируем
# уже стёртое действием, чтобы не терять работу, и сбрасываем текущий жест.
func _cancel_current_stroke() -> void:
	if _contour_active_for_current_tool():
		_cancel_contour()
		queue_redraw()
		return
	if current_mode == ToolMode.BRUSH and current_line:
		current_line.queue_free()
		current_line = null
	elif current_mode == ToolMode.ERASER:
		_end_erase_drag()
	elif current_mode == ToolMode.TEXTURE:
		if background_erase_mode:
			_end_background_eraser()
		elif _paint_handle != "":
			background.cancel_paint(_paint_handle)
			_paint_handle = ""
	elif current_mode == ToolMode.WALL and current_line:
		current_line.queue_free()
		current_line = null
	queue_redraw()

func _start_drawing(pos: Vector2) -> void:
	current_line = Line2D.new()
	current_line.default_color = brush_color
	current_line.width = brush_width
	current_line.joint_mode = Line2D.LINE_JOINT_ROUND
	current_line.begin_cap_mode = brush_cap_mode
	current_line.end_cap_mode = brush_cap_mode
	current_line.antialiased = true
	# Слой 5 — рисование кистью: поверх токенов (слоя 4)
	current_line.z_index = 10
	current_line.add_point(_snap_to_cell(pos) if snap_to_cells else pos)
	add_child(current_line)

# --- Стены ---

# Шейдер-тайлинг стены: повторяет текстуру вдоль длины самим шейдером
# (UV.x = fract(UV.x)), чтобы узор не растягивался на длинных стенах и по
# периметру замкнутого контура и не зависел от поддержки texture_repeat
# конкретным рендерером/устройством.
var _wall_tile_shader: Shader = null
var _wall_tile_material: ShaderMaterial = null

func _wall_material_make() -> Material:
	if _wall_tile_material == null:
		_wall_tile_shader = Shader.new()
		_wall_tile_shader.code = "shader_type canvas_item;\nvoid fragment() {\n\tUV.x = fract(UV.x);\n\tCOLOR = texture(TEXTURE, UV);\n}\n"
		_wall_tile_material = ShaderMaterial.new()
		_wall_tile_material.shader = _wall_tile_shader
	return _wall_tile_material

# Создаёт базовую Line2D-стену: текстура тайлится вдоль линии (LINE_TEXTURE_TILE,
# высота текстуры = толщина стены, узор повторяется по длине без искажений).
# join — стиль узла (используется для превью и для BEVEL-ломаной):
#   ROUND  — круглые суставы/колпаки
#   SQUARE — острые (miter) суставы, квадратные колпаки
#   BEVEL  — фаска под 45°, квадратные колпаки
#   NONE   — без суставов и колпаков
# Для «Круглые/Квадратные/Нет» готовые стены собираются из таких линий по
# прямым участкам; там колпаки переопределяются в _make_wall_nodes.
func _make_wall_line(points: Array, width: float, tex: Texture2D, join: int) -> Line2D:
	var line = Line2D.new()
	line.texture = tex
	line.texture_mode = Line2D.LINE_TEXTURE_TILE
	line.texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	line.width = width
	line.default_color = Color.WHITE  # не виден — рисует текстура
	line.material = _wall_material_make()  # тайлинг без растягивания
	match int(join):
		WallJoinMode.ROUND:
			line.joint_mode = Line2D.LINE_JOINT_ROUND
			line.begin_cap_mode = Line2D.LINE_CAP_ROUND
			line.end_cap_mode = Line2D.LINE_CAP_ROUND
		WallJoinMode.SQUARE:
			line.joint_mode = Line2D.LINE_JOINT_SHARP
			line.begin_cap_mode = Line2D.LINE_CAP_BOX
			line.end_cap_mode = Line2D.LINE_CAP_BOX
		WallJoinMode.BEVEL:
			line.joint_mode = Line2D.LINE_JOINT_BEVEL
			line.begin_cap_mode = Line2D.LINE_CAP_BOX
			line.end_cap_mode = Line2D.LINE_CAP_BOX
		_: # NONE — без соединений: звенья рисуются отдельными линиями, концы обрываются в точках
			line.joint_mode = Line2D.LINE_JOINT_SHARP
			line.begin_cap_mode = Line2D.LINE_CAP_NONE
			line.end_cap_mode = Line2D.LINE_CAP_NONE
	line.antialiased = false
	# Слой стен: выше сетки и токенов, ниже рисования кистью (z 10)
	line.z_index = WALL_Z_INDEX
	line.points = PackedVector2Array(points)
	return line

func _start_wall_draw(pos: Vector2) -> void:
	if wall_stamp == null or wall_rel == "":
		print("[Canvas] режим «Стены», но стена не выбрана — выберите её в библиотеке стен")
		return
	var start := _snap_to_cell(pos) if wall_snap_to_cells else pos
	current_line = _make_wall_line([start], wall_width, wall_stamp, wall_join_mode)
	add_child(current_line)

# Строит узлы стены для действия "wall" с учётом выбранного типа соединений.
#   - BEVEL («под 45°»): одна ломаная — Line2D сам делает фаски в каждом углу.
#   - ROUND / SQUARE / NONE: ломаная режется на ПРЯМЫЕ УЧАСТКИ, каждый участок —
#     отдельная Line2D-стена, а углы соединяются колпаками: круглыми,
#     квадратными (выступающими) или отсутствуют (разрыв). Так стены ВСЕГДА
#     стыкуются в углах 90°, а текстура тайлится по длине КАЖДОГО участка —
#     от его начала, не завися от общей длины стены.
# Возвращает Array построенных Line2D (все с одним line_id).
func _make_wall_nodes(points: Array, width: float, tex: Texture2D, join: int, closed: bool) -> Array:
	if join == WallJoinMode.BEVEL:
		var line = _make_wall_line(points, width, tex, join)
		line.closed = closed
		return [line]
	var nodes: Array = []
	var cap: int
	match int(join):
		WallJoinMode.ROUND:
			cap = Line2D.LINE_CAP_ROUND
		WallJoinMode.SQUARE:
			cap = Line2D.LINE_CAP_BOX
		_: # NONE — без соединений, концы обрываются в точках
			cap = Line2D.LINE_CAP_NONE
	for run in _wall_straight_runs(points, closed):
		var node = _make_wall_line(run, width, tex, int(join))
		node.begin_cap_mode = cap
		node.end_cap_mode = cap
		nodes.append(node)
	return nodes

# «Замкнутый контур» для стен: по замыкании рисуется периметр БЕЗ заливки.
# Для «Круглые/Квадратные/Нет» участки разделяются колпаками (см. _make_wall_nodes);
# для «Под 45°» — одна ломаная с closed=true (Line2D делает фаски, в т.ч. на
# шве замыкания). Шейдер-тайлинг повторяет текстуру по длине каждого участка
# без растягивания.
func _commit_wall_contour_line(pts: Array) -> void:
	if wall_stamp == null or wall_rel == "":
		print("[Canvas] контур стен: стена не выбрана — выберите её в библиотеке стен")
		return
	var line_id = NetworkManager.new_action_id()
	var action := {
		"id": NetworkManager.new_action_id(),
		"type": "wall",
		"line_id": line_id,
		"points": pts,
		"closed": true,          # периметр: стены соединяются в углах и смыкаются
		"texture_rel": wall_rel,
		"texture_bytes": wall_bytes,
		"width": wall_width,
		"join": int(wall_join_mode),
	}
	apply_action(action)
	NetworkManager.send_action(action)
	queue_redraw()

# Разбивает ломаную на прямые участки (по группам точек без поворотов).
# closed=true — периметр: к точкам добавляется первая вершина в конец, чтобы
# последний участок сомкнулся на неё. Возвращает Array участков (каждый —
# Array Vector2 с >= 2 точками).
func _wall_straight_runs(pts: Array, closed: bool) -> Array:
	# Упакованные массивы уже неявно преобразованы в Array на входе функции
	var arr: Array = pts.duplicate()
	if arr.is_empty():
		return []
	if closed and arr.size() >= 3:
		arr.append(arr[0])
	var runs: Array = []
	var seg: Array = [arr[0]]
	for i in range(1, arr.size()):
		var cur: Vector2 = arr[i]
		# Дубли точек пропускаем — из них получились бы нулевые участки
		if seg.size() > 0 and cur.distance_to(seg[-1]) < 0.5:
			continue
		if seg.size() >= 2:
			var prev: Vector2 = seg[-1]
			var dir_prev: Vector2 = (seg[-1] - seg[-2]).normalized()
			var dir_cur: Vector2 = (cur - prev).normalized()
			# Направление заметно сменилось — начинаем новый прямой участок
			if dir_prev.dot(dir_cur) < 0.999:
				runs.append(seg)
				seg = [prev]
		seg.append(cur)
	if seg.size() >= 2:
		runs.append(seg)
	return runs

# --- Замкнутый контур (кисть / фон) ---
# Клики ставят вершины полигона, прижатые к УЗЛАМ сетки (пересечениям линий,
# кратным GRID_CELL по обеим осям). Превью — ломаная + полупрозрачная заливка
# (только для фона). Замыкание: клик у первой вершины или Enter. Кисть — рисует
# контур ЛИНИЯМИ (замкнутая ломаная, действие "draw", заливки нет); фон — заливает
# область выбранной текстурой (bg_draw с fill=true, растровая заливка).

func _snap_to_grid_vertex(p: Vector2) -> Vector2:
	return Vector2(roundf(p.x / GRID_CELL) * GRID_CELL, roundf(p.y / GRID_CELL) * GRID_CELL)

func _contour_add_vertex(pos: Vector2) -> void:
	if not _contour_active_for_current_tool():
		return
	var snapped := _snap_to_grid_vertex(pos)
	if _contour_points.is_empty():
		_contour_tool = current_mode
		_contour_points.append(snapped)
	elif _contour_points.size() >= 3 and snapped.distance_to(_contour_points[0]) <= GRID_CELL * 0.5:
		# Клик рядом с первой вершиной — замыкаем контур и заливаем область
		_close_and_fill_contour()
		return
	elif snapped.distance_to(_contour_points[-1]) >= SNAP_TOLERANCE:
		_contour_points.append(snapped)
	queue_redraw()

func _close_and_fill_contour() -> void:
	if _contour_points.size() < 3:
		_cancel_contour()
		return
	var pts: Array = _contour_points.duplicate()
	_cancel_contour()
	if current_mode == ToolMode.BRUSH:
		_commit_brush_contour_line(pts)
	elif current_mode == ToolMode.TEXTURE and not background_erase_mode:
		_commit_texture_contour_fill(pts)
	elif current_mode == ToolMode.WALL:
		_commit_wall_contour_line(pts)

# Кисть: контур НЕ заливается — рисуем замкнутую ломаную обычным штрихом draw
# (первая вершина повторяется в конце, чтобы линия замкнулась в кольцо).
func _commit_brush_contour_line(pts: Array) -> void:
	var closed_pts: Array = pts.duplicate()
	closed_pts.append(pts[0])
	var line_id = NetworkManager.new_action_id()
	var action := {
		"id": NetworkManager.new_action_id(),
		"type": "draw",
		"line_id": line_id,
		"points": closed_pts,
		"color": brush_color,
		"width": brush_width,
	}
	apply_action(action)
	NetworkManager.send_action(action)
	queue_redraw()

func _commit_texture_contour_fill(pts: Array) -> void:
	if background == null or texture_stamp == null or texture_rel == "":
		print("[Canvas] заливка контура: текстура не выбрана — выберите её в меню «Фон»")
		return
	var action: Dictionary = background.end_fill_polygon(PackedVector2Array(pts),
		texture_rel, texture_bytes, texture_opacity)
	if action.is_empty():
		return
	# Пиксели уже впечатаны локально — регистрируем id, чтобы дубликат не применился
	applied_ids[action.id] = true
	NetworkManager.send_action(action)
	queue_redraw()

func _cancel_contour() -> void:
	_contour_points = []
	_contour_tool = -1

func _draw_contour_preview() -> void:
	if _contour_points.is_empty():
		return
	var pts := PackedVector2Array()
	for p in _contour_points:
		pts.append(p)
	var col := brush_color
	if _contour_tool == DrawingCanvas.ToolMode.TEXTURE:
		col = Color(0.45, 0.85, 0.5, 1.0)
	elif _contour_tool == DrawingCanvas.ToolMode.WALL:
		col = Color(0.78, 0.58, 0.35, 1.0)
	# Ломаная по вершинам + «резинка» к курсору
	if pts.size() >= 2:
		draw_polyline(pts, Color(col.r, col.g, col.b, 0.9), 2.5, true)
		var last: Vector2 = pts[-1]
		draw_line(last, mouse_local_pos, Color(col.r, col.g, col.b, 0.45), 1.5, true)
	# Вершины — точки
	for p in pts:
		draw_circle(p, 4.0, Color(col.r, col.g, col.b, 1.0))
	# Пред-просмотр заливки (только фон: он заливается текстурой, кисть и
	# стены рисуют только контур — без заливки)
	if pts.size() >= 3 and _contour_tool == DrawingCanvas.ToolMode.TEXTURE:
		draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.15))

# --- Текстурный фон: растровое рисование штрихом «Фон» ---

func _start_texture_paint(pos: Vector2) -> void:
	if texture_stamp == null or texture_rel == "":
		print("[Canvas] режим «Фон», но текстура не выбрана — выберите её в меню «Фон»")
		return
	if background == null:
		return
	# Рисование РАСТРОВОЕ: круглый штамп впечатывается в тайлы, а не раскладывается
	# спрайтами. Штамп строится из PNG-байтов (а не texture.get_image() — у сжатых
	# текстур на Android он может вернуть null, и был бы квадрат).
	_paint_handle = background.start_paint(texture_rel, texture_bytes,
		texture_width, texture_opacity, pos)

func _end_texture_paint() -> void:
	var handle := _paint_handle
	_paint_handle = ""
	if handle == "":
		return
	var action := background.end_paint(handle) if background else {}
	if action.is_empty():
		return
	# Пиксели уже впечатаны локально — регистрируем id, чтобы собственный экшен
	# (вернувшийся по сети) не применялся повторно
	applied_ids[action.id] = true
	NetworkManager.send_action(action)
	queue_redraw()

func _apply_bg_draw_action(action: Dictionary) -> void:
	if background:
		background.apply_bg_draw(action)

func _revert_bg_draw_action(action: Dictionary) -> void:
	if background:
		background.revert_bg_draw(action.get("id", ""))
	nodes_by_action.erase(action.id)

func _apply_bg_erase_action(action: Dictionary) -> void:
	if background:
		background.apply_bg_erase(action)

func _revert_bg_erase_action(action: Dictionary) -> void:
	if background:
		background.revert_bg_erase(action.get("id", ""))
	nodes_by_action.erase(action.id)

# --- Ластик ---

# Применяем ластик к целиком логической линии (все её сегменты разом).
# Изменения копятся в erase_drag и отправляются одним экшеном при отпускании.
# Ластик в тулбаре стирает ТОЛЬКО рисование кистью (слой 5); фон стирается
# ластиком фона — background_erase_mode в панели «Фон» (слои 1-2).
func _apply_eraser(pos: Vector2) -> void:
	for child in get_children():
		if not (child is Line2D):
			continue
		var line_id: String = child.get_meta("line_id", "")
		if line_id == "":
			continue
		# Обрабатываем только канонический узел линии (экстры — части той же линии)
		var canonical: Line2D = lines_by_id.get(line_id)
		if child != canonical or not child.visible:
			continue
		var old_points: Array = []
		for seg in _collect_line_segments(line_id):
			old_points.append_array(seg)
		if _cut_line_multi(pos, line_id):
			if not erase_drag.has(line_id):
				erase_drag[line_id] = {"old_points": old_points, "segments": [], "closed": child.closed}
			erase_drag[line_id]["segments"] = _collect_line_segments(line_id)
			break

func _cut_line_multi(pos: Vector2, line_id: String) -> bool:
	var canonical: Line2D = lines_by_id.get(line_id)
	if not is_instance_valid(canonical):
		return false
	var all_segments: Array = _collect_line_segments(line_id)
	var new_segments: Array = []
	var changed := false

	for seg in all_segments:
		var current_segment: PackedVector2Array = PackedVector2Array()
		for pt in PackedVector2Array(seg):
			if pt.distance_to(pos) <= eraser_width * 0.5:
				changed = true
				if current_segment.size() > 1:
					new_segments.append(current_segment)
				current_segment = PackedVector2Array()
			else:
				current_segment.append(pt)
		if current_segment.size() > 1:
			new_segments.append(current_segment)
		elif current_segment.size() == 1:
			changed = true

	if not changed:
		return false

	# Пересобираем линию: канонический узел + новые экстры
	_free_other_line_nodes(line_id, canonical)
	erase_drag_extras.clear()
	if new_segments.is_empty():
		canonical.visible = false
		canonical.points = PackedVector2Array()
	else:
		canonical.visible = true
		# Разрезанная линия больше не замкнутый контур — иначе Line2D
		# дорисовывал бы замыкающий сегмент от последней точки к первой
		canonical.closed = false
		canonical.points = new_segments[0]
		for i in range(1, new_segments.size()):
			var extra = Line2D.new()
			extra.default_color = canonical.default_color
			extra.width = canonical.width
			extra.joint_mode = canonical.joint_mode
			extra.begin_cap_mode = canonical.begin_cap_mode
			extra.end_cap_mode = canonical.end_cap_mode
			extra.antialiased = canonical.antialiased
			# Текстура/режим тайла — если режем стену, экстры должны остаться стенами
			extra.texture = canonical.texture
			extra.texture_mode = canonical.texture_mode
			extra.texture_repeat = canonical.texture_repeat
			extra.material = canonical.material  # шейдер-тайлинг стен — тоже копируем
			extra.z_index = canonical.z_index  # слой исходной линии (кисть 10 / стены 5)
			extra.points = new_segments[i]
			extra.set_meta("line_id", line_id)
			add_child(extra)
			erase_drag_extras.append(extra)
	return true

func _free_other_line_nodes(stroke_id: String, keep: Node) -> void:
	for child in get_children():
		if child == keep:
			continue
		if child is Line2D and child.get_meta("line_id", "") == stroke_id:
			child.visible = false
			child.queue_free()

func _collect_line_segments(line_id: String) -> Array:
	var segs: Array = []
	for child in get_children():
		if child is Line2D and child.visible and child.get_meta("line_id", "") == line_id:
			var pts = Array(child.points)
			if pts.size() > 0:
				segs.append(pts)
	return segs

# Ластик фона (переключатель «Стереть» в панели «Фон»): стирает ТОЛЬКО растровый
# слой текстур (линии кисти не трогает). Сразу убирает пиксели в круге; точки пути
# копятся, чтобы по окончании жеста отправить одно действие bg_erase.
func _apply_background_eraser(pos: Vector2) -> void:
	if background == null:
		return
	background.erase_disk(pos, eraser_width)
	if _pending_erase_points.is_empty():
		_pending_erase_points.append(pos)
	else:
		var last: Vector2 = _pending_erase_points[-1]
		if last.distance_to(pos) >= 2.0:
			_pending_erase_points.append(pos)

# Завершение ластика фона: пиксели уже убраны — регистрируем bg_erase и шлём по сети
func _end_background_eraser() -> void:
	if background == null:
		return
	var pts: Array = _pending_erase_points
	_pending_erase_points = []
	if pts.is_empty():
		return
	var action := background.end_erase(pts, eraser_width)
	# Уже стёрто локально — регистрируем id, чтобы дубликат по сети не применился
	applied_ids[action.id] = true
	NetworkManager.send_action(action)
	queue_redraw()

# Клонирует узел линии для «экстр» при разрезании ластиком
func _clone_stroke_node(src: Node) -> Node:
	if src is Line2D:
		var ex = Line2D.new()
		ex.default_color = src.default_color
		ex.width = src.width
		ex.joint_mode = src.joint_mode
		ex.begin_cap_mode = src.begin_cap_mode
		ex.end_cap_mode = src.end_cap_mode
		ex.antialiased = src.antialiased
		# Текстура/режим тайла — стены после разрезания остаются стенами
		ex.texture = src.texture
		ex.texture_mode = src.texture_mode
		ex.texture_repeat = src.texture_repeat
		ex.material = src.material  # шейдер-тайлинг стен — тоже копируем
		# Слой исходной линии (кисть — поверх токенов, стены — ниже него)
		ex.z_index = src.z_index
		return ex
	return null

func _end_erase_drag() -> void:
	if erase_drag.is_empty():
		erase_drag_extras.clear()
		return
	var targets: Array = []
	var canonicals: Array = []
	for line_id in erase_drag:
		var rec: Dictionary = erase_drag[line_id]
		var canonical: Node = lines_by_id.get(line_id)
		if is_instance_valid(canonical):
			canonicals.append({"node": canonical, "old_points": rec["old_points"], "kind": "line", "closed": rec.get("closed", false)})
		targets.append({
			"kind": "line",
			"line_id": line_id,
			"old_points": rec["old_points"],
			"segments": rec["segments"],
		})
	var action = {
		"id": NetworkManager.new_action_id(),
		"type": "erase",
		"targets": targets,
	}
	# Оригинатор уже применил изменения визуально — регистрируем их под id экшена
	nodes_by_action[action.id] = erase_drag_extras.duplicate()
	if not canonicals.is_empty():
		erased_lines[action.id] = canonicals
	NetworkManager.send_action(action)
	erase_drag.clear()
	erase_drag_extras.clear()
	queue_redraw()

# --- Система действий (применение / откат) ---

# Очистка сцены (при загрузке сохранёнки): убираем всё локально БЕЗ отправки действий
func _clear_scene() -> void:
	# Текущий штрих/ластик отменяем молча (не отправляем ничего)
	if current_line:
		current_line.queue_free()
		current_line = null
	if _paint_handle != "":
		background.cancel_paint(_paint_handle)
		_paint_handle = ""
	_pending_erase_points = []
	erase_drag.clear()
	erase_drag_extras.clear()
	if background:
		background.free_all()
	for child in get_children():
		child.queue_free()
	applied_ids.clear()
	nodes_by_action.clear()
	lines_by_id.clear()
	tokens_by_id.clear()
	objects_by_id.clear()
	erased_lines.clear()
	delete_graveyard.clear()
	object_graveyard.clear()
	if palette_ui:
		palette_ui.close()
	_cancel_contour()
	cancel_placing_object()
	queue_redraw()

func _on_action_received(action: Dictionary) -> void:
	apply_action(action)

func _on_undo_command_received(action: Dictionary) -> void:
	revert_action(action)

func _on_redo_command_received(action: Dictionary) -> void:
	apply_action(action)

func apply_action(action: Dictionary) -> void:
	var id: String = action.get("id", "")
	if id == "":
		return
	# Идемпотентность: дубликат (свой же экшен после кругосветки) пропускаем
	if applied_ids.has(id) or nodes_by_action.has(id):
		return
	match action.get("type", ""):
		"draw": _apply_draw_action(action)
		"wall": _apply_wall_action(action)
		"bg_draw": _apply_bg_draw_action(action)
		"bg_erase": _apply_bg_erase_action(action)
		"erase": _apply_erase_action(action)
		"spawn": _apply_spawn_action(action)
		"delete": _apply_delete_action(action)
		"transform": _apply_transform_action(action)
		"color": _apply_color_action(action)
		"name": _apply_name_action(action)
		"stats": _apply_stats_action(action)
		# Объекты (инструмент «Объекты»)
		"o_spawn": _apply_o_spawn_action(action)
		"o_delete": _apply_o_delete_action(action)
		"o_transform": _apply_o_transform_action(action)
		"o_layer": _apply_o_layer_action(action)
		"o_color": _apply_o_color_action(action)
		"o_palette": _apply_o_palette_action(action)
		"o_name": _apply_o_name_action(action)
	applied_ids[id] = true

func revert_action(action: Dictionary) -> void:
	var id: String = action.get("id", "")
	if id == "":
		return
	match action.get("type", ""):
		"draw": _revert_draw_action(action)
		"wall": _revert_wall_action(action)
		"bg_draw": _revert_bg_draw_action(action)
		"bg_erase": _revert_bg_erase_action(action)
		"erase": _revert_erase_action(action)
		"spawn": _revert_spawn_action(action)
		"delete": _revert_delete_action(action)
		"transform": _revert_transform_action(action)
		"color": _revert_color_action(action)
		"name": _revert_name_action(action)
		"stats": _revert_stats_action(action)
		# Объекты (инструмент «Объекты»)
		"o_spawn": _revert_o_spawn_action(action)
		"o_delete": _revert_o_delete_action(action)
		"o_transform": _revert_o_transform_action(action)
		"o_layer": _revert_o_layer_action(action)
		"o_color": _revert_o_color_action(action)
		"o_palette": _revert_o_palette_action(action)
		"o_name": _revert_o_name_action(action)
	applied_ids.erase(id)

# --- draw: создание линии ---

func _apply_draw_action(action: Dictionary) -> void:
	var line = Line2D.new()
	line.default_color = action.color
	line.width = action.width
	line.joint_mode = Line2D.LINE_JOINT_ROUND
	line.begin_cap_mode = brush_cap_mode
	line.end_cap_mode = brush_cap_mode
	line.antialiased = true
	line.z_index = 10  # слой рисования кистью — поверх токенов
	line.points = PackedVector2Array(action.points)
	line.set_meta("line_id", action.line_id)
	add_child(line)
	lines_by_id[action.line_id] = line
	nodes_by_action[action.id] = [line]

func _revert_draw_action(action: Dictionary) -> void:
	for n in nodes_by_action.get(action.id, []):
		if is_instance_valid(n):
			n.queue_free()
	nodes_by_action.erase(action.id)
	lines_by_id.erase(action.line_id)

# --- wall: создание стены (Line2D с текстурой по граням сетки) ---

func _apply_wall_action(action: Dictionary) -> void:
	var rel: String = action.get("texture_rel", "")
	var bytes: PackedByteArray = action.get("texture_bytes", PackedByteArray())
	var tex := _load_wall_texture(rel, bytes)
	if tex == null:
		# Текстуры нет ни по байтам, ни в папке walls — стену нарисовать нечем
		print("[Canvas] стена '%s' не найдена ни в папке walls, ни в действии" % rel)
		return
	var nodes := _make_wall_nodes(action.points, float(action.get("width", wall_width)), tex,
		int(action.get("join", WallJoinMode.SQUARE)), bool(action.get("closed", false)))
	if nodes.is_empty():
		return
	var wjoin: int = int(action.get("join", WallJoinMode.SQUARE))
	for node in nodes:
		node.set_meta("line_id", action.line_id)
		node.set_meta("wall_rel", rel)
		node.set_meta("wall_bytes", bytes)
		node.set_meta("wall_join", wjoin)
		add_child(node)
	# Канонический узел — первый (ластик и откат работают по line_id)
	lines_by_id[action.line_id] = nodes[0]
	nodes_by_action[action.id] = nodes
	# Новый файл стены (пришёл с другого устройства) сохраняем в папку walls —
	# библиотека стен подхватит его и покажет в сетке
	if rel != "" and not bytes.is_empty() and NetworkManager.save_wall_file(rel, bytes) and wall_ui:
		wall_ui.notify_wall_file_added(rel)

func _revert_wall_action(action: Dictionary) -> void:
	for n in nodes_by_action.get(action.id, []):
		if is_instance_valid(n):
			n.queue_free()
	nodes_by_action.erase(action.id)
	lines_by_id.erase(action.line_id)

# ============================================================================
# Сохранение / загрузка СЦЕНЫ как СНИМКА ТЕКУЩЕГО СОСТОЯНИЯ.
# В файл идёт не последовательность шагов, а всё, что сейчас на поле:
# фон (пиксели), стены, чернила кисти, токены и объекты (с их положением,
# масштабом, цветом, именами, характеристиками, палитрами).
# ============================================================================

# Собирает снимок сцены с холста. Вызывается из UI перед save_scene.
func build_snapshot() -> Dictionary:
	var snap: Dictionary = {}
	var files: Array = []                 # уникальные картинки: {"rel","bytes"}
	var file_keys: Dictionary = {}        # "rel" -> индекс в files
	# --- Фон: готовые пиксели чанков ---
	if background:
		snap["bg"] = background.build_snapshot()
	# --- Стены и чернила кисти (видимые Line2D с line_id; превью без line_id — мимо) ---
	var walls: Array = []
	var ink: Array = []
	for child in get_children():
		var line := child as Line2D
		if line == null or not line.visible or not line.has_meta("line_id"):
			continue
		var pts: Array = []
		for p in line.points:
			pts.append(p)
		var rec: Dictionary = {
			"line_id": line.get_meta("line_id", ""),
			"points": pts,
			"width": line.width,
			"begin_cap": line.begin_cap_mode,
			"end_cap": line.end_cap_mode,
			"closed": line.closed,
		}
		if line.z_index == WALL_Z_INDEX:
			# Путь/байты/тип соединения берём у канонического узла линии
			# (ластик режет на сегменты, но канонический узел меты хранит)
			var canon: Line2D = lines_by_id.get(rec["line_id"])
			if not is_instance_valid(canon):
				canon = line
			var join: int = int(canon.get_meta("wall_join", int(WallJoinMode.SQUARE)))
			var rel: String = str(canon.get_meta("wall_rel", ""))
			var bytes: PackedByteArray = canon.get_meta("wall_bytes", PackedByteArray())
			if rel == "" and bytes.is_empty():
				continue   # текстуры стен нет — участок не восстановить
			rec["join"] = join
			rec["file_i"] = _snapshot_file_index(file_keys, files, "wall:" + rel, rel, _read_asset_bytes("wall", rel, bytes))
			walls.append(rec)
		else:
			rec["color"] = line.default_color
			ink.append(rec)
	snap["walls"] = walls
	snap["ink"] = ink
	# --- Токены (порядок = порядок появления, сохраняет глубину перекрытия) ---
	var tokens: Array = []
	for tid in tokens_by_id:
		var t: MapToken = tokens_by_id[tid]
		if not is_instance_valid(t):
			continue
		var rel: String = t.src_file
		var fi := _snapshot_file_index(file_keys, files, "token:" + rel, rel, _read_asset_bytes("token", rel))
		if fi < 0:
			continue
		tokens.append({
			"token_id": t.token_id,
			"file_i": fi,
			"pos": t.global_position,
			"scale": t.scale,
			"color": t.texture_rect.modulate if t.texture_rect else Color.WHITE,
			"name": t.name_edit.text if t.name_edit else "",
			"stats": t.get_stats(),
		})
	snap["tokens"] = tokens
	# --- Объекты (порядок + слой z_index) ---
	var objects: Array = []
	for oid in objects_by_id:
		var o: MapObject = objects_by_id[oid]
		if not is_instance_valid(o):
			continue
		var rel: String = o.src_file
		var fi := _snapshot_file_index(file_keys, files, "object:" + rel, rel, _read_asset_bytes("object", rel))
		if fi < 0:
			continue
		var palette: Dictionary = {}
		if o.has_method("get_palette_state"):
			palette = o.get_palette_state()
		objects.append({
			"object_id": o.object_id,
			"file_i": fi,
			"pos": o.global_position,
			"scale": o.scale,
			"rotation": o.get_object_rotation() if o.has_method("get_object_rotation") else 0.0,
			"color": o._current_tint() if o.has_method("_current_tint") else (o.color_picker_btn.color if o.color_picker_btn else Color.WHITE),
			"z": o.z_index,
			"palette": palette,
		})
	snap["objects"] = objects
	snap["files"] = files
	return snap

# Применение снимка (после _clear_scene, который вызывает NetworkManager).
func apply_snapshot(snap: Dictionary) -> void:
	var files: Array = snap.get("files", [])
	if background:
		background.load_snapshot(snap.get("bg", []))
	for w in snap.get("walls", []):
		_apply_wall_piece(w, files)
	for ln in snap.get("ink", []):
		_apply_ink_piece(ln)
	for t in snap.get("tokens", []):
		_apply_token_snapshot(t, files)
	for o in snap.get("objects", []):
		_apply_object_snapshot(o, files)
	queue_redraw()

# Читает байты файла (токен/объект/стена) для вложения в снимок — чтобы сцену
# можно было восстановить на устройстве, где этого файла пока нет.
func _read_asset_bytes(kind: String, rel: String, fallback: PackedByteArray = PackedByteArray()) -> PackedByteArray:
	if rel != "":
		var path: String = ""
		match kind:
			"token": path = NetworkManager.get_token_path(rel)
			"object": path = NetworkManager.get_object_path(rel)
			"wall": path = NetworkManager.get_wall_path(rel)
		if FileAccess.file_exists(path):
			return FileAccess.get_file_as_bytes(path)
	if not fallback.is_empty():
		return fallback
	return PackedByteArray()

# Регистрирует картинку в общем списке files снимка (без дублей) и возвращает индекс.
# key — ключ дедупликации с префиксом категории (чтобы совпавшие имена файлов
# из walls/tokens/objects не склеивались); rel — настоящий относительный путь.
func _snapshot_file_index(keys: Dictionary, list: Array, key: String, rel: String, bytes: PackedByteArray) -> int:
	if rel == "" and bytes.is_empty():
		return -1
	if keys.has(key):
		return int(keys[key])
	list.append({"rel": rel, "bytes": bytes})
	keys[key] = list.size() - 1
	return list.size() - 1

# Достаёт из общего списка files запись {"rel","bytes"} по индексу.
func _snapshot_file(files: Array, i: int) -> Dictionary:
	if i < 0 or i >= files.size():
		return {}
	var f: Dictionary = files[i]
	var out: Dictionary = {"rel": str(f.get("rel", "")), "bytes": PackedByteArray()}
	var raw: Variant = f.get("bytes", PackedByteArray())
	if raw is PackedByteArray:
		out["bytes"] = raw
	return out

# Сохраняет вложенную картинку снимка в папку категории, если файла ещё нет.
# Возвращает: -1 — запись не удалась; 0 — файл уже был (или писать нечего);
# 1 — файл записан заново (нужно обновить библиотеку).
func _ensure_snapshot_file(kind: String, rel: String, bytes: PackedByteArray) -> int:
	if rel == "" or bytes.is_empty():
		return 0
	var target: String = ""
	match kind:
		"token": target = NetworkManager.tokens_dir.path_join(rel)
		"object": target = NetworkManager.objects_dir.path_join(rel)
		_: return 0
	if FileAccess.file_exists(target):
		return 0
	var base_dir := target.get_base_dir()
	if not DirAccess.dir_exists_absolute(base_dir):
		DirAccess.make_dir_recursive_absolute(base_dir)
	var f := FileAccess.open(target, FileAccess.WRITE)
	if not f:
		return -1
	f.store_buffer(bytes)
	f.close()
	return 1

func _apply_wall_piece(w: Dictionary, files: Array) -> void:
	var f := _snapshot_file(files, int(w.get("file_i", -1)))
	var rel: String = f.get("rel", "")
	var bytes: PackedByteArray = f.get("bytes", PackedByteArray())
	var tex := _load_wall_texture(rel, bytes)
	if tex == null:
		return
	var join: int = int(w.get("join", int(WallJoinMode.SQUARE)))
	var line := _make_wall_line(w.get("points", []), float(w.get("width", wall_width)), tex, join)
	line.begin_cap_mode = int(w.get("begin_cap", Line2D.LINE_CAP_BOX))
	line.end_cap_mode = int(w.get("end_cap", Line2D.LINE_CAP_BOX))
	line.closed = bool(w.get("closed", false))
	var lid: String = str(w.get("line_id", ""))
	if lid == "":
		lid = NetworkManager.new_action_id()
	line.set_meta("line_id", lid)
	line.set_meta("wall_rel", rel)
	line.set_meta("wall_bytes", bytes)
	line.set_meta("wall_join", join)
	add_child(line)
	if not lines_by_id.has(lid):
		lines_by_id[lid] = line
	# Новый файл стены (снимок сохранён на другом устройстве) — в папку walls
	if rel != "" and not bytes.is_empty() and NetworkManager.save_wall_file(rel, bytes) and wall_ui:
		wall_ui.notify_wall_file_added(rel)

func _apply_ink_piece(ln: Dictionary) -> void:
	var line := Line2D.new()
	line.default_color = ln.get("color", Color.BLACK)
	line.width = float(ln.get("width", brush_width))
	line.joint_mode = Line2D.LINE_JOINT_ROUND
	line.begin_cap_mode = int(ln.get("begin_cap", Line2D.LINE_CAP_ROUND))
	line.end_cap_mode = int(ln.get("end_cap", Line2D.LINE_CAP_ROUND))
	line.antialiased = true
	line.z_index = 10
	line.points = PackedVector2Array(ln.get("points", []))
	var lid: String = str(ln.get("line_id", ""))
	if lid == "":
		lid = NetworkManager.new_action_id()
	line.set_meta("line_id", lid)
	add_child(line)
	if not lines_by_id.has(lid):
		lines_by_id[lid] = line

func _apply_token_snapshot(t: Dictionary, files: Array) -> void:
	var f := _snapshot_file(files, int(t.get("file_i", -1)))
	var rel: String = f.get("rel", "")
	var bytes: PackedByteArray = f.get("bytes", PackedByteArray())
	var saved := _ensure_snapshot_file("token", rel, bytes)
	if saved < 0:
		return
	var token := _create_token_node(str(t.get("token_id", NetworkManager.new_action_id())), rel,
		t.get("pos", Vector2.ZERO), t.get("scale", MapToken.DEFAULT_TOKEN_SCALE))
	if token == null:
		return
	if saved == 1 and token_ui:
		token_ui.notify_token_file_added(rel)
	var col: Color = t.get("color", Color.WHITE)
	if token.texture_rect:
		token.texture_rect.modulate = col
	if token.color_picker_btn:
		token.color_picker_btn.color = col
	if t.has("name") and token.name_edit:
		token.name_edit.text = str(t.get("name", ""))
		token._on_name_text_changed(str(t.get("name", "")))
	var s: Dictionary = t.get("stats", {})
	if s is Dictionary and not s.is_empty():
		token.apply_stats(int(s.get("hp", 0)), int(s.get("temp", 0)), int(s.get("shield", 0)))

func _apply_object_snapshot(o: Dictionary, files: Array) -> void:
	var f := _snapshot_file(files, int(o.get("file_i", -1)))
	var rel: String = f.get("rel", "")
	var bytes: PackedByteArray = f.get("bytes", PackedByteArray())
	var saved := _ensure_snapshot_file("object", rel, bytes)
	if saved < 0:
		return
	var obj := _create_object_node(str(o.get("object_id", NetworkManager.new_action_id())), rel,
		o.get("pos", Vector2.ZERO), o.get("scale", MapObject.DEFAULT_OBJECT_SCALE))
	if obj == null:
		return
	if saved == 1 and object_ui:
		object_ui.notify_object_file_added(rel)
	obj.z_index = int(o.get("z", 0))
	if obj.has_method("set_object_rotation"):
		obj.set_object_rotation(float(o.get("rotation", 0.0)))
	var col: Color = o.get("color", Color.WHITE)
	obj._apply_tint(col)
	if obj.color_picker_btn:
		obj.color_picker_btn.color = col
	var pdata = o.get("palette", {})
	if pdata is Dictionary and not pdata.is_empty():
		obj.apply_palette(pdata.get("sources", []), pdata.get("targets", []))

# Загружает текстуру стены: сначала из байтов действия (они в приоритете —
# файл мог ещё не сохраниться), затем из папки walls по относительному пути
func _load_wall_texture(rel: String, bytes: PackedByteArray) -> Texture2D:
	if not bytes.is_empty():
		var img := Image.new()
		if img.load_png_from_buffer(bytes) == OK and img.get_width() > 0:
			return ImageTexture.create_from_image(img)
	if rel != "":
		var path := NetworkManager.get_wall_path(rel)
		if FileAccess.file_exists(path):
			var img := Image.load_from_file(path)
			if img and img.get_width() > 0:
				return ImageTexture.create_from_image(img)
	return null

# --- erase: стирание линий (все сегменты за один жест) ---

func _apply_erase_action(action: Dictionary) -> void:
	var extras: Array = []
	var canonicals: Array = []
	for t in action.targets:
		var kind: String = t.get("kind", "line")
		if kind == "texture":
			# Старые сохранёнки/клиенты: фоновый ластик стирал по спискам точек
			# (stroke_id + old_points/segments). На растре удалённые точки просто
			# снимают круги с текстуры — превращаем действие в растровое стирание.
			if background:
				var removed: Array = _points_not_in_segments(t.get("old_points", []), t.get("segments", []))
				if removed.size() > 0:
					background.apply_legacy_texture_erase(t.get("line_id", ""), removed,
						background.get_stroke_width(t.get("line_id", "")))
			continue
		var stroke: Node = lines_by_id.get(t.line_id)
		if not is_instance_valid(stroke):
			continue
		# Убираем старые экстры линии, чтобы не было дублей
		_free_other_line_nodes(t.line_id, stroke)
		canonicals.append({"node": stroke, "old_points": t.old_points, "kind": "line", "closed": stroke.closed if stroke is Line2D else false})
		var segs: Array = t.segments
		if segs.is_empty():
			stroke.visible = false
			stroke.points = PackedVector2Array()
		else:
			stroke.visible = true
			# Разрезанный контур больше не замкнут — иначе дорисуется шов к первой точке
			if stroke is Line2D:
				stroke.closed = false
			stroke.points = PackedVector2Array(segs[0])
			for i in range(1, segs.size()):
				var extra = _clone_stroke_node(stroke)
				if extra == null:
					continue
				extra.points = PackedVector2Array(segs[i])
				extra.set_meta("line_id", t.line_id)
				add_child(extra)
				extras.append(extra)
	if not extras.is_empty():
		nodes_by_action[action.id] = extras
	if not canonicals.is_empty():
		erased_lines[action.id] = canonicals

# Точки, которые были удалены из штриха фоновым ластиком (старый формат erase).
func _points_not_in_segments(old_points: Array, segments: Array) -> Array:
	var in_remaining := {}
	for seg in segments:
		for p in seg:
			in_remaining[p] = true
	var removed: Array = []
	for p in old_points:
		if not in_remaining.has(p):
			removed.append(p)
	return removed

func _revert_erase_action(action: Dictionary) -> void:
	# Фон (старый формат): возвращаем пиксели пересборкой растра без «теней» ластика
	for t in action.get("targets", []):
		if t.get("kind", "line") == "texture" and background:
			background.revert_legacy_texture_erase(t.get("line_id", ""))
	for rec in erased_lines.get(action.id, []):
		if is_instance_valid(rec.node):
			var sid: String = rec.node.get_meta("line_id", "")
			_free_other_line_nodes(sid, rec.node)
			rec.node.visible = true
			rec.node.points = PackedVector2Array(rec.old_points)
			if rec.node is Line2D:
				rec.node.closed = bool(rec.get("closed", false))
	nodes_by_action.erase(action.id)
	erased_lines.erase(action.id)

# --- spawn: создание токена ---

func _apply_spawn_action(action: Dictionary) -> void:
	var token_id: String = action.token_id
	if tokens_by_id.has(token_id):
		return
	var rel_path: String = action.file_path_rel
	var target_path = NetworkManager.tokens_dir.path_join(rel_path)
	# Сохраняем файл (и создаём подпапки категории), если его ещё нет
	if not FileAccess.file_exists(target_path) and action.image_bytes.size() > 0:
		var base_dir = target_path.get_base_dir()
		if not DirAccess.dir_exists_absolute(base_dir):
			DirAccess.make_dir_recursive_absolute(base_dir)
		var f = FileAccess.open(target_path, FileAccess.WRITE)
		if f:
			f.store_buffer(action.image_bytes)
			f.close()
			if token_ui:
				token_ui.notify_token_file_added(rel_path)
	var token = _create_token_node(token_id, rel_path, action.pos, action.get("scale", Vector2.ONE))
	if token:
		if action.has("stats"):
			var s: Dictionary = action.stats
			token.apply_stats(int(s.get("hp", 0)), int(s.get("temp", 0)), int(s.get("shield", 0)))
		nodes_by_action[action.id] = [token]

# Создание узла токена из файла в папке tokens.
# scale — масштаб при создании (новые токены = одна клетка сетки 128×128);
# старые сохранённые сцены без "scale" в спавне остаются с масштабом 1.
func _create_token_node(token_id: String, rel_path: String, pos: Vector2, spawn_scale: Vector2 = Vector2.ONE) -> MapToken:
	# Сначала ищем файл в пишемой папке (туда сохраняются принятые по сети токены),
	# затем — во встроенных ресурсах res://tokens (для Android/exe).
	var target_path = NetworkManager.get_token_path(rel_path)
	var texture: Texture2D = null
	if FileAccess.file_exists(target_path):
		var img = Image.load_from_file(target_path)
		if img:
			texture = ImageTexture.create_from_image(img)
	if not texture:
		return null
	var token = MapToken.new()
	token.token_id = token_id
	token.src_file = rel_path
	token.setup_token(texture)
	token.scale = spawn_scale
	token.global_position = pos
	token.set_ui_minimal(ui_hidden)
	add_child(token)
	tokens_by_id[token_id] = token
	return token

func _revert_spawn_action(action: Dictionary) -> void:
	var token = tokens_by_id.get(action.token_id)
	if token and is_instance_valid(token):
		token.queue_free()
	tokens_by_id.erase(action.token_id)
	nodes_by_action.erase(action.id)

# --- delete: удаление токена ---

func _apply_delete_action(action: Dictionary) -> void:
	var token = tokens_by_id.get(action.token_id)
	if token and is_instance_valid(token):
		delete_graveyard[action.id] = {
			"token_id": action.token_id,
			"file_path_rel": action.file_path_rel,
			"pos": action.pos,
			"scale": action.scale,
			"color": action.get("color", Color.WHITE),
			"name": action.get("name", ""),
			"stats": token.get_stats(),
		}
		token.queue_free()
		tokens_by_id.erase(action.token_id)

func _revert_delete_action(action: Dictionary) -> void:
	var data = delete_graveyard.get(action.id)
	if data == null:
		return
	var token = _create_token_node(data.token_id, data.file_path_rel, data.pos)
	if token:
		token.scale = data.scale
		if data.color:
			token.texture_rect.modulate = data.color
			if token.color_picker_btn:
				token.color_picker_btn.color = data.color
		if data.name != null and token.name_edit:
			token.name_edit.text = data.name
			token._on_name_text_changed(data.name)
		if data.has("stats"):
			var s: Dictionary = data.stats
			token.apply_stats(int(s.get("hp", 0)), int(s.get("temp", 0)), int(s.get("shield", 0)))
	delete_graveyard.erase(action.id)

# --- transform: перемещение / масштаб токена ---

func _apply_transform_action(action: Dictionary) -> void:
	var token = tokens_by_id.get(action.token_id)
	if token and is_instance_valid(token):
		# Не дёргаем токен, который сейчас таскает пользователь на этом устройстве
		if token.is_dragging or token.is_resizing:
			return
		token.global_position = action.new_pos
		token.scale = action.new_scale

func _revert_transform_action(action: Dictionary) -> void:
	var token = tokens_by_id.get(action.token_id)
	if token and is_instance_valid(token):
		if token.is_dragging or token.is_resizing:
			return
		token.global_position = action.old_pos
		token.scale = action.old_scale

# --- color: цвет токена ---

func _apply_color_action(action: Dictionary) -> void:
	var token = tokens_by_id.get(action.token_id)
	if token and is_instance_valid(token):
		if token.texture_rect:
			token.texture_rect.modulate = action.new_color
		if token.color_picker_btn:
			token.color_picker_btn.color = action.new_color

func _revert_color_action(action: Dictionary) -> void:
	var token = tokens_by_id.get(action.token_id)
	if token and is_instance_valid(token):
		if token.texture_rect:
			token.texture_rect.modulate = action.old_color
		if token.color_picker_btn:
			token.color_picker_btn.color = action.old_color

# --- name: имя токена ---

func _apply_name_action(action: Dictionary) -> void:
	var token = tokens_by_id.get(action.token_id)
	if token and is_instance_valid(token) and token.name_edit:
		token.name_edit.text = action.new_name
		token._on_name_text_changed(action.new_name)

func _revert_name_action(action: Dictionary) -> void:
	var token = tokens_by_id.get(action.token_id)
	if token and is_instance_valid(token) and token.name_edit:
		token.name_edit.text = action.old_name
		token._on_name_text_changed(action.old_name)

# --- stats: характеристики токена (ХП / Врем / Щит) ---

func _apply_stats_action(action: Dictionary) -> void:
	var token = tokens_by_id.get(action.token_id)
	if token and is_instance_valid(token):
		token.apply_stats(int(action.new_hp), int(action.new_temp), int(action.new_shield))

func _revert_stats_action(action: Dictionary) -> void:
	var token = tokens_by_id.get(action.token_id)
	if token and is_instance_valid(token):
		token.apply_stats(int(action.old_hp), int(action.old_temp), int(action.old_shield))

# --- Объекты: как токены, но без характеристик; поворот и слой ---

func _apply_o_spawn_action(action: Dictionary) -> void:
	var object_id: String = action.object_id
	if objects_by_id.has(object_id):
		return
	var rel_path: String = action.file_path_rel
	# Сохраняем файл (и создаём подпапки категории), если его ещё нет
	if not FileAccess.file_exists(NetworkManager.objects_dir.path_join(rel_path)) and action.image_bytes.size() > 0:
		NetworkManager.save_object_file(rel_path, action.image_bytes)
		if object_ui:
			object_ui.notify_object_file_added(rel_path)
	var obj = _create_object_node(object_id, rel_path, action.pos, action.get("scale", Vector2.ONE))
	if obj:
		obj.set_object_rotation(float(action.get("rotation", 0.0)))
		var colv: Color = action.get("color", Color.WHITE)
		obj._apply_tint(colv)
		if obj.color_picker_btn:
			obj.color_picker_btn.color = colv
		var pdata = action.get("palette", {})
		if pdata is Dictionary and not pdata.is_empty():
			obj.apply_palette(pdata.get("sources", []), pdata.get("targets", []))
		nodes_by_action[action.id] = [obj]

# Создание узла объекта из файла в папке objects (путь ищем как у токенов:
# пишемую папку, затем встроенные res://objects)
func _create_object_node(object_id: String, rel_path: String, pos: Vector2, spawn_scale: Vector2 = Vector2.ONE) -> MapObject:
	var target_path = NetworkManager.get_object_path(rel_path)
	var texture: Texture2D = null
	if FileAccess.file_exists(target_path):
		var img = Image.load_from_file(target_path)
		if img:
			texture = ImageTexture.create_from_image(img)
	if not texture:
		return null
	var obj = MapObject.new()
	obj.object_id = object_id
	obj.src_file = rel_path
	obj.setup_object(texture)
	obj.scale = spawn_scale
	obj.global_position = pos
	obj.set_ui_minimal(ui_hidden)
	add_child(obj)
	objects_by_id[object_id] = obj
	return obj

func _revert_o_spawn_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj):
		close_palette_for(obj)
		obj.queue_free()
	objects_by_id.erase(action.object_id)
	nodes_by_action.erase(action.id)

func _apply_o_delete_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj):
		close_palette_for(obj)
		object_graveyard[action.id] = {
			"object_id": action.object_id,
			"file_path_rel": action.file_path_rel,
			"pos": action.pos,
			"scale": action.scale,
			"rotation": action.get("rotation", 0.0),
			"color": action.get("color", Color.WHITE),
			"palette": action.get("palette", {}),
			"name": action.get("name", ""),
		}
		obj.queue_free()
		objects_by_id.erase(action.object_id)

func _revert_o_delete_action(action: Dictionary) -> void:
	var data = object_graveyard.get(action.id)
	if data == null:
		return
	var obj = _create_object_node(data.object_id, data.file_path_rel, data.pos)
	if obj:
		obj.scale = data.scale
		obj.set_object_rotation(data.rotation)
		if data.color:
			obj._apply_tint(data.color)
			if obj.color_picker_btn:
				obj.color_picker_btn.color = data.color
		var pdata = data.get("palette", {})
		if pdata is Dictionary and not pdata.is_empty():
			obj.apply_palette(pdata.get("sources", []), pdata.get("targets", []))
		if data.name != null and data.name != "" and obj.has_method("_on_name_text_changed"):
			obj.name_edit.text = data.name
			obj._on_name_text_changed(data.name)
	object_graveyard.erase(action.id)

func _apply_o_transform_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj):
		# Не дёргаем объект, который сейчас таскает пользователь на этом устройстве
		if obj.is_dragging or obj.is_resizing or obj.is_rotating:
			return
		obj.global_position = action.new_pos
		obj.scale = action.new_scale
		obj.set_object_rotation(action.new_rotation)

func _revert_o_transform_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj):
		if obj.is_dragging or obj.is_resizing or obj.is_rotating:
			return
		obj.global_position = action.old_pos
		obj.scale = action.old_scale
		obj.set_object_rotation(action.old_rotation)

# Слой: z_index меняется на ±1 (выше/ниже других объектов)
func _apply_o_layer_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj):
		obj.z_index = int(action.new_layer)

func _revert_o_layer_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj):
		obj.z_index = int(action.old_layer)

func _apply_o_color_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj):
		obj._apply_tint(action.new_color)
		if obj.color_picker_btn:
			obj.color_picker_btn.color = action.new_color

func _revert_o_color_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj):
		obj._apply_tint(action.old_color)
		if obj.color_picker_btn:
			obj.color_picker_btn.color = action.old_color

func _apply_o_palette_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj):
		obj.apply_palette(action.sources, action.new_targets)
		if palette_ui and palette_ui.target == obj:
			palette_ui.refresh()

func _revert_o_palette_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj):
		obj.apply_palette(action.sources, action.old_targets)
		if palette_ui and palette_ui.target == obj:
			palette_ui.refresh()

func _apply_o_name_action(action: Dictionary) -> void:
	# У объектов нет имён (o_name бывает только в старых сохранёнках) — игнорируем
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj) and obj.has_method("_on_name_text_changed"):
		obj.name_edit.text = action.new_name
		obj._on_name_text_changed(action.new_name)

func _revert_o_name_action(action: Dictionary) -> void:
	var obj = objects_by_id.get(action.object_id)
	if obj and is_instance_valid(obj) and obj.has_method("_on_name_text_changed"):
		obj.name_edit.text = action.old_name
		obj._on_name_text_changed(action.old_name)

# --- Обработка клика по пустому полотну ---

func _gui_input(event: InputEvent) -> void:
	var is_click = (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT) \
				or (event is InputEventScreenTouch and event.pressed)
				
	if is_click:
		# Проверяем, кликнули ли мы именно по холсту (фону), а не начали рисовать кистью
		if current_mode != ToolMode.BRUSH and current_mode != ToolMode.ERASER:
			# Снимаем выделение со всех токенов на карте
			for child in get_children():
				if child.has_method("deselect"):
					child.deselect()
				
# Управление инструментом и параметрами из UI
func set_tool_mode(mode: ToolMode) -> void:
	# Смена инструмента отменяет режим размещения объекта
	cancel_placing_object()
	# Недоделанный контур другого инструмента сбрасываем
	if _contour_points.size() > 0 and mode != _contour_tool:
		_cancel_contour()
	current_mode = mode
	queue_redraw()
func set_brush_color(col: Color) -> void: brush_color = col; queue_redraw()
func set_brush_width(w: float) -> void: brush_width = w; queue_redraw()
func set_eraser_width(w: float) -> void: eraser_width = w; queue_redraw()

# «Рисование по клеткам»: включать/выключать прижимание штриха кисти к граням клеток
func set_snap_to_cells(enabled: bool) -> void:
	snap_to_cells = enabled
	queue_redraw()

# Прижимает точку к граням клетки сетки. Прижимается только та координата, что
# проходит рядом с линией сетки (ближе SNAP_TOLERANCE), вторая остаётся свободной —
# линию можно вести вдоль грани плавно, без ступеней. Обе координаты залипают
# одновременно только у угла клетки (аккуратный поворот). Результат сохраняется
# в действие штриха, поэтому сеть/отмена/загрузка воспроизводят то же самое.
func _snap_to_cell(p: Vector2) -> Vector2:
	var out := p
	var nx := roundf(p.x / GRID_CELL) * GRID_CELL
	if absf(p.x - nx) <= SNAP_TOLERANCE:
		out.x = nx
	var ny := roundf(p.y / GRID_CELL) * GRID_CELL
	if absf(p.y - ny) <= SNAP_TOLERANCE:
		out.y = ny
	return out

# Выбор текстуры фона: текстура, относительный путь и байты (байты уходят в действие)
func set_texture_stamp(tex: Texture2D, rel_path: String, bytes: PackedByteArray) -> void:
	texture_stamp = tex
	texture_rel = rel_path
	texture_bytes = bytes
	queue_redraw()

func set_texture_opacity(o: float) -> void: texture_opacity = o; queue_redraw()
func set_texture_width(w: float) -> void: texture_width = w; queue_redraw()

# Ластик фона: true — в режиме TEXTURE движение стирает фоновые текстуры
func set_background_erase_mode(on: bool) -> void:
	background_erase_mode = on
	if on:
		_cancel_contour()
	queue_redraw()

# «Замкнутый контур» для кисти: клики ставят вершины полигона (снэп к узлам сетки),
# по замыкании рисуется замкнутая ломаная линия (действие "draw", без заливки)
func set_contour_mode(enabled: bool) -> void:
	contour_mode = enabled
	if not enabled and _contour_tool == ToolMode.BRUSH:
		_cancel_contour()
	queue_redraw()

# «Замкнутый контур» для фона: вершины по узлам сетки, по замыкании область
# заливается выбранной текстурой (bg_draw с fill=true в DrawBackground)
func set_background_contour_mode(enabled: bool) -> void:
	background_contour_mode = enabled
	if not enabled and _contour_tool == ToolMode.TEXTURE:
		_cancel_contour()
	queue_redraw()

# Выбор стены: текстура, относительный путь в папке walls и байты (уходят в действие)
func set_wall_stamp(tex: Texture2D, rel_path: String, bytes: PackedByteArray) -> void:
	wall_stamp = tex
	wall_rel = rel_path
	wall_bytes = bytes
	queue_redraw()

func set_wall_width(w: float) -> void: wall_width = w; queue_redraw()

# «По клеткам» для стен: прижимать штрих к граням клеток при рисовании.
# Контур стен всегда рисуется по узлам сетки — на него чекбокс не влияет.
func set_wall_snap_to_cells(enabled: bool) -> void:
	wall_snap_to_cells = enabled
	queue_redraw()

# Тип соединения стен в углах (WallJoinMode: 0 — нет, 1 — круглые,
# 2 — квадратные, 3 — под 45°). Работает и для рисования контуром.
func set_wall_join_mode(mode: int) -> void:
	wall_join_mode = mode as WallJoinMode
	queue_redraw()

# «Замкнутый контур» для стен: вершины по узлам сетки, по замыкании рисуется
# замкнутая ломаная БЕЗ заливки (действие "wall", стены по периметру)
func set_wall_contour_mode(enabled: bool) -> void:
	wall_contour_mode = enabled
	if not enabled and _contour_tool == ToolMode.WALL:
		_cancel_contour()
	queue_redraw()
