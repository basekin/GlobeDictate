import GlobeDictateCore

/// Metal source for the globe, compiled when the app starts (there is no offline compiler here).
///
/// Everything per point happens in the vertex shader. The motion itself comes from
/// `GlobeDictateCore`; `startupPosition` repeats `StartupChoreography` and
/// `reaction` repeats `VoiceRegions`; tests compare them.
enum GlobeShaders {
    /// Of the dots, how many are left when the flying globe looks like the menu bar icon.
    private static let glyphShare: Float = 0.06
    private typealias Path = StartupChoreography
    private typealias Regions = VoiceRegions

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // Same layout as GlobeRenderer.Point.
    struct Point {
        float4 base;      // xyz on the unit sphere; w: 1 on land, 0 at sea
        float4 dust;      // xyz place in its dust ball; w: which ball, +1 or -1
        float4 flight;    // lag, looseness, kick, landing
        float4 look;      // size, tone, unevenness of the bulge, spare
    };

    // Same layout as GlobeRenderer.Uniforms.
    struct Uniforms {
        float3x3 rotation;
        float4 look;      // opacity of the pale ball, thinking, opacity of everything, grain size
        float4 startup;   // looseness, orbit, turn, fall
        float4 view;      // globe radius / half the width, half the width in px, px per pt, dust opacity
        float4 motion;    // time, centre of the globe in half widths, width / height of the view
        float4 glyph;     // colour of the menu bar icon; w: how far the globe looks like it
        float4 tint;      // another colour for the dots; w: how much of it
        float4 regions[\(VoiceBands.count)];  // xyz direction as seen; w: how strongly it reacts
    };

    constant float eye = 4;                       // distance of the viewer in globe radii
    constant float3 ink = float3(0.035, 0.035, 0.045);
    constant float3 pale = float3(0.965, 0.965, 0.975);

    static float3 turnAroundY(float3 p, float angle) {
        float s = sin(angle), c = cos(angle);
        return float3(p.x * c + p.z * s, p.y, p.z * c - p.x * s);
    }

    // The next functions repeat StartupChoreography, with its numbers.
    constant float orbitSpeed = \(Path.orbitSpeed), impactSpeed = \(Path.impactSpeed);
    constant float spinSpeed = \(Path.spinSpeed);
    constant float fallDuration = \(Path.fallDuration), mergeDuration = \(Path.mergeDuration);
    constant float settleDuration = \(Path.settleDuration);

    static float ballDistance(float fall) {
        float progress = saturate(fall / mergeDuration);
        float left = 1 - progress * progress;
        return \(Path.orbitRadius) * left * left;
    }

    static float angleTurned(float fall) {
        if (fall <= 0) { return orbitSpeed * fall; }
        float falling = min(fall / fallDuration, 1.0);
        float turned = orbitSpeed * min(fall, fallDuration)
            + (impactSpeed - orbitSpeed) * fallDuration * falling * falling * falling / 3;
        float after = max(0.0, fall - fallDuration);
        float left = 1 - min(after / settleDuration, 1.0);
        return turned + spinSpeed * after
            + (impactSpeed - spinSpeed) * settleDuration * (1 - left * left * left) / 3;
    }

    static float3 dustPosition(Point p, constant Uniforms &u) {
        float lag = p.flight.x, loose = u.startup.x, orbit = u.startup.y, fall = u.startup.w;
        float then = fall - lag;
        float trail = lag / \(Path.longestLag);
        float behind = angleTurned(then) - angleTurned(fall) - loose * (0.3 + 2.8 * p.flight.y);
        float3 centre = float3(p.dust.w * ballDistance(then) * (1 + 0.12 * trail), 0, 0);
        float width = \(Path.ballRadius) * (1 - 0.6 * trail) * (1 + 0.5 * loose);
        return turnAroundY(centre, orbit + behind)
            + width * turnAroundY(p.dust.xyz, (lag > 0 ? 1 : 2) * orbit);
    }

    static float landedShare(Point p, constant Uniforms &u) {
        return smoothstep(0.25, 1.0, saturate((u.startup.w - fallDuration) / (settleDuration * p.flight.w)));
    }

    static float3 startupPosition(Point p, constant Uniforms &u) {
        float flight = saturate((u.startup.w - fallDuration) / (settleDuration * p.flight.w));
        float landed = landedShare(p, u);
        float turn = u.startup.z;
        if (flight >= 1) { return turnAroundY(p.base.xyz, turn); }
        float height = 17.54 * pow(flight, 1.5) * (1 - flight) * (1 - flight) * (1 - flight);
        float3 place = turnAroundY(p.base.xyz, turn - u.startup.y);
        float spray = max(0.0, p.flight.y * 4 - 3);
        float reach = \(Path.throwDistance) * height * (1 - spray) * (0.3 + 0.7 * p.flight.z)
            * place.x / sqrt(abs(place.x) + 0.1);
        float3 thrown = landed * place + float3(reach, 0, 0) + (0.36 + 1.1 * spray) * height * p.dust.xyz;
        return (1 - landed) * (1 - 0.5 * height) * dustPosition(p, u)
            + turnAroundY(thrown, u.startup.y - \(Path.throwTwist) * flight * abs(reach));
    }

    // Repeats VoiceRegions.
    static float reaction(float3 direction, constant Uniforms &u) {
        float calm = 1;
        for (int band = 0; band < \(VoiceBands.count); band++) {
            float3 away = direction - u.regions[band].xyz;
            float strength = u.regions[band].w;
            float reach = \(Regions.reach) + \(Regions.addedReach) * strength;
            calm *= 1 - strength * exp(-dot(away, away) / (reach * reach));
        }
        return 1 - calm;
    }

    // In half widths of the view, from its middle.
    static float2 project(float3 p, constant Uniforms &u) {
        return p.xy * (eye / (eye - p.z)) * u.view.x + u.motion.yz;
    }

    static float4 onScreen(float2 at, constant Uniforms &u) {
        return float4(at.x, at.y * u.motion.w, 0, 1);
    }

    // Black, then dark red, then bright red.
    static float3 heatColour(float heat) {
        float3 colour = mix(ink, float3(0.36, 0.045, 0.04), smoothstep(0.03, 0.34, heat));
        return mix(colour, float3(0.925, 0.27, 0.215), smoothstep(0.26, 0.82, heat));
    }

    // Same layout as WordShape.Uniforms. Lengths in points, from the middle of the view.
    struct Word {
        float4 course;    // how far the dots have gathered to the word, and then left it
        float4 plate;     // middle and half the size
        float4 caption;   // the same
        float4 globe;     // middle and size of the globe that stays, relative to before
    };

    // Set for the pipeline that turns the globe into a word; the ordinary one knows nothing of it.
    constant bool isWord [[function_constant(0)]];

    constant float3 dust = float3(0.985, 0.985, 1.0);

    struct Dot {
        float4 position [[position]];
        float size [[point_size]];
        float extent [[flat]];                    // the size again; [[point_size]] is write-only
        float radius [[flat]];
        float softness [[flat]];
        float4 colour [[flat]];                   // premultiplied
    };

    // One draw covers the dots of one layer, so that nearer dots end up on top:
    // 0 the far half, 1 the near half.
    vertex Dot dotVertex(uint id [[vertex_id]],
                         constant Point *points [[buffer(0)]],
                         constant Uniforms &u [[buffer(1)]],
                         constant uint &layer [[buffer(2)]],
                         constant bool &isHalo [[buffer(3)]],
                         constant Word &word [[buffer(4), function_constant(isWord)]],
                         constant float4 *places [[buffer(5), function_constant(isWord)]]) {
        Point p = points[id];
        float3 place = startupPosition(p, u);
        // Dust takes the look of its place on the globe only as it settles there.
        float landed = smoothstep(0.7, 1.0, landedShare(p, u));

        // The voice: in its regions dots grow, redden and rise, some further than others.
        float3 normal = u.rotation * turnAroundY(p.base.xyz, u.startup.z);
        float heat = reaction(normal, u);
        place *= 1 + \(Regions.height) * landed * heat * (0.75 + 0.5 * p.look.z);

        float3 at = u.rotation * place;
        float3 toEye = normalize(float3(0, 0, eye) - at);
        // 1 facing the viewer, 0 at the rim, negative behind. Dust has no rim, only depth.
        float facing = mix(at.z, dot(normal, toEye), landed);
        uint own = facing > 0 ? 1 : 0;

        float front = smoothstep(-0.16, 0.1, facing);
        float wave = u.look.y * pow(0.5 + 0.5 * sin(p.base.y * 5 - u.motion.x * 7), 3.0);
        float isSea = 1 - p.base.w;

        float radius = 0.0098 * p.look.x * mix(0.68, 1.0, front);
        radius *= 1 + front * (0.95 * heat + 0.7 * wave);
        // Sea dots are specks that swell with the voice, so the hotspot shows over oceans too.
        float swell = saturate(heat * 2.2);
        radius *= mix(1.0, 0.5 + 0.5 * swell, isSea);
        radius = mix(u.look.w * (0.0056 + 0.0036 * p.look.x), radius, landed);
        radius *= u.view.x * u.view.y * (eye / (eye - at.z));

        // The far side is a see-through gray, darker than the pale body and lighter than the front.
        float3 colour = mix(float3(0.26), heatColour(heat * (0.84 + 0.26 * p.look.z)), front);
        colour = mix(colour, u.tint.rgb, u.tint.w * mix(0.5, 1.0, front));
        float alpha = mix(0.5, 1.0, front) * mix(1.0, 0.25 + 0.75 * swell, isSea);
        // Whitish and grayer grains together show on dark and on light.
        colour = mix(float3(0.985, 0.985, 1.0) * mix(0.6, 1.0, p.look.y), colour, landed);
        alpha = mix(0.75 * u.view.w, alpha, landed);
        if (isHalo) {
            radius += 0.75 * u.view.z;
            colour = mix(float3(0.42), pale, landed);
            alpha *= mix(0.3, 0.55 * front, landed);
        }
        // On its way to the menu bar the globe turns into the icon: one colour, no halos, no sea,
        // and few but large dots instead of many small ones.
        float glyph = u.glyph.w;
        if (glyph > 0) {
            float few = 1 - smoothstep(0.0, 0.1, float(id) / \(GlobeRenderer.pointCount) - mix(1.0, \(Self.glyphShare), glyph));
            // Dot by dot, or all of them would be a dull gray halfway.
            colour = mix(colour, u.glyph.rgb, smoothstep(0.0, 0.25, 1.25 * glyph - p.look.y));
            alpha *= mix(1.0, isHalo ? 0.0 : p.base.w * mix(0.25, 1.0, front), glyph) * few;
            radius = mix(radius, \(MenuIconRenderer.dotShare) * u.view.x * u.view.y, glyph);
        }
        float2 middle = project(at, u);
        if (isWord) {
            float4 place = places[id];            // xy, radius; w: 0 superfluous, 1 of the word, 2 of the globe
            float point = u.view.z / u.view.y;
            // Not all at once: each dot has its own start.
            float gathered = smoothstep(0.0, 1.0, saturate(1.5 * word.course.x - 0.5 * p.flight.y));
            float left = smoothstep(0.0, 1.0, saturate(1.5 * word.course.y - 0.5 * p.flight.z));
            float thrown = 4 * gathered * (1 - gathered);
            float3 paint = isHalo ? pale : ink;
            float3 grain = isHalo ? float3(0.42) : dust * mix(0.6, 1.0, p.look.y);
            float2 goal = middle;
            if (place.w == 1) {
                goal = place.xy * point;
                radius = mix(radius, (place.z + (isHalo ? 0.75 : 0.0)) * u.view.z, gathered);
                colour = mix(colour, paint, gathered);
                alpha = mix(alpha, isHalo ? 0.22 : 1.0, gathered);
                if (gathered > 0.5) { own = 1; }
            } else if (place.w == 2) {
                goal = word.globe.xy * point + (middle - u.motion.yz) * word.globe.z;
                radius *= mix(1.0, 1.5 * word.globe.z, gathered);
            } else {
                alpha *= 1 - gathered;
            }
            float2 away = p.dust.xy * u.view.x;
            middle = mix(middle, goal, gathered) + 0.75 * thrown * away
                + left * (1.1 * away + float2(0, 0.35 * u.view.x));
            colour = mix(colour, grain, max(0.85 * thrown, left));
            alpha *= 1 - left;
            // Nothing is cut off at the edge of the panel.
            float2 inside = float2(1, 1 / u.motion.w) - abs(middle);
            alpha *= smoothstep(4.0, 14.0, min(inside.x, inside.y) / point);
        }
        // Dots smaller than a pixel get fainter instead of smaller.
        float drawn = max(radius, 0.6);
        alpha *= saturate((radius * radius) / (drawn * drawn));

        Dot out;
        // Dots of the other layer go outside the view, where they are clipped.
        out.position = own == layer ? onScreen(middle, u) : float4(4, 4, 0, 1);
        out.softness = isHalo ? 0.75 * u.view.z : 0.5;
        out.radius = drawn;
        out.extent = 2 * (drawn + 1);
        out.size = out.extent;
        out.colour = float4(colour, 1) * alpha;
        return out;
    }

    fragment float4 dotFragment(Dot in [[stage_in]], float2 coord [[point_coord]]) {
        float distance = length(coord - 0.5) * in.extent;
        return in.colour * (1 - smoothstep(in.radius - in.softness, in.radius + 0.5, distance));
    }

    // The tail of the flying globe. Each grain is where the globe was a moment ago, so the tail
    // follows the path and catches up after the landing.
    vertex Dot tailVertex(uint id [[vertex_id]],
                          constant Point *points [[buffer(0)]],
                          constant Uniforms &u [[buffer(1)]],
                          constant float3 *trail [[buffer(2)]],   // centre and radius in pt, newest first
                          constant uint &last [[buffer(3)]]) {
        Point p = points[id];
        float age = pow(p.flight.y, 1.4);         // 0 at the globe, 1 at the end of the tail
        float step = age * last;
        uint before = min(uint(step), last - 1);
        float3 then = mix(trail[before], trail[before + 1], step - before);
        float2 centre = then.xy + p.dust.xy * then.z * 0.85 * pow(1 - age, 0.8);
        // Nothing while the grain is still inside the globe, or again.
        float left = smoothstep(0.35, 1.3, distance(then.xy, trail[0].xy) / then.z);

        float radius = (0.45 + 0.5 * p.look.x * (1 - 0.6 * age)) * (0.75 + 0.25 * saturate(then.z / 40)) * u.view.z;
        float drawn = max(radius, 0.6);
        float alpha = 0.9 * left * (1 - age) * saturate((radius * radius) / (drawn * drawn));
        Dot out;
        out.position = onScreen(centre * u.view.z / u.view.y, u);
        out.softness = 0.5;
        out.radius = drawn;
        out.extent = 2 * (drawn + 1);
        out.size = out.extent;
        out.colour = float4(float3(0.985, 0.985, 1.0) * mix(0.55, 1.0, p.look.y), 1) * alpha;
        return out;
    }

    struct Body {
        float4 position [[position]];
        float2 at;                                // in half widths
        float3 round [[flat]];                    // centre and radius
        float strength [[flat]];
    };

    // A faint pale ball behind the dots, which keeps them readable on a dark background.
    vertex Body bodyVertex(uint id [[vertex_id]], constant Uniforms &u [[buffer(1)]]) {
        float limb = eye / sqrt(eye * eye - 1) * u.view.x;
        Body out;
        float2 corner = float2(id & 1, id >> 1) * 2 - 1;
        out.position = float4(corner, 0, 1);
        out.at = float2(corner.x, corner.y / u.motion.w);
        out.round = float3(project(float3(0), u), limb);
        out.strength = u.look.x * (1 - smoothstep(0.6, 1.0, u.glyph.w));
        return out;
    }

    fragment float4 bodyFragment(Body in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
        float2 away = (in.at - in.round.xy) / in.round.z;
        if (length(away) > 1.6) { return 0; }
        // The ball follows the outline, which risen dots near the rim push outwards.
        float outline = 1;
        float2 rim = away / max(length(away), 0.001);
        for (int step = 0; step <= 4; step++) {
            float up = 0.15 * step;
            float risen = 1 + \(Regions.height) * reaction(float3(rim * cos(up), sin(up)), u);
            float seen = cos(up) * risen * eye / (eye - sin(up) * risen);
            outline = max(outline, seen * sqrt(eye * eye - 1) / eye);
        }
        float inside = 1 - smoothstep(outline - 0.14, outline + 0.1, length(away));
        return float4(pale, 1) * in.strength * inside;
    }

    // The same ball on its way to a plate behind the word.
    fragment float4 plateFragment(Body in [[stage_in]], constant Uniforms &u [[buffer(1)]],
                                  constant Word &word [[buffer(4)]]) {
        float point = u.view.z / u.view.y;
        float gathered = smoothstep(0.1, 0.9, word.course.x);
        float2 middle = mix(in.round.xy, word.plate.xy * point, gathered);
        float2 size = mix(float2(in.round.z), word.plate.zw * point, gathered);
        float corner = mix(in.round.z, min(size.x, 20 * point), gathered);
        float2 beyond = abs(in.at - middle) - size + corner;
        float distance = length(max(beyond, 0)) + min(max(beyond.x, beyond.y), 0.0) - corner;
        float soft = mix(in.round.z, 22 * point, gathered);
        float inside = 1 - smoothstep(-0.14 * soft, 0.1 * soft, distance);
        float strength = mix(in.strength, 0.62, gathered);
        return float4(pale, 1) * strength * inside * (1 - smoothstep(0.0, 0.7, word.course.y));
    }

    struct Caption {
        float4 position [[position]];
        float2 at;
        float alpha [[flat]];
    };

    vertex Caption captionVertex(uint id [[vertex_id]], constant Uniforms &u [[buffer(1)]],
                                 constant Word &word [[buffer(4)]]) {
        Caption out;
        float2 corner = float2(id & 1, id >> 1);
        out.position = onScreen((word.caption.xy + (corner * 2 - 1) * word.caption.zw) * u.view.z / u.view.y, u);
        out.at = float2(corner.x, 1 - corner.y);
        out.alpha = smoothstep(0.7, 1.0, word.course.x) * (1 - smoothstep(0.0, 0.4, word.course.y));
        return out;
    }

    fragment float4 captionFragment(Caption in [[stage_in]], texture2d<float> text [[texture(0)]]) {
        constexpr sampler nearest(filter::linear);
        return float4(ink, 1) * text.sample(nearest, in.at).r * in.alpha * 0.8;
    }

    // Drawn last, over everything: multiplies the finished picture by the opacity, so that it
    // fades as a whole and no dot shows through another.
    fragment float4 veilFragment(Body in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
        return float4(u.look.z);
    }
    """
}
