extends Node

const PORT = 4242
var peer = ENetMultiplayerPeer.new()
var is_server_mode: bool = false

# --- Журнал действий (источник правды — сервер; оффлайн — локальный) ---
var action_log: Array = []      # все примененные действия по порядку
var actions_undone: int = 0      # сколько последних действий откатано (для redo)
var action_seq: int = 0

# Полный журнал сцены на этом устройстве + сколько последних действий откачено.
# Нужен для сохранения сцены: откаченные (невидимые) действия в файл не пишем.
var scene_log: Array = []
var scene_undone_count: int = 0

# Папка с токенами (общая для всех скриптов)
var tokens_dir: String = ""
# На Android: DCIM/<имя-проекта>/ (публичная папка, доступная файловому менеджеру)
var base_shared_dir: String = ""
# Подсказка при недоступном DCIM (scoped storage)
var storage_hint: String = ""

# Таймер повторной проверки доступа к DCIM (пока доступ не включён)
var _storage_recheck_timer: Timer

# Открыт ли модальный диалог (FileDialog) — пока открыт, системный курсор обязателен
var dialog_open: bool = false
# Источники для библиотеки токенов: сначала пишемый tokens_dir,
# затем (на Android/в exe) встроенные картинки res://tokens как резерв
var token_scan_roots: Array = []

# Папка текстур фона (инструмент «Фон»): рядом с exe / DCIM/<проект>/textures
# на Android, резерв — user://textures. Устроено так же, как и токены.
var textures_dir: String = ""
var texture_scan_roots: Array = []

# Папка объектов (инструмент «Объекты»): как токены, но у объектов нет
# характеристик (ХП/Врем/КД), зато есть поворот и слой (выше/ниже других).
var objects_dir: String = ""
var object_scan_roots: Array = []

# Папка стен (инструмент «Стены»): как текстуры фона — рядом с exe /
# DCIM/<проект>/walls на Android, резерв — user://walls. Стены — это Line2D
# со штрихами по граням сетки, текстура тайлится вдоль линии.
var walls_dir: String = ""
var wall_scan_roots: Array = []

# Сигналы
signal action_received(action)
signal undo_command_received(action)
signal redo_command_received(action)
signal grid_settings_received(bg_c, grid_c, thick)
signal clear_scene_requested
signal scene_snapshot_requested(snapshot)
# Папка токенов / хранилища изменилась (например, после включения доступа к DCIM)
signal tokens_dir_changed
# Папка текстур фона изменилась (доступ к DCIM / новые файлы)
signal textures_dir_changed
# Папка объектов изменилась (доступ к DCIM / новые файлы)
signal objects_dir_changed
# Папка стен изменилась (доступ к DCIM / новые файлы)
signal walls_dir_changed

func _ready() -> void:
	_init_tokens_dir()
	_init_textures_dir()
	_init_objects_dir()
	_init_walls_dir()
	_setup_storage_recheck()

# При возврате в приложение из настроек Android перепроверяем доступ к файлам
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_IN and OS.get_name() == "Android":
		recheck_shared_dir()

# Есть ли реальное сетевое соединение (сервер запущен или клиент подключен к серверу)
func _is_online() -> bool:
	if is_server_mode:
		return true
	var p = multiplayer.multiplayer_peer
	var connected = p != null and p.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	return connected and not multiplayer.get_peers().is_empty()

func new_action_id() -> String:
	action_seq += 1
	return str(multiplayer.get_unique_id()) + "_" + str(action_seq) + "_" + str(Time.get_ticks_usec())

func _init_tokens_dir() -> void:
	# На Android/iOS путь к exe указывает внутрь APK — туда нельзя ни читать, ни писать.
	# На Android выносим папку в DCIM/<имя-проекта>/tokens, чтобы файлы были видны
	# обычным файловым менеджером. Если система не дала доступ (scoped storage) —
	# откатываемся на user:// (личная папка приложения).
	if OS.has_feature("editor"):
		tokens_dir = "res://tokens/"
	elif OS.get_name() == "Android":
		_init_android_shared_dir()
		if tokens_dir == "":
			tokens_dir = "user://tokens/"
	elif OS.get_name() == "iOS":
		# iOS — песочница, внешний диск недоступен
		tokens_dir = "user://tokens/"
	else:
		# Папка возле exe (десктоп): туда легко подкладывать свои PNG
		var base_path = OS.get_executable_path().get_base_dir()
		tokens_dir = base_path.path_join("tokens") + "/"

	# Пишемую папку создаём, если её нет
	if tokens_dir.begins_with("user://"):
		var dir = DirAccess.open("user://")
		if dir and not DirAccess.dir_exists_absolute(tokens_dir):
			dir.make_dir_recursive(tokens_dir)

	# Библиотека сканирует пишемую папку + встроенные токены (если они есть в сборке)
	token_scan_roots = [tokens_dir]
	var bundled = "res://tokens/"
	if bundled != tokens_dir and DirAccess.dir_exists_absolute(bundled):
		token_scan_roots.append(bundled)

# Папка текстур фона: как у токенов — рядом с exe, в DCIM/<проект>/textures на Android
func _init_textures_dir() -> void:
	if OS.has_feature("editor"):
		textures_dir = "res://textures/"
	elif OS.get_name() == "Android":
		# Если DCIM доступен, textures_dir уже выставлен в _try_android_shared_dir
		if textures_dir == "":
			textures_dir = "user://textures/"
	elif OS.get_name() == "iOS":
		textures_dir = "user://textures/"
	else:
		var base_path = OS.get_executable_path().get_base_dir()
		textures_dir = base_path.path_join("textures") + "/"

	if textures_dir.begins_with("user://"):
		var dir = DirAccess.open("user://")
		if dir and not DirAccess.dir_exists_absolute(textures_dir):
			dir.make_dir_recursive(textures_dir)

	# Папку создаём везде, чтобы она была видна сразу: в редакторе — в проекте,
	# на десктопе — рядом с exe, на Android — в DCIM (или в user:// как резерв).
	# Единственное исключение — res:// в собранной игре (там только чтение).
	if textures_dir.begins_with("res://") and not OS.has_feature("editor"):
		pass
	elif not DirAccess.dir_exists_absolute(textures_dir):
		DirAccess.make_dir_recursive_absolute(textures_dir)

	texture_scan_roots = [textures_dir]
	var bundled = "res://textures/"
	if bundled != textures_dir and DirAccess.dir_exists_absolute(bundled):
		texture_scan_roots.append(bundled)

# Папка объектов: как токены/текстуры — рядом с exe, в DCIM/<проект>/objects на Android
func _init_objects_dir() -> void:
	if OS.has_feature("editor"):
		objects_dir = "res://objects/"
	elif OS.get_name() == "Android":
		# Если DCIM доступен, objects_dir уже выставлен в _try_android_shared_dir
		if objects_dir == "":
			objects_dir = "user://objects/"
	elif OS.get_name() == "iOS":
		objects_dir = "user://objects/"
	else:
		var base_path = OS.get_executable_path().get_base_dir()
		objects_dir = base_path.path_join("objects") + "/"

	if objects_dir.begins_with("user://"):
		var dir = DirAccess.open("user://")
		if dir and not DirAccess.dir_exists_absolute(objects_dir):
			dir.make_dir_recursive(objects_dir)

	# Папку создаём везде, чтобы она была видна сразу: в редакторе — в проекте,
	# на десктопе — рядом с exe, на Android — в DCIM (или в user:// как резерв).
	# Единственное исключение — res:// в собранной игре (там только чтение).
	if objects_dir.begins_with("res://") and not OS.has_feature("editor"):
		pass
	elif not DirAccess.dir_exists_absolute(objects_dir):
		DirAccess.make_dir_recursive_absolute(objects_dir)

	object_scan_roots = [objects_dir]
	var bundobj = "res://objects/"
	if bundobj != objects_dir and DirAccess.dir_exists_absolute(bundobj):
		object_scan_roots.append(bundobj)

# Папка стен: как у текстур фона — рядом с exe, в DCIM/<проект>/walls на Android
func _init_walls_dir() -> void:
	if OS.has_feature("editor"):
		walls_dir = "res://walls/"
	elif OS.get_name() == "Android":
		# Если DCIM доступен, walls_dir уже выставлен в _try_android_shared_dir
		if walls_dir == "":
			walls_dir = "user://walls/"
	elif OS.get_name() == "iOS":
		walls_dir = "user://walls/"
	else:
		var base_path = OS.get_executable_path().get_base_dir()
		walls_dir = base_path.path_join("walls") + "/"

	if walls_dir.begins_with("user://"):
		var dir = DirAccess.open("user://")
		if dir and not DirAccess.dir_exists_absolute(walls_dir):
			dir.make_dir_recursive(walls_dir)

	# Папку создаём везде, чтобы она была видна сразу: в редакторе — в проекте,
	# на десктопе — рядом с exe, на Android — в DCIM (или в user:// как резерв).
	# Единственное исключение — res:// в собранной игре (там только чтение).
	if walls_dir.begins_with("res://") and not OS.has_feature("editor"):
		pass
	elif not DirAccess.dir_exists_absolute(walls_dir):
		DirAccess.make_dir_recursive_absolute(walls_dir)

	wall_scan_roots = [walls_dir]
	var bwall = "res://walls/"
	if bwall != walls_dir and DirAccess.dir_exists_absolute(bwall):
		wall_scan_roots.append(bwall)

# На Android: DCIM/<название проекта>/ — туда кладём tokens/ и saves/
func _init_android_shared_dir() -> void:
	# Запрашиваем разрешение на внешнее хранилище (на Android 11+ может не понадобиться,
	# а MANAGE_EXTERNAL_STORAGE включается только в настройках системы)
	OS.request_permission("android.permission.WRITE_EXTERNAL_STORAGE")
	if _try_android_shared_dir():
		return
	# Scoped storage закрыл прямой доступ к DCIM — подскажем, как включить.
	# Файлы никуда не пропадут: они временно лежат в приватной папке, а после
	# включения доступа приложение само перенесёт их в DCIM.
	# Добавляем точную причину отказа (код ошибки записи) — по ней сразу видно,
	# доступ закрыт из-за разрешения или из-за другого сбоя
	var reason_part = ""
	if last_storage_error != "":
		reason_part = "\nПричина: " + last_storage_error
	storage_hint = "«Доступ ко всем файлам» не включён: токены и сохранения пока хранятся в приватной папке. Включите доступ для приложения в настройках Android — файлы автоматически переедут в DCIM (папка видна любому файловому менеджеру)." + reason_part

# Пытается получить доступ к DCIM/<проект>/. При успехе настраивает общие пути.
func _try_android_shared_dir() -> bool:
	var dcim = OS.get_system_dir(OS.SYSTEM_DIR_DCIM)
	if dcim == "":
		return false
	var base = dcim.path_join(_sanitize_project_name())
	if not _dir_is_writable(base):
		# Подробная причина уходит в консоль (logcat) — пригодится для диагностики
		push_warning("[draw-my-fantasy] DCIM недоступен: " + last_storage_error)
		return false
	base_shared_dir = base
	tokens_dir = base.path_join("tokens") + "/"
	textures_dir = base.path_join("textures") + "/"
	objects_dir = base.path_join("objects") + "/"
	walls_dir = base.path_join("walls") + "/"
	# Подпапки tokens, textures, objects и walls создаём сразу, чтобы они
	# появились в DCIM ещё до первого файла
	DirAccess.make_dir_recursive_absolute(base.path_join("tokens"))
	DirAccess.make_dir_recursive_absolute(base.path_join("textures"))
	DirAccess.make_dir_recursive_absolute(base.path_join("objects"))
	DirAccess.make_dir_recursive_absolute(base.path_join("walls"))
	return true

# Имя проекта, очищенное от символов, недопустимых в имени папки
func _sanitize_project_name() -> String:
	var proj = str(ProjectSettings.get_setting("application/config/name", "DnD"))
	for ch in ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]:
		proj = proj.replace(ch, "_")
	return proj

# Перепроверка доступа к DCIM: пользователь мог включить «Доступ ко всем файлам».
# Если доступ появился — переносим токены/сейвы из приватной папки в публичную.
func recheck_shared_dir() -> bool:
	if OS.get_name() != "Android":
		return false
	if base_shared_dir != "":
		_stop_storage_recheck()
		return true
	if not _try_android_shared_dir():
		# Обновляем причину в подсказке, чтобы после нажатия «Проверить доступ»
		# было сразу видно, что именно не получилось сейчас
		if last_storage_error != "":
			storage_hint = "Доступ к DCIM всё ещё закрыт. Причина: " + last_storage_error
		else:
			storage_hint = "Доступ к DCIM всё ещё закрыт."
		return false
	# Доступ появился: мигрируем уже скачанные файлы из user:// в DCIM
	var old_tokens = "user://tokens/"
	if DirAccess.dir_exists_absolute(old_tokens):
		_copy_tree(old_tokens, tokens_dir)
	var old_saves = "user://saves/"
	var new_saves = base_shared_dir.path_join("saves") + "/"
	if DirAccess.dir_exists_absolute(old_saves):
		_copy_tree(old_saves, new_saves)
	var old_textures = "user://textures/"
	if DirAccess.dir_exists_absolute(old_textures):
		_copy_tree(old_textures, textures_dir)
	var old_objects = "user://objects/"
	if DirAccess.dir_exists_absolute(old_objects):
		_copy_tree(old_objects, objects_dir)
	var old_walls = "user://walls/"
	if DirAccess.dir_exists_absolute(old_walls):
		_copy_tree(old_walls, walls_dir)
	# Пересобираем источники библиотеки токенов
	token_scan_roots = [tokens_dir]
	var bundled = "res://tokens/"
	if bundled != tokens_dir and DirAccess.dir_exists_absolute(bundled):
		token_scan_roots.append(bundled)
	storage_hint = ""
	_stop_storage_recheck()
	tokens_dir_changed.emit()
	# Для текстур фона — те же корни
	texture_scan_roots = [textures_dir]
	var btext = "res://textures/"
	if btext != textures_dir and DirAccess.dir_exists_absolute(btext):
		texture_scan_roots.append(btext)
	textures_dir_changed.emit()
	# Для объектов — те же корни
	object_scan_roots = [objects_dir]
	var bobj = "res://objects/"
	if bobj != objects_dir and DirAccess.dir_exists_absolute(bobj):
		object_scan_roots.append(bobj)
	objects_dir_changed.emit()
	# Для стен — те же корни
	wall_scan_roots = [walls_dir]
	var bwall = "res://walls/"
	if bwall != walls_dir and DirAccess.dir_exists_absolute(bwall):
		wall_scan_roots.append(bwall)
	walls_dir_changed.emit()
	return true

# Рекурсивно копирует содержимое папки from в to (старые файлы в to не трогаем)
func _copy_tree(from: String, to: String) -> void:
	DirAccess.make_dir_recursive_absolute(to)
	var dir = DirAccess.open(from)
	if not dir:
		return
	dir.list_dir_begin()
	var name = dir.get_next()
	while name != "":
		if name.begins_with("."):
			name = dir.get_next()
			continue
		var src = from.path_join(name)
		var dst = to.path_join(name)
		if dir.current_is_dir():
			_copy_tree(src, dst)
		else:
			var f = FileAccess.open(src, FileAccess.READ)
			if f:
				var data = f.get_buffer(f.get_length())
				f.close()
				var fo = FileAccess.open(dst, FileAccess.WRITE)
				if fo:
					fo.store_buffer(data)
					fo.close()
		name = dir.get_next()
	dir.list_dir_end()

# Пока DCIM недоступен — раз в 3 секунды проверяем, не появился ли доступ
func _setup_storage_recheck() -> void:
	if OS.get_name() != "Android" or base_shared_dir != "":
		return
	_storage_recheck_timer = Timer.new()
	_storage_recheck_timer.wait_time = 3.0
	_storage_recheck_timer.autostart = true
	_storage_recheck_timer.timeout.connect(_on_storage_recheck_timeout)
	add_child(_storage_recheck_timer)

func _on_storage_recheck_timeout() -> void:
	if base_shared_dir != "":
		_stop_storage_recheck()
		return
	recheck_shared_dir()

func _stop_storage_recheck() -> void:
	if _storage_recheck_timer:
		_storage_recheck_timer.stop()
		_storage_recheck_timer.queue_free()
		_storage_recheck_timer = null

# Создаёт папку (если нужно) и проверяет, можно ли туда реально записать файл.
# При неудаче заполняет last_storage_error причиной (для диагностики).
var last_storage_error: String = ""

func _dir_is_writable(dir: String) -> bool:
	var err = DirAccess.make_dir_recursive_absolute(dir)
	if err != OK and not DirAccess.dir_exists_absolute(dir):
		last_storage_error = "не удалось создать папку %s: %s" % [dir, error_string(err)]
		return false
	# Обычное (не скрытое) имя — на Android скрытые файлы ведут себя по-разному
	var probe = dir.path_join("write_test_" + str(Time.get_ticks_usec()) + ".tmp")
	var f = FileAccess.open(probe, FileAccess.WRITE)
	if not f:
		last_storage_error = "не удалось записать %s: %s" % [probe, error_string(FileAccess.get_open_error())]
		return false
	f.close()
	DirAccess.remove_absolute(probe)
	last_storage_error = ""
	return true

# Где хранить сохранённые сцены: на Android рядом с токенами (DCIM), иначе user://saves
func get_saves_dir() -> String:
	var d: String
	if base_shared_dir != "":
		d = base_shared_dir.path_join("saves") + "/"
	else:
		d = "user://saves/"
	DirAccess.make_dir_recursive_absolute(d)
	return d

# Ищет файл токена: сначала в пишемой папке (там лежат принятые по сети файлы),
# затем во встроенных ресурсах res://tokens. Возвращает первый существующий путь.
func get_token_path(rel_path: String) -> String:
	for root in token_scan_roots:
		var p = root.path_join(rel_path)
		if FileAccess.file_exists(p):
			return p
	return tokens_dir.path_join(rel_path)

# Ищет файл текстуры фона: сначала в пишемой папке, затем во встроенных res://textures
func get_texture_path(rel_path: String) -> String:
	for root in texture_scan_roots:
		var p = root.path_join(rel_path)
		if FileAccess.file_exists(p):
			return p
	return textures_dir.path_join(rel_path)

# Ищет файл объекта: сначала в пишемой папке, затем во встроенных res://objects
func get_object_path(rel_path: String) -> String:
	for root in object_scan_roots:
		var p = root.path_join(rel_path)
		if FileAccess.file_exists(p):
			return p
	return objects_dir.path_join(rel_path)

# Ищет файл стены: сначала в пишемой папке, затем во встроенных res://walls
func get_wall_path(rel_path: String) -> String:
	for root in wall_scan_roots:
		var p = root.path_join(rel_path)
		if FileAccess.file_exists(p):
			return p
	return walls_dir.path_join(rel_path)

# Сохраняет принятый по сети файл текстуры (первый раз; повторные — пропуск)
func save_texture_file(rel_path: String, bytes: PackedByteArray) -> void:
	if rel_path == "" or bytes.is_empty():
		return
	var target = textures_dir.path_join(rel_path)
	if FileAccess.file_exists(target):
		return
	var base_dir = target.get_base_dir()
	if not DirAccess.dir_exists_absolute(base_dir):
		DirAccess.make_dir_recursive_absolute(base_dir)
	var f = FileAccess.open(target, FileAccess.WRITE)
	if f:
		f.store_buffer(bytes)
		f.close()

# Сохраняет принятый по сети файл объекта (первый раз; повторные — пропуск)
func save_object_file(rel_path: String, bytes: PackedByteArray) -> void:
	if rel_path == "" or bytes.is_empty():
		return
	var target = objects_dir.path_join(rel_path)
	if FileAccess.file_exists(target):
		return
	var base_dir = target.get_base_dir()
	if not DirAccess.dir_exists_absolute(base_dir):
		DirAccess.make_dir_recursive_absolute(base_dir)
	var f = FileAccess.open(target, FileAccess.WRITE)
	if f:
		f.store_buffer(bytes)
		f.close()

# Сохраняет принятый по сети файл стены (первый раз; повторные — пропуск).
# Возвращает true, если файл реально записан (новый) — вызывающий обновляет библиотеку.
func save_wall_file(rel_path: String, bytes: PackedByteArray) -> bool:
	if rel_path == "" or bytes.is_empty():
		return false
	var target = walls_dir.path_join(rel_path)
	if FileAccess.file_exists(target):
		return false
	var base_dir = target.get_base_dir()
	if not DirAccess.dir_exists_absolute(base_dir):
		DirAccess.make_dir_recursive_absolute(base_dir)
	var f = FileAccess.open(target, FileAccess.WRITE)
	if f:
		f.store_buffer(bytes)
		f.close()
		return true
	return false

func start_server(max_clients: int = 8) -> void:
	peer = ENetMultiplayerPeer.new()
	var error = peer.create_server(PORT, max_clients)
	if error == OK:
		multiplayer.multiplayer_peer = peer
		is_server_mode = true
		print("Сервер успешно запущен на порту: ", PORT)
	else:
		print("Ошибка создания сервера: ", error)

func start_client(ip: String) -> void:
	peer = ENetMultiplayerPeer.new()
	var error = peer.create_client(ip, PORT)
	if error == OK:
		multiplayer.multiplayer_peer = peer
		is_server_mode = false
		print("Подключение к серверу: ", ip)
	else:
		print("Ошибка подключения: ", error)

# --- Отправка действий (рисование и все изменения токенов) ---

# Отправитель применяет действие у себя ДО вызова send_action (для мгновенного отклика),
# поэтому приходящие по сети дубликаты пропускаются по id (см. apply_action в DrawingCanvas).
func send_action(action: Dictionary) -> void:
	if _is_online():
		if is_server_mode:
			action_log.append(action)
			actions_undone = 0
			_handle_action_received(action)
			for pid in multiplayer.get_peers():
				rpc_id(pid, "rpc_receive_action", action)
		else:
			# Своё действие к клиенту не возвращается с сервера —
			# поэтому сами добавляем его в журнал сцены
			scene_log.append(action)
			rpc_id(1, "server_request_action", action)
	else:
		# Оффлайн: локальный журнал, чтобы отмена/повтор работали и без сети
		action_log.append(action)
		actions_undone = 0
		_handle_action_received(action)

@rpc("any_peer", "call_local", "reliable")
func server_request_action(action: Dictionary) -> void:
	if is_server_mode:
		var sender = multiplayer.get_remote_sender_id()
		action_log.append(action)
		actions_undone = 0
		_handle_action_received(action)
		# Рассылаем всем, кроме отправителя (он уже применил действие у себя)
		for pid in multiplayer.get_peers():
			if pid != sender:
				rpc_id(pid, "rpc_receive_action", action)

@rpc("any_peer", "reliable")
func rpc_receive_action(action: Dictionary) -> void:
	_handle_action_received(action)

func _handle_action_received(action: Dictionary) -> void:
	scene_log.append(action)
	action_received.emit(action)

# --- Отмена / повтор (только сервер решает, что откатывать) ---

func request_undo() -> void:
	if _is_online():
		if is_server_mode:
			_do_undo()
		else:
			rpc_id(1, "server_request_undo")
	else:
		_do_undo()

func request_redo() -> void:
	if _is_online():
		if is_server_mode:
			_do_redo()
		else:
			rpc_id(1, "server_request_redo")
	else:
		_do_redo()

func _do_undo() -> void:
	if actions_undone >= action_log.size():
		return
	var action: Dictionary = action_log[action_log.size() - 1 - actions_undone]
	actions_undone += 1
	if _is_online():
		for pid in multiplayer.get_peers():
			rpc_id(pid, "rpc_undo_command", action)
	_handle_undo_command(action)

func _do_redo() -> void:
	if actions_undone <= 0:
		return
	var action: Dictionary = action_log[action_log.size() - actions_undone]
	actions_undone -= 1
	if _is_online():
		for pid in multiplayer.get_peers():
			rpc_id(pid, "rpc_redo_command", action)
	_handle_redo_command(action)

@rpc("any_peer", "call_local", "reliable")
func server_request_undo() -> void:
	if is_server_mode:
		_do_undo()

@rpc("any_peer", "call_local", "reliable")
func server_request_redo() -> void:
	if is_server_mode:
		_do_redo()

@rpc("any_peer", "reliable")
func rpc_undo_command(action: Dictionary) -> void:
	_handle_undo_command(action)

@rpc("any_peer", "reliable")
func rpc_redo_command(action: Dictionary) -> void:
	_handle_redo_command(action)

func _handle_undo_command(action: Dictionary) -> void:
	scene_undone_count += 1
	undo_command_received.emit(action)

func _handle_redo_command(action: Dictionary) -> void:
	scene_undone_count = max(0, scene_undone_count - 1)
	redo_command_received.emit(action)

# --- Настройки сетки (общая правка фона у всех) ---

func send_grid_settings(bg_c: Color, grid_c: Color, thick: float) -> void:
	if _is_online():
		if is_server_mode:
			rpc("rpc_receive_grid_settings", bg_c, grid_c, thick)
		else:
			rpc_id(1, "server_request_grid_settings", bg_c, grid_c, thick)

@rpc("any_peer", "call_local", "reliable")
func server_request_grid_settings(bg_c: Color, grid_c: Color, thick: float) -> void:
	if is_server_mode:
		rpc("rpc_receive_grid_settings", bg_c, grid_c, thick)

@rpc("any_peer", "call_local", "reliable")
func rpc_receive_grid_settings(bg_c: Color, grid_c: Color, thick: float) -> void:
	grid_settings_received.emit(bg_c, grid_c, thick)

# --- Сохранение / загрузка сцены ---

# Сохранить сцену в JSON-файл. Хранится СНИМОК текущего состояния (snapshot),
# а не последовательность шагов: при загрузке поле восстанавливается ровно
# таким, как выглядит сейчас (фон, стены, чернила, токены, объекты).
# snapshot собирает DrawingCanvas.build_snapshot(); grid — настройки фона/сетки.
# Если snapshot пуст (старый вызов) — сохраняется старый формат v1 (действия).
func save_scene(path: String, grid: Dictionary = {}, snapshot: Dictionary = {}) -> bool:
	var payload: Dictionary = {}
	if not snapshot.is_empty():
		payload = {
			"version": 2,
			"kind": "snapshot",
			"scene": _to_json(snapshot),
		}
	else:
		# Старый формат (последовательность действий) — только для совместимости
		var n: int = max(0, scene_log.size() - scene_undone_count)
		payload = {
			"version": 1,
			"actions": _to_json(scene_log.slice(0, n)),
		}
	if not grid.is_empty():
		payload["grid"] = _to_json(grid)
	var f = FileAccess.open(path, FileAccess.WRITE)
	if not f:
		return false
	f.store_string(JSON.stringify(payload))
	f.close()
	return true

# Загрузить сцену из JSON-файла: чистим карту на всех устройствах (если мы сервер),
# затем восстанавливаем состояние из снимка (v2) или проигрываем действия (v1).
func load_scene(path: String) -> bool:
	var f = FileAccess.open(path, FileAccess.READ)
	if not f:
		return false
	var data = JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(data) != TYPE_DICTIONARY:
		return false
	var grid: Dictionary = {}
	var raw_grid = data.get("grid", {})
	if typeof(raw_grid) == TYPE_DICTIONARY:
		var g = _from_json(raw_grid)
		if typeof(g) == TYPE_DICTIONARY:
			grid = g
	var version: int = int(data.get("version", 1))
	if data.get("kind", "") == "snapshot" or version >= 2:
		var scene: Dictionary = {}
		var raw_scene = data.get("scene", {})
		if typeof(raw_scene) == TYPE_DICTIONARY:
			var s = _from_json(raw_scene)
			if typeof(s) == TYPE_DICTIONARY:
				scene = s
		_replace_scene_snapshot(scene, grid)
		return true
	var raw_actions = data.get("actions", [])
	if typeof(raw_actions) != TYPE_ARRAY:
		return false
	var actions: Array = []
	for ra in raw_actions:
		var a = _from_json(ra)
		if typeof(a) == TYPE_DICTIONARY:
			actions.append(a)
	_replace_scene(actions, grid)
	return true

# Полная замена сцены снимком: очистка (у всех, если мы сервер) + сборка из снимка.
func _replace_scene_snapshot(snapshot: Dictionary, grid: Dictionary = {}) -> void:
	var online_server: bool = _is_online() and is_server_mode
	if online_server:
		for pid in multiplayer.get_peers():
			rpc_id(pid, "rpc_apply_snapshot", snapshot)
	_handle_clear_scene()   # локальная очистка холста + сброс журнала
	action_log = []
	actions_undone = 0
	if not grid.is_empty():
		_apply_grid_data(grid, online_server)
	# У себя собираем сцену сразу; остальные устройства — по RPC
	scene_snapshot_requested.emit(snapshot)

@rpc("any_peer", "reliable")
func rpc_apply_snapshot(snapshot: Dictionary) -> void:
	_handle_clear_scene()
	action_log = []
	actions_undone = 0
	scene_snapshot_requested.emit(snapshot)

# Полная замена сцены: очистка (у всех, если мы сервер) + повторное применение действий.
func _replace_scene(actions: Array, grid: Dictionary = {}) -> void:
	var online_server: bool = _is_online() and is_server_mode
	if online_server:
		for pid in multiplayer.get_peers():
			rpc_id(pid, "rpc_clear_scene")
	_handle_clear_scene()   # локальная очистка холста
	action_log = actions.duplicate(true)
	actions_undone = 0
	if not grid.is_empty():
		_apply_grid_data(grid, online_server)
	# Применяем все действия: свой экземпляр применяет сразу, остальные — по RPC.
	# scene_log у всех пополняется в _handle_action_received в правильном порядке.
	for a in actions:
		if online_server:
			for pid in multiplayer.get_peers():
				rpc_id(pid, "rpc_receive_action", a)
		_handle_action_received(a)

func _apply_grid_data(grid: Dictionary, broadcast: bool) -> void:
	var bg_c: Color = grid.get("bg_color", Color(0.15, 0.15, 0.18, 1.0))
	var grid_c: Color = grid.get("grid_color", Color(0.3, 0.3, 0.3, 0.4))
	var thick: float = float(grid.get("grid_thickness", 1.0))
	if broadcast:
		rpc("rpc_receive_grid_settings", bg_c, grid_c, thick)
	grid_settings_received.emit(bg_c, grid_c, thick)

@rpc("any_peer", "reliable")
func rpc_clear_scene() -> void:
	_handle_clear_scene()

func _handle_clear_scene() -> void:
	scene_log = []
	scene_undone_count = 0
	clear_scene_requested.emit()

# --- Сериализация действий в JSON и обратно ---
# Vector2/Color/PackedVector2Array/PackedByteArray помечаем тегом "__t",
# чтобы при загрузке не перепутать [x, y] с цветом [r, g, b, a].

func _to_json(v: Variant) -> Variant:
	match typeof(v):
		TYPE_VECTOR2:
			return {"__t": "v2", "d": [v.x, v.y]}
		TYPE_COLOR:
			return {"__t": "col", "d": [v.r, v.g, v.b, v.a]}
		TYPE_PACKED_VECTOR2_ARRAY:
			var pts: Array = []
			for p in v:
				pts.append([p.x, p.y])
			return {"__t": "pv2", "d": pts}
		TYPE_PACKED_BYTE_ARRAY:
			return {"__t": "pb", "d": Marshalls.raw_to_base64(v)}
		TYPE_ARRAY:
			var out: Array = []
			for item in v:
				out.append(_to_json(item))
			return out
		TYPE_DICTIONARY:
			var out: Dictionary = {}
			for k in v:
				out[str(k)] = _to_json(v[k])
			return out
		_:
			return v

func _from_json(v: Variant) -> Variant:
	if typeof(v) == TYPE_DICTIONARY:
		if v.has("__t"):
			match v["__t"]:
				"v2":
					var d: Array = v["d"]
					return Vector2(float(d[0]), float(d[1]))
				"col":
					var d: Array = v["d"]
					return Color(float(d[0]), float(d[1]), float(d[2]), float(d[3]))
				"pv2":
					var pts := PackedVector2Array()
					for p in v["d"]:
						pts.append(Vector2(float(p[0]), float(p[1])))
					return pts
				"pb":
					return Marshalls.base64_to_raw(v["d"])
		var out: Dictionary = {}
		for k in v:
			out[k] = _from_json(v[k])
		return out
	elif typeof(v) == TYPE_ARRAY:
		var out: Array = []
		for item in v:
			out.append(_from_json(item))
		return out
	return v
