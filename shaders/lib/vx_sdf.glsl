// Distance field over the voxel occupancy volume (imgVoxelMask), and the tracing
// primitives built on top of it.
//
// Ported from rethinking-voxels' /lib/vx/voxelReading.glsl. The field stores, per
// voxel, the distance in blocks to the nearest occupied voxel, which lets a ray
// advance by that distance in one step instead of marching a voxel at a time
// (sphere tracing). It is what makes long rays cheap and, later, what gives cone
// tracing its soft shadows: the cone narrows by thisDist/w at every step.
//
// The field itself is built one propagation step per frame in /dimensions/shadowcomp1.csh.
// Distances saturate at VXRT_SDF_MAX, which is all short blocklight rays need.

#ifndef VX_SDF_GLSL
#define VX_SDF_GLSL

const float VXRT_INV_SQRT3 = 0.5773502691896258;

const uint VxSize = uint(exp2(LPV_SIZE));
const vec3 VxSize3 = vec3(float(VxSize));

// Continuous position in voxel space. Identical to GetLpvPosition() in
// /lib/lpv_common.glsl and to floor()'s argument in GetVoxelIndex() in
// /lib/voxel_write.glsl -- the LPV and the voxel mask share one grid.
vec3 GetVxPos(const in vec3 playerPos) {
	return playerPos + fract(cameraPosition) + 0.5 * VxSize3;
}

bool VxInRange(const in vec3 vxPos) {
	return all(greaterThanEqual(vxPos, vec3(0.5)))
	    && all(lessThanEqual(vxPos, VxSize3 - 0.5));
}

#ifndef RENDER_SHADOWCOMP
	#ifdef IS_VXRT_FINE
		#include "/lib/vx_fine.glsl"
	#endif

	uniform sampler3D texVxSdf1;
	uniform sampler3D texVxSdf2;

	// shadowcomp1 writes imgVxSdf1 on even frames, so that is the fresh copy.
	float GetVxSdf(const in vec3 vxPos) {
		if (!VxInRange(vxPos)) return VXRT_SDF_MAX;

		vec3 uv = vxPos / VxSize3;

		return (frameCounter % 2) == 0
			? textureLod(texVxSdf1, uv, 0).r
			: textureLod(texVxSdf2, uv, 0).r;
	}

	// The distance a ray should actually step. Coarse field only, deliberately.
	//
	// Sub-block detail used to be mixed in here, and that was the wrong place for it.
	// The fine volume stores occupancy, not distance, so a ray near geometry could only
	// advance one fine voxel per step -- it burned VXRT_RT_STEPS long before reaching
	// anything, and step exhaustion has no good answer (call it shadowed and every
	// surface speckles black, call it lit and light pours through walls). The shell also
	// has no interior, so any distance derived from it reports open space inside solid
	// walls.
	//
	// Both problems belong to *sphere tracing over an occupancy volume*, and neither
	// applies to a DDA: a grid walk stops at the first occupied cell it enters, so it
	// never inspects interiors, and its cost is the number of cells crossed rather than
	// a step budget. So the fine volume now feeds VxDdaOccluded instead, and this stays
	// on the coarse field where sphere tracing works properly.
	//
	// The split is the same one VXRT_EXACT_SHADOWS already draws: the cone decides how
	// soft a shadow is, the DDA decides what shape it is. Sub-block geometry is a
	// question about shape.
	float VxTraceDist(const in vec3 pos) {
		return GetVxSdf(pos);
	}

	vec3 VxSdfGradient(const in vec3 vxPos) {
		const float epsilon = 0.5;
		vec3 grad;

		for (int k = 0; k < 3; k++) {
			vec3 offset = 0.5 * epsilon * vec3(equal(ivec3(k), ivec3(0, 1, 2)));
			grad[k] = (GetVxSdf(vxPos + offset) - GetVxSdf(vxPos - offset)) / epsilon;
		}

		return grad;
	}

	// Sphere trace: step by the distance to the nearest surface until that
	// distance collapses to zero (a hit) or the ray leaves the volume.
	float VxSphereTrace(const in vec3 origin, const in vec3 dir, const in float maxDist, out bool hit) {
		float w = 0.0;
		hit = false;

		for (int k = 0; k < VXRT_RT_STEPS; k++) {
			vec3 pos = origin + w * dir;
			if (!VxInRange(pos)) break;

			float dist = GetVxSdf(pos);

			if (dist < 0.02) {
				hit = true;
				break;
			}

			w += max(dist, 0.02);
			if (w > maxDist) break;
		}

		return min(w, maxDist);
	}

	float VxInfNorm(const in vec3 v) {
		return max(max(abs(v.x), abs(v.y)), abs(v.z));
	}

	// Cone trace from a surface toward a light, returning visibility in 0..1.
	//
	// The cone's half-angle is clamped to thisDist/w at every step, so a ray that
	// merely grazes an occluder comes back partially occluded rather than fully
	// shadowed. That is the whole soft-shadow mechanism -- no jitter, no blur pass.
	// Ported from coneTrace() in rethinking-voxels' /lib/vx/voxelReading.glsl.
	//
	// The penumbra estimator is RV's plain min(thisDist / w), and the ray is normalised
	// by the INFINITY norm, both exactly as coneTrace() does it.
	//
	// I had replaced both: Inigo Quilez's triangulated estimator, and Euclidean
	// normalisation so that w and thisDist shared units. In isolation each is more
	// correct -- the naive estimator does overestimate penumbra width, and RV's mixed
	// units do quietly widen the cone. Together they tightened every cone by up to a
	// factor of sqrt(3), and a tight cone grazing along a surface it started on reports
	// itself half-occluded for the whole length of the ray. On a large flat floor with a
	// light low in the scene that is a broad soft stripe following the light direction,
	// which is what the "weird shadow artifacts" were.
	//
	// RV's looseness is not sloppiness, it is the margin that keeps grazing rays out of
	// their own surface. Under VXRT_EXACT_SHADOWS a wider cone costs nothing but a
	// slightly softer penumbra, because the DDA -- not the cone -- decides where the
	// shadow boundary actually falls.
	// skipNearTarget: how close to the target counts as arriving. Emissive blocks are
	// frequently opaque themselves -- lava, glowstone, sea lanterns all get tintColor 0
	// -- so a ray aimed at one is blocked by the very block it is sampling, and the
	// light never illuminates anything. Ending the trace at the edge of the light's own
	// block excludes exactly that block and nothing else, which a fixed backoff cannot
	// do: too small and the light self-occludes, too large and occluders near lights
	// get skipped and light bleeds past corners.
	float VxConeTraceVisibility(const in vec3 start, const in vec3 target, const in float coneAngle, const in float dither, const in float skipNearTarget) {
		vec3 delta = target - start;
		float euclidLen = length(delta);
		if (euclidLen < 1.0e-4) return 1.0;

		// RV's normalisation: dir is scaled so its LARGEST COMPONENT is 1, not so its
		// length is 1. w therefore counts infinity-norm units, which run up to sqrt(3)
		// shorter than Euclidean ones on a diagonal ray, so thisDist/w reads larger and
		// the cone stays wider. See the note above -- this is load-bearing, not an
		// accident of RV's code.
		float dirLen = VxInfNorm(delta);
		vec3 dir = delta / dirLen;

		// skipNearTarget arrives in blocks, so convert it into the same units.
		float skipInW = skipNearTarget * dirLen / euclidLen;

		float angle0 = max(coneAngle, 1.0e-5);
		float angle = angle0;

		bool blocked = false;
		bool reached = false;

		// Dithering the first step decorrelates banding between neighbouring pixels.
		float w = 0.001 + dither * max(GetVxSdf(start + 0.001 * dir), 0.0);

		for (int k = 0; k < VXRT_RT_STEPS; k++) {
			// Close enough that the only thing left to hit is the light itself.
			if (dirLen - w < skipInW) {
				reached = true;
				break;
			}

			float thisDist = VxTraceDist(start + w * dir);

			// Inside geometry: occluded, no ambiguity.
			if (thisDist < 0.0) {
				blocked = true;
				break;
			}

			angle = min(angle, thisDist / w);

			// Cone squeezed shut against an occluder: also genuinely occluded.
			if (angle < 0.01 * angle0) {
				blocked = true;
				break;
			}

			w += max(thisDist, 0.01);

			if (w > dirLen) {
				reached = true;
				break;
			}
		}

		#ifdef VXRT_EXACT_SHADOWS
			// Deliberately ignores `blocked` and `reached` entirely.
			//
			// Both of those are the cone deciding *occlusion*, and it decides it against
			// the trilinearly filtered field, whose zero isosurface is a rounded blob
			// version of the blocks -- so any shadow whose extent it determines comes
			// out curved. The step-exhaustion case is worse still: the locus where rays
			// run out of budget is a smooth surface with no relation to geometry at all.
			//
			// VxDdaOccluded answers occlusion exactly, over real cubes. So the split is
			// total: the DDA decides IF a light is blocked, and this function only
			// reports HOW SOFT the transition is. Returning 0 from here for any reason
			// puts the rounded isosurface back in charge of shadow shape, which is the
			// bug this whole path exists to avoid.
			//
			// Safe because a ray that enters geometry is caught by the DDA regardless.
			// `blocked` and `reached` are intentionally left unread on this path.
		#else
			// Without the exact test the cone must still guess, and guessing "lit" on
			// exhaustion leaks light through walls -- grazing rays never trip the angle
			// cutoff, so this is the only thing catching them.
			if (blocked || !reached) return 0.0;
		#endif

		return clamp((angle / angle0 - 0.01) / 0.99, 0.0, 1.0);
	}
#endif

#endif
