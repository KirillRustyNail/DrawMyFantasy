class_name TextureUI
extends Control

# Инструмент «Фон»: текстурированное рисование заднего фона.
# Окно задано в сцене (UI/TextureLibraryWindow) — точно как библиотека токенов
# (UI/TokenLibraryWindow): кнопка «Фон» в тулбаре открывает/закрывает панель,
# сетка текстур — в ScrollContainer/TextureGridContainer. Внутри окна кодом
# добавляются заголовок, строка режимов (рисовать/стереть), ПАНЕЛЬ КАТЕГОРИЙ
# (подпапки папки textures), ползунки прозрачности/размера кисти/размера ластика
# и нижняя панель (путь к папке, «Обновить», счётчик текстур).
# Текстуры берутся из папки textures рядом с exe / в DCIM на Android /
# res:// в редакторе — как и токены, включая подпапки: каждая подпапка
# становится категорией, файлы в корне — категория «Общие».
#
# Новые файлы подтягиваются кнопкой «Обновить» или при открытии окна (дешёвая
# проверка состава папки по именам, без декодирования картинок). Фонового
# опроса нет: каждые 30 секунд он декодировал ВСЕ картинки и вызывал провисание.

# Категория по умолчанию для текстур, лежащих прямо в папке textures без подпапки
const DEFAULT_CATEGORY = "Общие"

@export var canvas: DrawingCanvas
@export var grid_container: GridContainer
@export var toggle_button: Button

var opacity_slider: HSlider
var width_slider: HSlider
var eraser_slider: HSlider
var path_label: Label
var count_label: Label
var empty_hint: Label
var draw_mode_btn: Button    # «Рисовать» — нанесение фона текстурой
var erase_mode_btn: Button   # «Стереть» — ластик фона (стирает только фон)
var contour_check: CheckBox  # «Контур» — заливка области замкнутым контуром
var selected_rel: String = ""  # выбранная текстура (подсвечена в сетке)
var _ui_layer: CanvasLayer = null
var texture_map: Dictionary = {}  # rel_path -> {"texture": ImageTexture, "bytes": PackedByteArray}
var category_map: Dictionary = {} # категория -> Array[String] относительных путей
var categories: Array[String] = []
var current_category: String = ""
var category_selector: OptionButton # выпадающий список категорий (подпапки textures)
var _last_file_set: Array = []    # для refresh_if_changed (без мерцания сетки)

func _ready() -> void:
	if get_tree() and get_tree().current_scene:
		_ui_layer = get_tree().current_scene.get_node_or_null("UI") as CanvasLayer

	# Кнопка «Фон» из тулбара — переключатель окна и режима
	if toggle_button:
		toggle_button.toggle_mode = true
		toggle_button.button_pressed = false
		toggle_button.pressed.connect(_on_toggle_pressed)

	# Кисть/Ластик — закрывают окно текстур и выходят из режима «Фон»
	if _ui_layer:
		var brush_btn = _ui_layer.get_node_or_null("Toolbar/BrushButton") as Button
		if brush_btn:
			brush_btn.pressed.connect(_leave_texture_mode)
		var eraser_btn = _ui_layer.get_node_or_null("Toolbar/EraserButton") as Button
		if eraser_btn:
			eraser_btn.pressed.connect(_leave_texture_mode)

	# Если canvas не проброшен через сцену — ищем по пути
	if canvas == null and get_tree() and get_tree().current_scene:
		canvas = get_tree().current_scene.get_node_or_null("DrawingCanvas") as DrawingCanvas

	visible = false
	_setup_layout()

	# При изменении папки текстур (например, включили доступ к DCIM) — перечитываем.
	# Новые файлы подтягиваются вручную: кнопка «Обновить» в нижней панели или
	# открытие окна. Фонового опроса по таймеру больше нет.
	NetworkManager.textures_dir_changed.connect(load_texture_library)
	load_texture_library()

func _setup_layout() -> void:
	# Сдвигаем сетку текстур: вниз под заголовок, строку режимов и панель
	# категорий, вверх над ползунками и нижней панелью
	if grid_container and grid_container.get_parent() is Control:
		var scroll := grid_container.get_parent() as Control
		scroll.offset_top = 100.0
		scroll.offset_bottom = -160.0

	# Заголовок окна
	var title = Label.new()
	title.text = "Текстуры фона"
	title.add_theme_font_size_override("font_size", 13)
	title.set_anchors_preset(Control.PRESET_TOP_WIDE)
	title.offset_left = 10.0
	title.offset_right = -10.0
	title.offset_top = 4.0
	title.offset_bottom = 30.0
	add_child(title)

	# Режим работы с фоном: рисование или стирание (ластик фона)
	var mode_row = HBoxContainer.new()
	mode_row.name = "BackgroundModeRow"
	mode_row.set_anchors_preset(Control.PRESET_TOP_WIDE)
	mode_row.offset_left = 10.0
	mode_row.offset_right = -10.0
	mode_row.offset_top = 32.0
	mode_row.offset_bottom = 62.0
	mode_row.add_theme_constant_override("separation", 6)
	add_child(mode_row)

	draw_mode_btn = Button.new()
	draw_mode_btn.text = "Рисовать"
	draw_mode_btn.toggle_mode = true
	draw_mode_btn.button_pressed = true
	draw_mode_btn.custom_minimum_size = Vector2(0, 26)
	draw_mode_btn.pressed.connect(_select_draw_mode)
	mode_row.add_child(draw_mode_btn)

	erase_mode_btn = Button.new()
	erase_mode_btn.text = "Стереть"
	erase_mode_btn.toggle_mode = true
	erase_mode_btn.button_pressed = false
	erase_mode_btn.custom_minimum_size = Vector2(0, 26)
	erase_mode_btn.pressed.connect(_select_erase_mode)
	mode_row.add_child(erase_mode_btn)

	# «Замкнутый контур» для фона: клики ставят вершины (снэп к узлам сетки),
	# по замыкании область заливается выбранной текстурой (действие bg_draw+fill)
	contour_check = CheckBox.new()
	contour_check.name = "TextureContourCheck"
	contour_check.text = "Контур"
	contour_check.tooltip_text = "Замкнутый контур: клики ставят вершины по узлам сетки, замыкание — клик у первой вершины или Enter, область заливается выбранной текстурой"
	contour_check.custom_minimum_size = Vector2(0, 26)
	contour_check.toggled.connect(func(on: bool):
		if canvas: canvas.set_background_contour_mode(on)
	)
	mode_row.add_child(contour_check)
	if canvas:
		contour_check.button_pressed = canvas.background_contour_mode

	# Выпадающий список категорий: подпапки папки textures, файлы в корне — «Общие».
	# Раньше были кнопки-вкладки, теперь один компактный список.
	# Перестраивается при загрузке библиотеки (_rebuild_category_bar).
	category_selector = OptionButton.new()
	category_selector.name = "TextureCategorySelector"
	category_selector.set_anchors_preset(Control.PRESET_TOP_WIDE)
	category_selector.offset_left = 10.0
	category_selector.offset_right = -10.0
	category_selector.offset_top = 64.0
	category_selector.offset_bottom = 96.0
	category_selector.custom_minimum_size = Vector2(0, 26)
	category_selector.add_theme_font_size_override("font_size", 13)
	category_selector.item_selected.connect(_on_category_selected)
	add_child(category_selector)

	# Блок ползунков у нижнего края окна
	var sliders = VBoxContainer.new()
	sliders.name = "TextureSliders"
	sliders.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	sliders.offset_left = 10.0
	sliders.offset_right = -10.0
	sliders.offset_top = -152.0
	sliders.offset_bottom = -36.0
	sliders.add_theme_constant_override("separation", 2)
	add_child(sliders)

	# Прозрачность наносимого фона
	opacity_slider = _make_slider(sliders, "Прозрачность:",
		canvas.texture_opacity if canvas else 0.6, 0.05, 1.0, 0.05,
		func(v: float):
			if canvas:
				canvas.set_texture_opacity(v))

	# Размер «кисти» (отпечатка текстуры) для рисования фона
	width_slider = _make_slider(sliders, "Размер кисти:",
		canvas.texture_width if canvas else 64.0, 16.0, 160.0, 4.0,
		func(v: float):
			if canvas:
				canvas.set_texture_width(v))

	# Размер ластика при стирании фона (общий для ластика линий и фона)
	eraser_slider = _make_slider(sliders, "Размер ластика:",
		canvas.eraser_width if canvas else 24.0, 8.0, 300.0, 4.0,
		func(v: float):
			if canvas:
				canvas.set_eraser_width(v))

	# Подсказка, когда в папке textures нет PNG
	empty_hint = Label.new()
	empty_hint.text = "PNG в папке textures не найдены"
	empty_hint.visible = false
	empty_hint.add_theme_font_size_override("font_size", 11)
	empty_hint.add_theme_color_override("font_color", Color(0.85, 0.6, 0.4, 0.95))
	sliders.add_child(empty_hint)

	# Нижняя панель: путь к папке текстур, кнопка обновления, счётчик
	var bottom_bar = HBoxContainer.new()
	bottom_bar.name = "TextureBottomBar"
	bottom_bar.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	bottom_bar.offset_left = 8.0
	bottom_bar.offset_right = -8.0
	bottom_bar.offset_top = -30.0
	bottom_bar.offset_bottom = -4.0
	bottom_bar.add_theme_constant_override("separation", 8)
	add_child(bottom_bar)

	path_label = Label.new()
	path_label.name = "TexturePathLabel"
	path_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	path_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	path_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	path_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	path_label.add_theme_color_override("font_color", Color(0.6, 0.6, 0.68, 0.9))
	path_label.add_theme_font_size_override("font_size", 11)
	path_label.mouse_filter = MOUSE_FILTER_IGNORE
	bottom_bar.add_child(path_label)

	var refresh_btn = Button.new()
	refresh_btn.text = "Обновить"
	refresh_btn.tooltip_text = "Перечитать папку текстур"
	refresh_btn.add_theme_font_size_override("font_size", 12)
	refresh_btn.pressed.connect(load_texture_library)
	bottom_bar.add_child(refresh_btn)

	count_label = Label.new()
	count_label.name = "TextureCountLabel"
	count_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	count_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	count_label.add_theme_color_override("font_color", Color(0.78, 0.78, 0.84, 0.9))
	count_label.add_theme_font_size_override("font_size", 12)
	count_label.mouse_filter = MOUSE_FILTER_IGNORE
	bottom_bar.add_child(count_label)

func _make_slider(box: VBoxContainer, label_text: String, init: float, min_v: float, max_v: float, step: float, apply: Callable) -> HSlider:
	var lbl = Label.new()
	lbl.text = label_text
	lbl.add_theme_font_size_override("font_size", 11)
	box.add_child(lbl)
	var slider = HSlider.new()
	slider.min_value = min_v
	slider.max_value = max_v
	slider.step = step
	slider.value = init
	slider.custom_minimum_size = Vector2(0, 20)
	if apply.is_valid():
		slider.value_changed.connect(apply)
	box.add_child(slider)
	return slider

# «Рисовать» — наносим фон текстурой; отжимаем «Стереть»
func _select_draw_mode() -> void:
	if erase_mode_btn:
		erase_mode_btn.button_pressed = false
	if canvas:
		canvas.set_tool_mode(DrawingCanvas.ToolMode.TEXTURE)
		canvas.set_background_erase_mode(false)

# «Стереть» — ластик фона: стираем только фоновые текстуры
func _select_erase_mode() -> void:
	if draw_mode_btn:
		draw_mode_btn.button_pressed = false
	if canvas:
		canvas.set_tool_mode(DrawingCanvas.ToolMode.TEXTURE)
		canvas.set_background_erase_mode(true)

func _on_toggle_pressed() -> void:
	if toggle_button == null:
		return
	var on: bool = toggle_button.button_pressed
	if on:
		# При открытии окна подтягиваем новые текстуры (дешёвая проверка
		# имён, без декодирования картинок — фонового опроса больше нет)
		refresh_if_changed()
	visible = on
	if canvas:
		if on:
			canvas.set_tool_mode(DrawingCanvas.ToolMode.TEXTURE)
			_sync_mode_buttons(true)
		elif canvas.current_mode == DrawingCanvas.ToolMode.TEXTURE:
			canvas.set_tool_mode(DrawingCanvas.ToolMode.BRUSH)

# В режиме «Фон» кнопки Кисть/Ластик отжаты, их окна скрыты.
# При выходе из режима «Фон» активной снова становится Кисть.
func _sync_mode_buttons(texture_active: bool) -> void:
	if _ui_layer == null:
		return
	var bb = _ui_layer.get_node_or_null("Toolbar/BrushButton") as Button
	if bb:
		bb.button_pressed = not texture_active
	var eb = _ui_layer.get_node_or_null("Toolbar/EraserButton") as Button
	if eb:
		eb.button_pressed = false
	if texture_active:
		var bw = _ui_layer.get_node_or_null("BrushSettingsWindow") as Control
		if bw:
			bw.visible = false
		var ew = _ui_layer.get_node_or_null("EraserSettingsWindow") as Control
		if ew:
			ew.visible = false

func _leave_texture_mode() -> void:
	visible = false
	if toggle_button:
		toggle_button.button_pressed = false
	if canvas and canvas.current_mode == DrawingCanvas.ToolMode.TEXTURE:
		canvas.set_tool_mode(DrawingCanvas.ToolMode.BRUSH)

# --- Сканирование папок текстур (включая подпапки) ---

# Категория текстуры: первая подпапка пути. Файлы в корне — «Общие».
func _category_of(rel_path: String) -> String:
	var parts := rel_path.split("/")
	return parts[0] if parts.size() > 1 else DEFAULT_CATEGORY

# Рекурсивный обход папки: подпапки — категории, файлы в корне — «Общие».
# Дубли по полному относительному пути пропускаем (файл может встретиться
# в нескольких источниках — берём первый).
func _scan_directory_into(dir: DirAccess, prefix: String, root: String,
		data: Dictionary, tm: Dictionary, cats: Array[String], seen: Dictionary) -> void:
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if name.begins_with("."):
			name = dir.get_next()
			continue
		var rel := (prefix + "/" + name) if prefix != "" else name
		if dir.current_is_dir():
			var sub := DirAccess.open(root.path_join(rel))
			if sub:
				_scan_directory_into(sub, rel, root, data, tm, cats, seen)
		elif name.get_extension().to_lower() == "png" and not seen.has(rel):
			seen[rel] = true
			var path := root.path_join(rel)
			var img := Image.load_from_file(path)
			if img and img.get_width() > 0:
				data[rel] = {
					"texture": ImageTexture.create_from_image(img),
					"bytes": img.save_png_to_buffer(),
				}
				var cat := _category_of(rel)
				if not tm.has(cat):
					tm[cat] = []
					cats.append(cat)
				tm[cat].append(rel)
		name = dir.get_next()
	dir.list_dir_end()

# Полное сканирование со всеми источниками. Возвращает:
# {"data": rel->{texture,bytes}, "map": категория->[rel], "categories": Array}
func _scan_textures() -> Dictionary:
	var data: Dictionary = {}
	var tm: Dictionary = {}
	var cats: Array[String] = []
	var seen := {}
	for root in NetworkManager.texture_scan_roots:
		var dir := DirAccess.open(root)
		if dir:
			_scan_directory_into(dir, "", root, data, tm, cats, seen)
	return {"data": data, "map": tm, "categories": cats}

# Дешёвая проверка состава папки: только имена файлов (рекурсивно), без
# декодирования картинок — используется refresh_if_changed и load_texture_library.
func _texture_keys() -> Array:
	var keys: Array = []
	var seen := {}
	for root in NetworkManager.texture_scan_roots:
		var dir := DirAccess.open(root)
		if dir:
			_collect_names(dir, "", root, keys, seen)
	keys.sort()
	return keys

func _collect_names(dir: DirAccess, prefix: String, root: String, keys: Array, seen: Dictionary) -> void:
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if name.begins_with("."):
			name = dir.get_next()
			continue
		var rel := (prefix + "/" + name) if prefix != "" else name
		if dir.current_is_dir():
			var sub := DirAccess.open(root.path_join(rel))
			if sub:
				_collect_names(sub, rel, root, keys, seen)
		elif name.get_extension().to_lower() == "png" and not seen.has(rel):
			seen[rel] = true
			keys.append(rel)
		name = dir.get_next()
	dir.list_dir_end()

# Полная перезагрузка библиотеки (старт, добавление файла, сигнал сети, «Обновить»)
func load_texture_library() -> void:
	var lib := _scan_textures()
	texture_map = lib["data"]
	category_map = lib["map"]
	categories = lib["categories"]
	_last_file_set = _texture_keys()
	# Категорию стараемся сохранить; если её больше нет — «Общие» или первая
	if category_map.is_empty():
		current_category = DEFAULT_CATEGORY
	elif not category_map.has(current_category):
		if category_map.has(DEFAULT_CATEGORY):
			current_category = DEFAULT_CATEGORY
		else:
			current_category = categories[0]
	_apply_grid()

# Проверка папки по запросу (кнопка «Обновить», открытие окна): если состав
# изменился — перезагружаем, иначе ничего не трогаем (нет мерцания сетки).
func refresh_if_changed() -> void:
	var keys := _texture_keys()
	if keys == _last_file_set:
		return
	load_texture_library()

func _apply_grid() -> void:
	if grid_container == null:
		return
	if path_label:
		path_label.text = "Папка: %s" % NetworkManager.textures_dir
	for child in grid_container.get_children():
		child.queue_free()
	_rebuild_category_bar()
	if empty_hint:
		empty_hint.visible = texture_map.is_empty()
	if count_label:
		var total := texture_map.size()
		var parts: Array[String] = []
		for cat in categories:
			parts.append("%s: %d" % [cat, category_map[cat].size()])
		if parts.is_empty():
			count_label.text = ""
		else:
			count_label.text = ""
	for rel in category_map.get(current_category, []):
		var data: Dictionary = texture_map[rel]
		var btn := Button.new()
		btn.icon = data["texture"]
		btn.flat = true
		btn.expand_icon = true
		btn.custom_minimum_size = Vector2(64, 64)
		btn.tooltip_text = rel
		btn.set_meta("rel", rel)
		# Переключатели: выбранная текстура остаётся подсвеченной
		btn.toggle_mode = true
		btn.button_pressed = (rel == selected_rel)
		# bind() копирует значения в момент вызова — каждая кнопка выбирает СВОЮ текстуру
		btn.pressed.connect(_on_texture_pressed.bind(rel, data))
		grid_container.add_child(btn)

# Выпадающий список категорий: по пункту на подпапку + «Общие»
func _rebuild_category_bar() -> void:
	if category_selector == null:
		return
	category_selector.clear()
	for cat in categories:
		category_selector.add_item(cat)
	# Отмечаем текущую категорию — это и есть подсветка выбранной в списке
	category_selector.selected = max(0, categories.find(current_category))

func _select_category(cat: String) -> void:
	if not category_map.has(cat):
		return
	current_category = cat
	if category_selector:
		category_selector.selected = max(0, categories.find(cat))
	_apply_grid()

# Выбор категории из выпадающего списка
func _on_category_selected(index: int) -> void:
	if category_selector == null:
		return
	_select_category(category_selector.get_item_text(index))

func _update_selection_highlight() -> void:
	if grid_container == null:
		return
	for child in grid_container.get_children():
		if child is Button:
			(child as Button).button_pressed = (child.get_meta("rel", "") == selected_rel)

func _on_texture_pressed(rel: String, data: Dictionary) -> void:
	selected_rel = rel
	_update_selection_highlight()
	if canvas:
		canvas.set_texture_stamp(data["texture"], rel, data["bytes"])
		canvas.set_tool_mode(DrawingCanvas.ToolMode.TEXTURE)
		# Выбор текстуры — это режим рисования (не стирания)
		canvas.set_background_erase_mode(false)
		if draw_mode_btn:
			draw_mode_btn.button_pressed = true
		if erase_mode_btn:
			erase_mode_btn.button_pressed = false
