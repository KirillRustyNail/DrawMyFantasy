class_name TextureChunk
extends Node2D

# Чанк текстурированного фона (идея из наброска InfiniteCanvas/Chunk/reveal_shader).
#
# Растр не хранится «пиксель в пиксель»: картинку собирает шейдер из масок.
# В каждом чанке два слоя:
#   * live — АКТИВНАЯ текстура (та, которой рисуют сейчас) + её маска раскрытия
#            (альфа = насколько текстура видна в точке);
#   * baked — RGBA-снимок всего, что нарисовано РАНЬШЕ. Запекается при смене
#             активной текстуры и повторяет математику шейдера на CPU, поэтому
#             после переключения текстуры старые штрихи выглядят ровно так же.
#
# Текстуры повторяются по миру прямо в шейдере (мир-фиксированное бесшовное
# тайлирование), поэтому каждый штрих — это blend_rect мягкой круглой кисти
# в изображение маски, а не копирование пикселей текстуры.
#
# «Активный слой + запекание» позволяют рисовать ЛЮБОЕ число текстур без
# артефактов (в наброске было ровно 2 слота A/B плюс приоритет).

var chunk_size: int
var live_rel: String = ""       # относительный путь активной текстуры (пусто — слоя нет)

var baked_img: Image            # RGBA-снимок нижележащего слоя (прозрачный = пусто)
var baked_tex: ImageTexture
var live_img: Image             # маска активного слоя (альфа — видимость)
var live_mask_tex: ImageTexture
var live_image: Image           # исходная картинка активной текстуры (для запекания, общая)
var live_tex: ImageTexture      # активная текстура (униформа шейдера, общая)

var sprite: Sprite2D

# Чанк ставится в позицию ДО вызова: add_child(ch); ch.init_chunk(...) —
# shader'у нужен корректный chunk_pos (global_position).
func init_chunk(size: int, tex: ImageTexture, tex_image: Image, shader: Shader) -> void:
	chunk_size = size
	live_tex = tex
	live_image = tex_image

	baked_img = Image.create(size, size, false, Image.FORMAT_RGBA8)
	baked_img.fill(Color(0, 0, 0, 0))  # полностью прозрачно = ничего не нарисовано
	baked_tex = ImageTexture.create_from_image(baked_img)

	live_img = Image.create(size, size, false, Image.FORMAT_RGBA8)
	live_img.fill(Color(0, 0, 0, 0))
	live_mask_tex = ImageTexture.create_from_image(live_img)

	sprite = Sprite2D.new()
	sprite.texture = live_mask_tex  # в шейдере это TEXTURE — маска активного слоя
	sprite.centered = false
	# Без билинейного размытия краёв — граница раскрытия остаётся чёткой.
	sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST

	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("live_tex", tex)
	mat.set_shader_parameter("baked_tex", baked_tex)
	mat.set_shader_parameter("live_tex_size", Vector2(tex.get_size()))
	mat.set_shader_parameter("chunk_pos", global_position)
	mat.set_shader_parameter("chunk_size", Vector2(size, size))
	sprite.material = mat
	add_child(sprite)

# Впечатывает круглую кисть в маску активного слоя (центр — в локальных
# координатах чанка). Кисть белая с мягким краем — перекрывающиеся отпечатки
# накапливают альфу и сливаются в сплошной фон без «колец».
func paint(local_pos: Vector2, brush: Image, radius: int) -> void:
	var brush_size: Vector2i = brush.get_size()
	var dst := Vector2i(floori(local_pos.x), floori(local_pos.y)) - Vector2i(radius, radius)
	var src_pos := Vector2i.ZERO
	if dst.x < 0:
		src_pos.x = -dst.x
		dst.x = 0
	if dst.y < 0:
		src_pos.y = -dst.y
		dst.y = 0
	var w := mini(brush_size.x - src_pos.x, chunk_size - dst.x)
	var h := mini(brush_size.y - src_pos.y, chunk_size - dst.y)
	if w <= 0 or h <= 0:
		return
	live_img.blend_rect(brush, Rect2i(src_pos, Vector2i(w, h)), dst)
	live_mask_tex.update(live_img)

# Ластик фона: полностью убирает альфу в круге И из активного слоя, И из
# запечённого снимка (из blend'а прозрачным не выйти — поэтому пиксельный цикл).
func erase_circle(local_pos: Vector2, radius: float) -> void:
	var r2 := radius * radius
	var minx := maxi(0, floori(local_pos.x - radius))
	var maxx := mini(chunk_size - 1, ceili(local_pos.x + radius))
	var miny := maxi(0, floori(local_pos.y - radius))
	var maxy := mini(chunk_size - 1, ceili(local_pos.y + radius))
	for y in range(miny, maxy + 1):
		for x in range(minx, maxx + 1):
			if Vector2(x + 0.5, y + 0.5).distance_squared_to(local_pos) < r2:
				live_img.set_pixel(x, y, Color(0, 0, 0, 0))
				baked_img.set_pixel(x, y, Color(0, 0, 0, 0))
	live_mask_tex.update(live_img)
	baked_tex.update(baked_img)

# Переключение активного слоя на новую текстуру: текущий композит запекается
# в baked, маска активного слоя обнуляется и берёт новую текстуру.
func set_live_layer(rel: String, tex: ImageTexture, tex_image: Image) -> void:
	_bake_into_baked()
	live_rel = rel
	live_tex = tex
	live_image = tex_image
	live_img.fill(Color(0, 0, 0, 0))
	live_mask_tex.update(live_img)
	var mat := sprite.material as ShaderMaterial
	mat.set_shader_parameter("live_tex", tex)
	mat.set_shader_parameter("live_tex_size", Vector2(tex.get_size()))

# Запекание текущего композита: повторяет математику шейдера на CPU
# (rgb = mix(baked, field, live.a); alpha = mix(baked.a, 1.0, live.a)).
# Мир фиксирован, поэтому образец текстуры берётся по мировым координатам
# с тайловым повторением — ровно как tile_uv() в шейдере при mirror_tile=false.
func _bake_into_baked() -> void:
	if live_image == null or live_image.get_width() <= 0:
		return
	var tw := live_image.get_width()
	var th := live_image.get_height()
	var bx := floori(global_position.x)
	var by := floori(global_position.y)
	for y in chunk_size:
		for x in chunk_size:
			var la := live_img.get_pixel(x, y).a
			if la <= 0.0:
				continue
			var la_c := clampf(la, 0.0, 1.0)
			var bk := baked_img.get_pixel(x, y)
			var field := live_image.get_pixel(_wrap(bx + x, tw), _wrap(by + y, th))
			# mix(baked.rgb, field.rgb, live.a) покомпонентно — у Color в Godot 4
			# нет свойства .rgb, поэтому берём каналы по отдельности.
			var r := lerpf(bk.r, field.r, la_c)
			var g := lerpf(bk.g, field.g, la_c)
			var bb := lerpf(bk.b, field.b, la_c)
			var alpha := lerpf(bk.a, 1.0, la_c)
			baked_img.set_pixel(x, y, Color(r, g, bb, alpha))
	baked_tex.update(baked_img)

# Повторение тайла: положительный остаток от деления (мир может уходить в минус).
func _wrap(v: int, m: int) -> int:
	var r := v % m
	if r < 0:
		r += m
	return r

# Полный RGBA-снимок чанка «как он выглядит сейчас»: запечённый композит плюс
# активный слой поверх (та же математика, что в _bake_into_baked, но БЕЗ
# изменения состояния чанка). Используется при сохранении сцены.
func composite_image() -> Image:
	var w := baked_img.get_width()
	var h := baked_img.get_height()
	var img := Image.create_from_data(w, h, false, baked_img.get_format(), baked_img.get_data())
	if live_image == null or live_image.get_width() <= 0:
		return img
	var tw := live_image.get_width()
	var th := live_image.get_height()
	var bx := floori(global_position.x)
	var by := floori(global_position.y)
	for y in chunk_size:
		for x in chunk_size:
			var la := live_img.get_pixel(x, y).a
			if la <= 0.0:
				continue
			var la_c := clampf(la, 0.0, 1.0)
			var bk := img.get_pixel(x, y)
			var field := live_image.get_pixel(_wrap(bx + x, tw), _wrap(by + y, th))
			var r := lerpf(bk.r, field.r, la_c)
			var g := lerpf(bk.g, field.g, la_c)
			var b := lerpf(bk.b, field.b, la_c)
			var a := lerpf(bk.a, 1.0, la_c)
			img.set_pixel(x, y, Color(r, g, b, a))
	return img

# Восстанавливает чанк из запечённого RGBA-снимка (загрузка сохранёнки):
# активного слоя нет — только готовое изображение и пустая маска.
# Позиция чанка должна быть выставлена ДО вызова (как у init_chunk).
func init_from_image(size: int, img: Image, shader: Shader) -> void:
	chunk_size = size
	baked_img = img
	baked_tex = ImageTexture.create_from_image(img)
	live_img = Image.create(size, size, false, Image.FORMAT_RGBA8)
	live_img.fill(Color(0, 0, 0, 0))
	live_mask_tex = ImageTexture.create_from_image(live_img)
	live_rel = ""
	live_image = null
	# Заглушка активной текстуры: маска пустая (альфа 0), поэтому шейдер всегда
	# покажет запечённый слой, а текстура-заглушка на результат не влияет
	var stub := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	stub.fill(Color.WHITE)
	live_tex = ImageTexture.create_from_image(stub)
	sprite = Sprite2D.new()
	sprite.texture = live_mask_tex
	sprite.centered = false
	sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("live_tex", live_tex)
	mat.set_shader_parameter("baked_tex", baked_tex)
	mat.set_shader_parameter("live_tex_size", Vector2(2, 2))
	mat.set_shader_parameter("chunk_pos", global_position)
	mat.set_shader_parameter("chunk_size", Vector2(size, size))
	sprite.material = mat
	add_child(sprite)
