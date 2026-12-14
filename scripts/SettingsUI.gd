extends Control

@export var grid_background_path: NodePath
@onready var grid_bg: Node2D = get_node_or_null(grid_background_path)

@onready var bg_color_picker: ColorPickerButton = $Scroll/VBox/BgColorPicker
@onready var grid_color_picker: ColorPickerButton = $Scroll/VBox/GridColorPicker
@onready var thickness_slider: HSlider = $Scroll/VBox/GridThicknessSlider
@onready var ip_line_edit: LineEdit = $Scroll/VBox/IpLineEdit
@onready var server_button: Button = $Scroll/VBox/ServerButton
@onready var client_button: Button = $Scroll/VBox/ClientButton
@onready var status_label: Label = $Scroll/VBox/StatusLabel
@onready var save_name_edit: LineEdit = $Scroll/VBox/SaveNameEdit
@onready var save_scene_button: Button = $Scroll/VBox/SaveSceneButton
@onready var load_scene_button: Button = $Scroll/VBox/LoadSceneButton
@onready var saves_label: Label = $Scroll/VBox/SavesLabel
@onready var saves_list: VBoxContainer = $Scroll/VBox/SavesList
@export var settings_button: Button
@export var undo_button: Button
@export var redo_button: Button
@export var drawing_canvas: DrawingCanvas

var is_mobile: bool = false

func _ready() -> void:
	# Подключаем сигналы от NetworkManager для синхронизации сетки
	NetworkManager.grid_settings_received.connect(_on_remote_grid_settings)
	visible = false
	is_mobile = OS.get_name() == "Android" or OS.get_name() == "iOS"
	
	# На Android файловый диалог не работает — используем поле имени и список сохранёнок
	if save_name_edit: save_name_edit.visible = is_mobile
	if saves_label: saves_label.visible = is_mobile
	if saves_list: saves_list.visible = is_mobile
	
	if settings_button:
		settings_button.pressed.connect(func():
			visible = not visible
			# Показываем, где лежат токены и сохранения (или подсказку про доступ)
			if visible:
				_refresh_status()
		)

	# На Android полезно вручную проверить доступ: после выдачи прав в настройках
	# системы кнопка сразу запускает проверку и переносит файлы в DCIM
	if OS.get_name() == "Android" and status_label and status_label.get_parent() is Container:
		var check_btn = Button.new()
		check_btn.text = "Проверить доступ к файлам"
		var vbox = status_label.get_parent() as Container
		vbox.add_child(check_btn)
		vbox.move_child(check_btn, status_label.get_index() + 1)
		check_btn.pressed.connect(func():
			NetworkManager.recheck_shared_dir()
			_refresh_status()
		)

	# Отмена/повтор идут через NetworkManager: сервер решает, какое действие
	# откатить, и рассылает команду всем устройствам (клиент и сервер одинаково)
	if undo_button:
		undo_button.pressed.connect(func(): NetworkManager.request_undo())
	if redo_button:
		redo_button.pressed.connect(func(): NetworkManager.request_redo())
		
	if save_scene_button:
		save_scene_button.pressed.connect(_on_save_scene_pressed)
	if load_scene_button:
		load_scene_button.pressed.connect(_on_load_scene_pressed)
		
	if grid_bg:
		if bg_color_picker:
			bg_color_picker.color = grid_bg.bg_color
			bg_color_picker.color_changed.connect(func(c): 
				grid_bg.bg_color = c
				NetworkManager.send_grid_settings(grid_bg.bg_color, grid_bg.grid_color, grid_bg.grid_thickness)
			)
		if grid_color_picker:
			grid_color_picker.color = grid_bg.grid_color
			grid_color_picker.color_changed.connect(func(c): 
				grid_bg.grid_color = c
				NetworkManager.send_grid_settings(grid_bg.bg_color, grid_bg.grid_color, grid_bg.grid_thickness)
			)
		if thickness_slider:
			thickness_slider.value = grid_bg.grid_thickness
			thickness_slider.value_changed.connect(func(val): 
				grid_bg.grid_thickness = val
				NetworkManager.send_grid_settings(grid_bg.bg_color, grid_bg.grid_color, grid_bg.grid_thickness)
			)

	if server_button:
		server_button.pressed.connect(func():
			NetworkManager.start_server()
			status_label.text = "Статус: Сервер запущен"
			server_button.disabled = true
			client_button.disabled = true
		)

	if client_button:
		client_button.pressed.connect(func():
			var ip = ip_line_edit.text.strip_edges()
			if ip == "": ip = "127.0.0.1"
			NetworkManager.start_client(ip)
			status_label.text = "Статус: Подключение к " + ip
		)

# Где лежат токены, или подсказка про «Доступ ко всем файлам»
func _refresh_status() -> void:
	if not status_label:
		return
	if NetworkManager.storage_hint != "":
		status_label.text = NetworkManager.storage_hint
	else:
		status_label.text = "Токены: " + NetworkManager.tokens_dir

func _on_remote_grid_settings(bg_c: Color, grid_c: Color, thick: float) -> void:
	if grid_bg:
		grid_bg.bg_color = bg_c
		grid_bg.grid_color = grid_c
		grid_bg.grid_thickness = thick
		if bg_color_picker: bg_color_picker.color = bg_c
		if grid_color_picker: grid_color_picker.color = grid_c
		if thickness_slider: thickness_slider.value = thick

# --- Сохранение / загрузка сцены ---

func _saves_dir() -> String:
	return NetworkManager.get_saves_dir()

# Текущие настройки фона и сетки — сохраняем их вместе со сценой
func _current_grid_data() -> Dictionary:
	if not grid_bg:
		return {}
	return {
		"bg_color": grid_bg.bg_color,
		"grid_color": grid_bg.grid_color,
		"grid_thickness": grid_bg.grid_thickness,
	}

func _default_scene_name() -> String:
	return "scene_" + Time.get_datetime_string_from_system().replace(":", "-").replace(" ", "_")

func _on_save_scene_pressed() -> void:
	var snapshot: Dictionary = drawing_canvas.build_snapshot() if drawing_canvas else {}
	if is_mobile:
		var name = save_name_edit.text.strip_edges()
		if name == "":
			name = _default_scene_name()
		if not name.to_lower().ends_with(".json"):
			name += ".json"
		var path = _saves_dir() + name
		var ok = NetworkManager.save_scene(path, _current_grid_data(), snapshot)
		status_label.text = ("Сохранено: " + name) if ok else ("Ошибка сохранения: " + path)
		_refresh_saves_list()
		return
	var fd = FileDialog.new()
	fd.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	fd.access = FileDialog.ACCESS_FILESYSTEM
	fd.current_dir = ProjectSettings.globalize_path(_saves_dir())
	fd.current_file = _default_scene_name() + ".json"
	fd.add_filter("*.json", "Сцена D&D")
	fd.size = Vector2i(640, 420)
	# Диалог вешаем на корень сцены, НЕ в панель настроек — иначе панель ломается
	fd.file_selected.connect(func(p: String):
		var ok = NetworkManager.save_scene(p, _current_grid_data(), snapshot)
		status_label.text = ("Сохранено: " + p) if ok else ("Ошибка сохранения: " + p)
	)
	_popup_dialog(fd)

func _on_load_scene_pressed() -> void:
	if is_mobile:
		_refresh_saves_list()
		return
	var fd = FileDialog.new()
	fd.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	fd.access = FileDialog.ACCESS_FILESYSTEM
	fd.current_dir = ProjectSettings.globalize_path(_saves_dir())
	fd.add_filter("*.json", "Сцена D&D")
	fd.size = Vector2i(640, 420)
	fd.file_selected.connect(func(p: String): _load_and_report(p))
	_popup_dialog(fd)

func _load_and_report(path: String) -> void:
	var ok = NetworkManager.load_scene(path)
	status_label.text = ("Загружено: " + path) if ok else ("Ошибка загрузки: " + path)

# Показывает FileDialog на корне сцены (не внутри панели настроек!),
# включает системный курсор на время показа и удаляет диалог после закрытия.
func _popup_dialog(fd: FileDialog) -> void:
	NetworkManager.dialog_open = true
	get_tree().root.add_child(fd)
	fd.visibility_changed.connect(func():
		if not fd.visible:
			NetworkManager.dialog_open = false
			fd.queue_free()
	)
	fd.popup_centered()

# Список сохранённых сцен (для Android — вместо файлового диалога)
func _refresh_saves_list() -> void:
	if not saves_list:
		return
	for child in saves_list.get_children():
		child.queue_free()
	var dir = DirAccess.open(_saves_dir())
	if not dir:
		return
	dir.list_dir_begin()
	var file_name = dir.get_next()
	var names: Array[String] = []
	while file_name != "":
		if file_name.to_lower().ends_with(".json") and not file_name.begins_with("."):
			names.append(file_name)
		file_name = dir.get_next()
	dir.list_dir_end()
	names.sort()
	for n in names:
		var btn = Button.new()
		btn.text = n
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		var full_path: String = _saves_dir() + n
		btn.pressed.connect(_load_and_report.bind(full_path))
		saves_list.add_child(btn)
	# После обновления прокручиваем окно вниз, чтобы список сцен был виден
	# (на Android список идёт последним и без этого остаётся за нижней гранью окна)
	_scroll_to_saves()

func _scroll_to_saves() -> void:
	var sc := get_node_or_null("Scroll") as ScrollContainer
	if sc == null:
		return
	# Даём контейнеру пересчитать размеры после добавления кнопок
	await get_tree().process_frame
	await get_tree().process_frame
	sc.scroll_vertical = int(sc.get_v_scroll_bar().max_value)
