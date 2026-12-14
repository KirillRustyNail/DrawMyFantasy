shader_type canvas_item;

// Перекраска объектов (инструмент «Объекты»).
// 1) Палитра: каждый пиксель, близкий к одному из найденных цветов картинки
//    (from_colors), заменяется на соответствующий to_colors с сохранением
//    относительной яркости — плоские области становятся ровно выбранным
//    цветом, а светотень картинки не теряется.
// 2) Общая тонировка (tint) поверх — старый режим «сделать объект одним
//    цветом» (например, зелёным).
// Пока активных цветов в палитре нет и тонировки нет — шейдер ничего не
// меняет и показывает исходную картинку.

uniform vec4 tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float tint_strength : hint_range(0.0, 1.0) = 0.0;

// Палитра: до 8 пар «найденный цвет -> цвет замены». Пустые пары
// (замена равна источнику) пропускаются в цикле — картинка не трогается.
uniform int palette_count = 0;
uniform vec4 from_colors[8];
uniform vec4 to_colors[8];
uniform float remap_threshold : hint_range(0.0, 1.5) = 0.6;

void fragment() {
	vec4 tex = texture(TEXTURE, UV);
	vec3 rgb = tex.rgb;
	if (palette_count > 0) {
		int best = -1;
		float best_d = remap_threshold;
		for (int i = 0; i < 8; i++) {
			if (i >= palette_count) {
				break;
			}
			// Пустая запись (замена = исходный цвет) — пропускаем
			if (distance(to_colors[i].rgb, from_colors[i].rgb) < 0.001) {
				continue;
			}
			float d = distance(rgb, from_colors[i].rgb);
			if (d < best_d) {
				best_d = d;
				best = i;
			}
		}
		if (best >= 0) {
			vec3 target = to_colors[best].rgb;
			float src_luma = dot(from_colors[best].rgb, vec3(0.299, 0.587, 0.114));
			if (src_luma < 0.001) {
				// Исходный цвет почти чёрный — просто заменяем выбранным цветом
				rgb = target;
			} else {
				float luma = dot(rgb, vec3(0.299, 0.587, 0.114));
				// Сохраняем относительную яркость пикселя: плоские области дают
				// ровно выбранный цвет, светотень остаётся светотенью
				rgb = target * clamp(luma / src_luma, 0.0, 2.5);
			}
		}
	}
	float l = dot(rgb, vec3(0.299, 0.587, 0.114));
	vec3 tinted = tint.rgb * (0.35 + 0.65 * l);
	rgb = mix(rgb, tinted, tint_strength);
	COLOR = vec4(rgb, tex.a);
}