#ifndef VX_FINE_GLSL
#define VX_FINE_GLSL

const int fineGrid = shapeDistnce * 2;
const uint VxFineSize = uint(fineGrid * VXRT_FINE_SCALE);
const vec3 VxFineSize3 = vec3(float(VxFineSize));

const float VxFineScale = float(VXRT_FINE_SCALE);
const float miniScale = VxFineScale * 4.0;

const int coarseHalf = int(exp2(LPV_SIZE)) / 2;

const uint flagHasBits = 1u;
const uint flagNotFull = 2u;
const uint flagSides = 4u;

#ifdef vxFillStag
	layout(r32ui) uniform uimage3D imgVxFine;
	layout(r32ui) uniform uimage3D imgVxFineFlag;
#else
	layout(r32ui) uniform readonly uimage3D imgVxFine;
	layout(r32ui) uniform readonly uimage3D imgVxFineFlag;
#endif

vec3 GetVxFinePos(const in vec3 playerPos) {
	return (playerPos + fract(cameraPosition)) * VxFineScale + 0.5 * VxFineSize3;
}

vec3 VxCoarseToFine(const in vec3 vxPos) {
	return (vxPos - float(coarseHalf)) * VxFineScale + 0.5 * VxFineSize3;
}

#ifdef vxFillStag
	void FlagBlok(const in ivec3 blokCoord, const in uint flagBits) {
		if (clamp(blokCoord, ivec3(0), ivec3(fineGrid - 1)) != blokCoord) return;

		imageAtomicOr(imgVxFineFlag, blokCoord, flagBits);
	}

	void StoreBits(const in ivec3 cell, const in uvec2 cellBits, const in ivec3 ownBlok) {
		if (clamp(cell, ivec3(0), ivec3(VxFineSize) - 1) != cell) return;

		if (cellBits.x != 0u) imageAtomicOr(imgVxFine, ivec3(cell.x * 2, cell.yz), cellBits.x);
		if (cellBits.y != 0u) imageAtomicOr(imgVxFine, ivec3(cell.x * 2 + 1, cell.yz), cellBits.y);

		ivec3 blokCoord = cell / VXRT_FINE_SCALE;
		if (blokCoord != ownBlok) FlagBlok(blokCoord, flagHasBits);
	}

	void FillTriangl(const in vec3 triPos[3], const in vec2 triUv[3], const in vec3 triNorml, const in vec3 blokMid, const in int triKind) {
		if (triKind == 0) return;

		bool isBlokEntity = (triKind & 4) != 0;
		vec3 centrPos = isBlokEntity ? (triPos[0] + triPos[1] + triPos[2]) / 3.0 : blokMid;
		ivec3 centrBlok = ivec3(floor(GetVxFinePos(centrPos) / VxFineScale));

		if (clamp(centrBlok, ivec3(0), ivec3(fineGrid - 1)) != centrBlok) return;

		vec3 realMid = vec3(centrBlok - fineGrid / 2) + 0.5 - fract(cameraPosition);
		bool notFull = false;

		for (int v = 0; v < 3; v++) {
			vec3 midDist = abs(triPos[v] - realMid);
			if (min(min(midDist.x, midDist.y), midDist.z) < 0.499) notFull = true;
		}

		#ifndef leafShadws
			if (!isBlokEntity && !notFull && (triKind & 2) != 0) return;
		#endif

		vec3 norml = cross(triPos[1] - triPos[0], triPos[2] - triPos[0]);
		if (dot(norml, norml) < 1.0e-14) return;

		norml = normalize(norml);
		if (dot(norml, triNorml) < 0.0) norml = -norml;

		vec3 absNorml = abs(norml);

		if (!isBlokEntity && !notFull && (triKind & 2) == 0) {
			for (int a = 0; a < 3; a++) {
				if (absNorml[a] > 0.999) FlagBlok(centrBlok, flagSides << (a * 2 + (triPos[0][a] > realMid[a] ? 1 : 0)));
			}

			return;
		}

		ivec3 ownBlok = ivec3(-1);

		if (!isBlokEntity) {
			ownBlok = centrBlok;
			FlagBlok(ownBlok, flagHasBits | (notFull ? flagNotFull : 0u));

			if (max(max(absNorml.x, absNorml.y), absNorml.z) > 0.999) {
				float wallDist = 0.5 - abs(dot(triPos[0] - realMid, norml));
				if (wallDist > 0.002 && wallDist < 0.035) return;
			}
		}

		int cornr = 0;
		float bestBend = 2.0;

		for (int c = 0; c < 3; c++) {
			vec3 sideA = triPos[(c + 1) % 3] - triPos[c];
			vec3 sideB = triPos[(c + 2) % 3] - triPos[c];
			float bend = abs(dot(sideA, sideB)) / max(length(sideA) * length(sideB), 1.0e-9);

			if (bend < bestBend) {
				bestBend = bend;
				cornr = c;
			}
		}

		int nextA = (cornr + 1) % 3;
		int nextB = (cornr + 2) % 3;

		vec3 edgeA = triPos[nextA] - triPos[cornr];
		vec3 edgeB = triPos[nextB] - triPos[cornr];
		vec2 uvA = triUv[nextA] - triUv[cornr];
		vec2 uvB = triUv[nextB] - triUv[cornr];

		vec2 sideLen = vec2(length(edgeA), length(edgeB));
		vec3 absA = abs(edgeA) / max(sideLen.x, 1.0e-9);
		vec3 absB = abs(edgeB) / max(sideLen.y, 1.0e-9);

		bool straigt = max(max(absA.x, absA.y), absA.z) > 0.999 && max(max(absB.x, absB.y), absB.z) > 0.999;
		ivec2 stepCont = ivec2(clamp(ceil(sideLen * miniScale * (straigt ? 1.0 : 1.5) - 0.01), vec2(1.0), vec2(48.0)));

		vec3 pushDir = (triKind & 8) != 0 ? -absNorml : -norml;
		vec3 basePos = triPos[cornr] + 0.01 * pushDir + vec3(0.0013, 0.0017, 0.0011);

		ivec3 lastCell = ivec3(-1);
		uvec2 cellBits = uvec2(0u);

		for (int y = 0; y < stepCont.y; y++) {
			for (int x = 0; x < stepCont.x; x++) {
				vec2 along = (vec2(x, y) + 0.5) / vec2(stepCont);
				if (along.x + along.y > 1.0001) break;

				if (textureLod(gtexture, triUv[cornr] + uvA * along.x + uvB * along.y, 0.0).a < 0.9) continue;

				ivec3 miniPos = ivec3(floor(GetVxFinePos(basePos + edgeA * along.x + edgeB * along.y) * 4.0));
				ivec3 cell = miniPos >> 2;
				ivec3 subPos = miniPos & 3;

				if (cell != lastCell) {
					StoreBits(lastCell, cellBits, ownBlok);
					lastCell = cell;
					cellBits = uvec2(0u);
				}

				int bitSpot = subPos.x + subPos.y * 4 + subPos.z * 16;
				if (bitSpot < 32) cellBits.x |= 1u << bitSpot;
				else cellBits.y |= 1u << (bitSpot - 32);
			}
		}

		StoreBits(lastCell, cellBits, ownBlok);
	}
#else
	bool VxBlokInFine(const in ivec3 voxel) {
		ivec3 blokCoord = voxel - coarseHalf + fineGrid / 2;

		return clamp(blokCoord, ivec3(0), ivec3(fineGrid - 1)) == blokCoord;
	}

	uint VxFineFlags(const in ivec3 voxel) {
		if (!VxBlokInFine(voxel)) return 0u;

		return imageLoad(imgVxFineFlag, voxel - coarseHalf + fineGrid / 2).r;
	}

	uint VxSideFlags(const in bvec3 axis, const in vec3 stepDir, const in bool isLeaving) {
		uint sideBits = 0u;

		for (int a = 0; a < 3; a++) {
			if (axis[a]) sideBits |= flagSides << (a * 2 + ((stepDir[a] > 0.0) == isLeaving ? 1 : 0));
		}

		return sideBits;
	}

	bool VxMiniFilled(const in vec3 vxPos) {
		ivec3 miniPos = ivec3(floor(VxCoarseToFine(vxPos) * 4.0));
		ivec3 cell = miniPos >> 2;
		ivec3 subPos = miniPos & 3;

		if (clamp(cell, ivec3(0), ivec3(VxFineSize) - 1) != cell) return false;

		int bitSpot = subPos.x + subPos.y * 4 + subPos.z * 16;
		uint wordBits = imageLoad(imgVxFine, ivec3(cell.x * 2 + (bitSpot >> 5), cell.yz)).r;

		return ((wordBits >> (bitSpot & 31)) & 1u) != 0u;
	}

	bool VxMiniHit(const in uvec2 cellBits, const in vec3 miniStart, const in vec3 miniDir, const in float maxT) {
		vec3 invDir = 1.0 / miniDir;
		vec3 stepDir = sign(miniDir);

		ivec3 mini = clamp(ivec3(floor(miniStart)), ivec3(0), ivec3(3));
		vec3 tMax = (vec3(mini) + max(stepDir, 0.0) - miniStart) * invDir;
		vec3 tDelta = abs(invDir);

		for (int k = 0; k < 10; k++) {
			int bitSpot = mini.x + mini.y * 4 + mini.z * 16;
			uint wordBits = bitSpot < 32 ? cellBits.x : cellBits.y;

			if (((wordBits >> (bitSpot & 31)) & 1u) != 0u) return true;

			bvec3 axis = lessThanEqual(tMax, min(tMax.yzx, tMax.zxy));
			if (min(min(tMax.x, tMax.y), tMax.z) > maxT) return false;

			mini += ivec3(axis) * ivec3(stepDir);
			tMax += vec3(axis) * tDelta;

			if (clamp(mini, ivec3(0), ivec3(3)) != mini) return false;
		}

		return false;
	}

	bool VxFineSegmnt(const in vec3 coarseStart, const in vec3 coarseDir, const in float segLen) {
		vec3 pos = VxCoarseToFine(coarseStart);
		vec3 dir = coarseDir * VxFineScale;
		dir += vec3(equal(dir, vec3(0.0))) * 1.0e-6;

		vec3 invDir = 1.0 / dir;
		vec3 stepDir = sign(dir);

		ivec3 cell = ivec3(floor(pos));
		vec3 tMax = (vec3(cell) + max(stepDir, 0.0) - pos) * invDir;
		vec3 tDelta = abs(invDir);
		float tNow = 0.0;

		for (int k = 0; k < 3 * VXRT_FINE_SCALE + 2; k++) {
			if (clamp(cell, ivec3(0), ivec3(VxFineSize) - 1) != cell) return false;

			uvec2 cellBits = uvec2(
				imageLoad(imgVxFine, ivec3(cell.x * 2, cell.yz)).r,
				imageLoad(imgVxFine, ivec3(cell.x * 2 + 1, cell.yz)).r
			);

			if ((cellBits.x | cellBits.y) != 0u) {
				vec3 miniStart = (pos + dir * tNow - vec3(cell)) * 4.0;
				if (VxMiniHit(cellBits, miniStart, dir * 4.0, segLen - tNow)) return true;
			}

			bvec3 axis = lessThanEqual(tMax, min(tMax.yzx, tMax.zxy));
			tNow = min(min(tMax.x, tMax.y), tMax.z);
			if (tNow > segLen) return false;

			cell += ivec3(axis) * ivec3(stepDir);
			tMax += vec3(axis) * tDelta;
		}

		return false;
	}
#endif

#endif
