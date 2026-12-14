shader_type canvas_item;

// Растровая «живая» текстура активного слоя (повторяется по миру).
uniform sampler2D live_tex : filter_linear;
// Снимок всего, что нарисовано ниже активного слоя («запечённый» композит).
uniform sampler2D baked_tex : filter_linear;
// Маска активного слоя: альфа = насколько в этой точке видна живая текстура
// (лежит в TEXTURE спрайта чанка, фильтр nearest — резкие края).

uniform vec2 chunk_pos;
uniform vec2 chunk_size;
uniform vec2 live_tex_size;

// true  — зеркальный повтор: бесшовно для любой картинки, но копии отражены.
// false — обычный повтор «в пластину» (как в наброске InfiniteCanvas).
uniform bool mirror_tile = false;

vec2 tile_uv(vec2 pos, vec2 size) {
	vec2 cell = floor(pos / size);
	vec2 uv = fract(pos / size);
	if (mirror_tile) {
		uv = mix(uv, vec2(1.0) - uv, mod(cell, 2.0));
	}
	return uv;
}

void fragment() {
	// Точная мировая позиция пикселя: поле «прибито» к миру,
	// нарисованное не сдвигается при движении камеры.
	vec2 world_pos = chunk_pos + (UV * chunk_size);

	vec4 baked = texture(baked_tex, UV);
	vec4 live = texture(TEXTURE, UV); // маска активного слоя
	vec4 field = texture(live_tex, tile_uv(world_pos, live_tex_size));

	// Активная текстура ложится поверх запечённого слоя (мягкий край кисти).
	vec3 rgb = mix(baked.rgb, field.rgb, clamp(live.a, 0.0, 1.0));
	float alpha = mix(baked.a, 1.0, clamp(live.a, 0.0, 1.0));

	COLOR = vec4(rgb, alpha);
}