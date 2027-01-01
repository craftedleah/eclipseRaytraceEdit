#ifndef VX_UPSAMPLE_GLSL
#define VX_UPSAMPLE_GLSL

uniform sampler2D texVxNormal1;
uniform sampler2D texVxNormal2;

float VxSurfaceMatch(const in ivec2 tapCoord, const in vec3 pixelPos, const in vec3 flatNorml, const in vec3 viewNorml, const in bool isHand) {
	vec3 tapNorml = (frameCounter % 2) == 0
		? texelFetch(texVxNormal1, tapCoord, 0).rgb
		: texelFetch(texVxNormal2, tapCoord, 0).rgb;

	float mismach = 2.0 * length(tapNorml - flatNorml);

	if (!isHand) {
		ivec2 tapPixel = tapCoord * rayRezolution;
		vec2 tapCord = (vec2(tapPixel) + 0.5) * texelSize;

		vec3 tapPos = toScreenSpace(vec3(tapCord / RENDER_SCALE - TAA_Offset * texelSize * 0.5, texelFetch(depthtex1, tapPixel, 0).x));
		float planeDist = abs(dot(viewNorml, tapPos - pixelPos));

		mismach += planeDist / (0.02 + 0.004 * length(pixelPos));
	}

	return mismach;
}

vec3 VxUpsampleLight(const in vec3 pixelPos, const in vec3 flatNorml, const in bool isHand) {
	vec3 viewNorml = mat3(gbufferModelView) * flatNorml;

	vec2 lowCoord = (gl_FragCoord.xy - 0.5) / float(rayRezolution);
	ivec2 baseCoord = ivec2(floor(lowCoord));
	vec2 fracCoord = fract(lowCoord);

	vec3 lightSum = vec3(0.0);
	float weightSum = 0.0;

	for (int t = 0; t < 4; t++) {
		ivec2 tapOffset = ivec2(t & 1, t >> 1);
		vec4 tap = texelFetch(texVxLight2, baseCoord + tapOffset, 0);

		if (tap.a <= 0.0) continue;

		vec2 blend = mix(1.0 - fracCoord, fracCoord, vec2(tapOffset));
		float weight = blend.x * blend.y * max(1.0 - VxSurfaceMatch(baseCoord + tapOffset, pixelPos, flatNorml, viewNorml, isHand), 0.0);

		lightSum += tap.rgb * weight;
		weightSum += weight;
	}

	if (weightSum > 0.01) return lightSum / weightSum;

	lightSum = vec3(0.0);
	weightSum = 0.0;

	vec3 bestLight = vec3(0.0);
	float bestMismach = 1.0e6;

	for (int y = -2; y <= 3; y++) {
		for (int x = -2; x <= 3; x++) {
			ivec2 tapCoord = baseCoord + ivec2(x, y);
			if (any(lessThan(tapCoord, ivec2(0)))) continue;

			vec4 tap = texelFetch(texVxLight2, tapCoord, 0);
			if (tap.a <= 0.0) continue;

			float mismach = VxSurfaceMatch(tapCoord, pixelPos, flatNorml, viewNorml, isHand);
			vec2 away = vec2(x, y) - fracCoord;
			float awaySq = dot(away, away);

			float weight = max(1.0 - mismach, 0.0) * exp(-0.5 * awaySq);
			lightSum += tap.rgb * weight;
			weightSum += weight;

			if (mismach + 0.05 * awaySq < bestMismach) {
				bestMismach = mismach + 0.05 * awaySq;
				bestLight = tap.rgb;
			}
		}
	}

	return weightSum > 1.0e-4 ? lightSum / weightSum : bestLight;
}

#endif
