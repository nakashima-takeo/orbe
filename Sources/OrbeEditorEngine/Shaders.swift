/// シェーダのソース。描画スレッドが最初に要る前に、実行時にコンパイルする（ビルド手順と同梱物を増やさない）。
///
/// 色は sRGB の値のまま、乗算済みアルファで合成する（線形にしない）。Core Text の字の縁の濃さと揃える。
enum Shaders {
  static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // 描く先の大きさ（px）と、図形と字の座標に足す左上（面を描く先の中の矩形に描く）。
    struct Target { float2 size; float2 origin; };

    float4 clip_position(float2 px, constant Target& target) {
      float2 at = px + target.origin;
      return float4(at.x / target.size.x * 2 - 1, 1 - at.y / target.size.y * 2, 0, 1);
    }

    struct Glyph { float2 position; float2 size; float2 uv; uint color; uint pad; };
    struct GlyphOut { float4 position [[position]]; float2 uv; float4 color; };

    vertex GlyphOut glyph_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 const device Glyph* glyphs [[buffer(0)]],
                                 constant Target& target [[buffer(1)]]) {
      Glyph g = glyphs[iid];
      float2 corner = float2(vid & 1, vid >> 1);
      float2 px = g.position + corner * g.size;
      GlyphOut out;
      out.position = clip_position(px, target);
      out.uv = g.uv + corner * g.size;
      out.color = unpack_unorm4x8_to_float(g.color);
      return out;
    }

    fragment float4 mono_fragment(GlyphOut in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
      constexpr sampler s(coord::pixel, filter::nearest);
      float a = atlas.sample(s, in.uv).r * in.color.a;
      return float4(in.color.rgb * a, a);
    }

    fragment float4 color_fragment(GlyphOut in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
      constexpr sampler s(coord::pixel, filter::nearest);
      return atlas.sample(s, in.uv) * in.color.a;
    }

    // 画面外に描いた 1 枚を、組の不透明度で重ねる（不透明度は 8bit に丸めない）。
    fragment float4 layer_fragment(GlyphOut in [[stage_in]], texture2d<float> layer [[texture(0)]],
                                   constant float& opacity [[buffer(0)]]) {
      constexpr sampler s(coord::pixel, filter::nearest);
      return layer.sample(s, in.uv) * opacity;
    }

    struct Shape { float4 rect; uint color; float radius; uint kind; uint pattern; };
    struct ShapeOut {
      float4 position [[position]];
      float2 local;
      float2 size;
      float radius;
      uint kind [[flat]];
      uint pattern [[flat]];
      float4 color;
    };

    vertex ShapeOut shape_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 const device Shape* shapes [[buffer(0)]],
                                 constant Target& target [[buffer(1)]]) {
      Shape s = shapes[iid];
      float2 corner = float2(vid & 1, vid >> 1);
      float2 px = s.rect.xy + corner * s.rect.zw;
      ShapeOut out;
      out.position = clip_position(px, target);
      out.local = corner * s.rect.zw;
      out.size = s.rect.zw;
      out.radius = s.radius;
      out.kind = s.kind;
      out.pattern = s.pattern;
      out.color = unpack_unorm4x8_to_float(s.color);
      return out;
    }

    // kind 0: 角の丸い矩形。kind 1: 右向きの三角（左辺が底辺）。kind 2: 右上がりの斜線で塗る矩形——pattern は下位から
    // 起点のずれ 12 ビット・横の周期 12 ビット・線の横の幅 8 ビット（どれも装置の画素）で、矩形の左上からの画素 (x, y) は
    // (x + y + 起点のずれ) を周期で割った余りが幅より小さければ線。kind 3: 水平破線——pattern の並びは kind 2 と同じで、
    // (x + 起点のずれ) を周期で割った余りが幅より小さければ線。
    fragment float4 shape_fragment(ShapeOut in [[stage_in]]) {
      if (in.kind == 2) {
        uint2 p = uint2(in.local);
        uint phase = (p.x + p.y + (in.pattern & 0xFFF)) % ((in.pattern >> 12) & 0xFFF);
        float on = phase < (in.pattern >> 24) ? in.color.a : 0.0;
        return float4(in.color.rgb * on, on);
      }
      if (in.kind == 3) {
        uint phase = (uint(in.local.x) + (in.pattern & 0xFFF)) % ((in.pattern >> 12) & 0xFFF);
        float on = phase < (in.pattern >> 24) ? in.color.a : 0.0;
        return float4(in.color.rgb * on, on);
      }
      float d;
      if (in.kind == 0) {
        float2 q = abs(in.local - in.size * 0.5) - in.size * 0.5 + in.radius;
        d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - in.radius;
      } else {
        float2 p = in.local;
        float half_h = in.size.y * 0.5;
        float slope = in.size.x / half_h;
        float edge = (abs(p.y - half_h) * slope + p.x - in.size.x) / sqrt(1.0 + slope * slope);
        d = max(edge, -p.x);
      }
      float a = clamp(0.5 - d, 0.0, 1.0) * in.color.a;
      return float4(in.color.rgb * a, a);
    }

    // 絵の差し込みの箱: 影 → 塗り → 枠線（内側）を 1 つの断片で重ねる。影は箱を縦に shadow_offset ずらした角丸の
    // 矩形を σ のガウスでぼかした濃さ（直線の縁の erfc を角丸の距離に当てた近似）で、箱の内側には落とさない（CSS の
    // box-shadow）。
    struct Box {
      float4 quad; float4 box; float4 radius; float stroke_width; float sigma; float shadow_offset;
      uint fill; uint stroke; uint shadow; uint pad;
    };
    struct BoxOut {
      float4 position [[position]];
      float4 box [[flat]];
      float4 radius [[flat]];
      float3 params [[flat]];
      float4 fill [[flat]];
      float4 stroke [[flat]];
      float4 shadow [[flat]];
    };

    vertex BoxOut box_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                             const device Box* boxes [[buffer(0)]],
                             constant Target& target [[buffer(1)]]) {
      Box b = boxes[iid];
      float2 corner = float2(vid & 1, vid >> 1);
      float2 px = b.quad.xy + corner * b.quad.zw;
      BoxOut out;
      out.position = clip_position(px, target);
      // 断片の段は描く先の座標の点で箱との距離を測るので、箱も描く先の座標にする。
      out.box = float4(b.box.xy + target.origin, b.box.zw);
      out.radius = b.radius;
      out.params = float3(b.stroke_width, b.sigma, b.shadow_offset);
      out.fill = unpack_unorm4x8_to_float(b.fill);
      out.stroke = unpack_unorm4x8_to_float(b.stroke);
      out.shadow = unpack_unorm4x8_to_float(b.shadow);
      return out;
    }

    // Abramowitz–Stegun 7.1.26（誤差 1.5e-7）。
    float erf_approx(float x) {
      float s = sign(x);
      float a = abs(x);
      float t = 1.0 / (1.0 + 0.3275911 * a);
      float y = 1.0 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t
                        + 0.254829592) * t * exp(-a * a);
      return s * y;
    }

    // 角ごとの半径 radii（左上・右上・右下・左下。y は下向き）の角丸の矩形への符号つき距離。
    float round_box(float2 p, float2 center, float2 half_size, float4 radii) {
      float2 d = p - center;
      float r = d.x < 0.0 ? (d.y < 0.0 ? radii.x : radii.w) : (d.y < 0.0 ? radii.y : radii.z);
      float2 q = abs(d) - half_size + r;
      return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }

    fragment float4 box_fragment(BoxOut in [[stage_in]]) {
      float2 p = in.position.xy;
      float2 half_size = in.box.zw * 0.5;
      float2 center = in.box.xy + half_size;
      float4 r = min(in.radius, float4(min(half_size.x, half_size.y)));
      float d = round_box(p, center, half_size, r);
      float inside = clamp(0.5 - d, 0.0, 1.0);
      float4 color = float4(0.0);
      if (in.params.y > 0.0 && in.shadow.a > 0.0) {
        float ds = round_box(p, center + float2(0.0, in.params.z), half_size, r);
        float a = 0.5 * (1.0 - erf_approx(ds / (in.params.y * 1.41421356))) * (1.0 - inside)
          * in.shadow.a;
        color = float4(in.shadow.rgb * a, a);
      }
      float fa = inside * in.fill.a;
      color = float4(in.fill.rgb * fa, fa) + color * (1.0 - fa);
      if (in.params.x > 0.0) {
        float sa = inside * clamp(0.5 + d + in.params.x, 0.0, 1.0) * in.stroke.a;
        color = float4(in.stroke.rgb * sa, sa) + color * (1.0 - sa);
      }
      return color;
    }

    // ミニマップの字: 字形の表の明度 × 明るさの係数（切り捨て）を α にした役割の色、全体に不透明度。
    struct MinimapCell { uint packed; uint role; };
    struct MinimapUniforms { float2 origin; float2 cell; float2 glyph; float ratio; float opacity; };
    struct MinimapOut { float4 position [[position]]; float2 uv; uint role [[flat]]; };

    vertex MinimapOut minimap_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                     const device MinimapCell* cells [[buffer(0)]],
                                     constant Target& target [[buffer(1)]],
                                     constant MinimapUniforms& u [[buffer(2)]]) {
      MinimapCell c = cells[iid];
      float2 corner = float2(vid & 1, vid >> 1);
      float2 at = float2(float(c.packed & 0xFFFFu), float((c.packed >> 16) & 0xFFu));
      float2 px = u.origin + (at + corner) * u.cell;
      MinimapOut out;
      out.position = clip_position(px, target);
      out.uv = float2(float(c.packed >> 24) * u.glyph.x, 0) + corner * u.glyph;
      out.role = c.role;
      return out;
    }

    fragment float4 minimap_fragment(MinimapOut in [[stage_in]], texture2d<float> sheet [[texture(0)]],
                                     constant MinimapUniforms& u [[buffer(0)]],
                                     constant uint* colors [[buffer(1)]]) {
      constexpr sampler s(coord::pixel, filter::nearest);
      float value = round(sheet.sample(s, in.uv).r * 255.0);
      float a = floor(value * u.ratio + 0.001);
      float4 color = unpack_unorm4x8_to_float(colors[in.role]);
      // 字を 8bit の乗算済みの絵に合成してから（色 × α を切り捨て）不透明度を掛ける段で丸める。
      float4 premultiplied = float4(floor(color.rgb * a + 0.001), a);
      return round(premultiplied * u.opacity) / 255.0;
    }
    """
}
