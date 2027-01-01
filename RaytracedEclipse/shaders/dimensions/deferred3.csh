#define RENDER_DEFERRED

#include "/lib/res_params.glsl"

#ifdef TAA
    #include "/lib/TAA_jitter.glsl"
#endif

layout (local_size_x = 16, local_size_y = 16, local_size_z = 1) in;

const int VXRT_TILE_THREADS = 256;
const int VXRT_RESOLUTION = rayRezolution;

#if rayRezolution == 2
const vec2 workGroupsRender = vec2(0.5, 0.5);
#elif rayRezolution == 3
const vec2 workGroupsRender = vec2(0.3334, 0.3334);
#elif rayRezolution == 4
const vec2 workGroupsRender = vec2(0.25, 0.25);
#elif rayRezolution == 6
const vec2 workGroupsRender = vec2(0.1667, 0.1667);
#elif rayRezolution == 8
const vec2 workGroupsRender = vec2(0.125, 0.125);
#endif

#ifdef IS_VXRT_BLOCKLIGHT
    uniform int frameCounter;
    uniform vec3 cameraPosition;
    uniform vec3 previousCameraPosition;

    uniform mat4 gbufferModelViewInverse;
    uniform mat4 gbufferProjectionInverse;
    uniform mat4 gbufferPreviousModelView;
    uniform mat4 gbufferPreviousProjection;

    uniform sampler2D depthtex1;
    uniform sampler2D colortex8;

    uniform float viewWidth;
    uniform float viewHeight;

    #include "/lib/voxel_common.glsl"
    #include "/lib/vx_sdf.glsl"

    layout(rgba16f) uniform image2D imgVxLight;

    layout(rgba16f) uniform image2D imgVxNormal1;
    layout(rgba16f) uniform image2D imgVxNormal2;

    layout(rgba16i) uniform iimage2D imgVxLightSrc;

    uniform usampler1D texBlockData;

    shared int lightCount;
    shared ivec4 cumulatedPos;
    shared ivec4 cumulatedNormal;

    shared ivec4[VXRT_MAX_LIGHTS] lightCoords;
    shared vec3[VXRT_MAX_LIGHTS] lightPositions;
    shared vec3[VXRT_MAX_LIGHTS] lightColors;
    shared float[VXRT_MAX_LIGHTS] lightRanges;

    shared float[VXRT_MAX_LIGHTS] lightWeights;
    shared int[VXRT_MAX_LIGHTS] sortedIndex;

    const int lightSlotTotl = 1024;

    shared uint[lightSlotTotl] lightSlots;
    shared ivec3 tileMinPos;
    shared ivec3 tileMaxPos;

    vec2 VxDecodeVec2(float a) {
        const vec2 constant1 = 65535.0 / vec2(256.0, 65536.0);
        const float constant2 = 256.0 / 255.0;
        return fract(a * constant1) * constant2;
    }

    vec3 VxToScreenSpace(vec3 p) {
        vec4 iProjDiag = vec4(gbufferProjectionInverse[0].x, gbufferProjectionInverse[1].y, gbufferProjectionInverse[2].zw);
        vec3 p3 = p * 2.0 - 1.0;
        vec4 fragposition = iProjDiag * p3.xyzz + gbufferProjectionInverse[3];
        return fragposition.xyz / fragposition.w;
    }

    vec3 VxSrgbToLinear(vec3 c) {
        return c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878);
    }

    bool GetVoxelLight(const in ivec3 coord, out vec3 lightColor, out float lightRange) {
        lightColor = vec3(0.0);
        lightRange = 0.0;

        if (clamp(coord, ivec3(0), ivec3(VoxelSize3) - 1) != coord) return false;

        uint blockId = imageLoad(imgVoxelMask, coord).r;
        if (blockId == 0u) return false;

        blockId = blockId % 2000u;

        uvec2 blockData = texelFetch(texBlockData, int(blockId), 0).rg;
        vec4 lightColorRange = unpackUnorm4x8(blockData.r);

        lightRange = lightColorRange.a * 255.0;
        if (lightRange < 0.5) return false;

        lightColor = VxSrgbToLinear(lightColorRange.rgb);
        return true;
    }

    float VxDistanceFalloff(const in float relDist) {
        float x = clamp(relDist, 0.0, 1.0);
        return sqrt(1.0 - x) / (x * x + 0.01) * 0.022;
    }

    const int VX_PASS = 0;
    const int VX_OPAQUE = 1;
    const int VX_TRANSMIT = 2;

    int VxVoxelClass(const in ivec3 coord) {
        if (clamp(coord, ivec3(0), ivec3(VoxelSize3) - 1) != coord) return VX_PASS;

        uint blockId = imageLoad(imgVoxelMask, coord).r;
        if (blockId == 0u) return VX_PASS;

        #ifdef VXRT_TRANSPARENT_BLOCKS
            uvec2 blockData = texelFetch(texBlockData, int(blockId % 2000u), 0).rg;

            if (unpackUnorm4x8(blockData.r).a * 255.0 >= 0.5) return VX_PASS;

            vec3 tintColor = unpackUnorm4x8(blockData.g).rgb;
            if (any(greaterThan(tintColor, vec3(0.0)))) return VX_TRANSMIT;
        #endif

        return VX_OPAQUE;
    }

    uint VxShapedBlok(const in ivec3 coord) {
        if (clamp(coord, ivec3(0), ivec3(VoxelSize3) - 1) != coord) return 0u;

        uint blockId = imageLoad(imgVoxelMask, coord).r;

        return ((blockId >= 401u && blockId <= 439u) || (blockId >= 22u && blockId <= 37u)) ? blockId : 0u;
    }

    const int blokEmpty = 0;
    const int blokSolid = 1;
    const int blokBits = 2;
    const int blokShape = 3;

    int VxBlokMode(const in ivec3 coord, out uint shapeId) {
        shapeId = 0u;
        int cls = VxVoxelClass(coord);

        #ifdef IS_VXRT_FINE
            if (cls == VX_PASS) {
                if ((VxFineFlags(coord) & flagHasBits) == 0u) return blokEmpty;

                return imageLoad(imgVoxelMask, coord).r == 0u ? blokBits : blokEmpty;
            }

            if (VxBlokInFine(coord)) {
                if (cls == VX_TRANSMIT) return blokBits;

                #ifdef VXRT_FINE_SOLID_REFINE
                    if ((VxFineFlags(coord) & flagNotFull) != 0u) return blokBits;
                #endif
            }

            shapeId = VxShapedBlok(coord);
            if (shapeId != 0u) return blokShape;
        #endif

        return cls == VX_OPAQUE ? blokSolid : blokEmpty;
    }

    bool VxIsSolid(const in ivec3 coord) {
        uint shapeId;
        return VxBlokMode(coord, shapeId) == blokSolid;
    }

    bool VxBoxHit(const in vec3 relStart, const in vec3 invDir, const in vec3 lo, const in vec3 hi, const in float maxT) {
        vec3 tLo = (lo - relStart) * invDir;
        vec3 tHi = (hi - relStart) * invDir;
        vec3 tSmal = min(tLo, tHi);
        vec3 tBig = max(tLo, tHi);

        float tIn = max(max(tSmal.x, tSmal.y), tSmal.z);
        float tOut = min(min(tBig.x, tBig.y), tBig.z);

        return tIn < tOut && tIn > 1.0e-4 && tIn < maxT;
    }

    bool VxShapeHit(const in uint blockId, const in vec3 relStart, const in vec3 invDir, const in float maxT) {
        const float thik = 0.1875;

        vec3 lo = vec3(0.0);
        vec3 hi = vec3(1.0);

        if (blockId <= 37u) {
            const int armBits[16] = int[16](0, 1, 2, 4, 8, 5, 10, 3, 9, 6, 12, 11, 7, 14, 13, 15);
            int arms = armBits[int(blockId) - 22];

            if (VxBoxHit(relStart, invDir, vec3(0.375, 0.0, 0.375), vec3(0.625, 1.0, 0.625), maxT)) return true;

            for (int r = 0; r < 2; r++) {
                float railLo = r == 0 ? 0.375 : 0.75;
                float railHi = railLo + 0.1875;

                if ((arms & 5) != 0) {
                    lo = vec3(0.4375, railLo, (arms & 1) != 0 ? 0.0 : 0.5);
                    hi = vec3(0.5625, railHi, (arms & 4) != 0 ? 1.0 : 0.5);
                    if (VxBoxHit(relStart, invDir, lo, hi, maxT)) return true;
                }

                if ((arms & 10) != 0) {
                    lo = vec3((arms & 8) != 0 ? 0.0 : 0.5, railLo, 0.4375);
                    hi = vec3((arms & 2) != 0 ? 1.0 : 0.5, railHi, 0.5625);
                    if (VxBoxHit(relStart, invDir, lo, hi, maxT)) return true;
                }
            }

            return false;
        }

        if (blockId >= 416u) {
            int stairId = int(blockId) - 416;
            bool upsideDwn = stairId >= 12;
            int stairShpe = stairId % 12;
            int side = stairShpe % 4;

            lo.y = upsideDwn ? 0.5 : 0.0;
            hi.y = lo.y + 0.5;
            if (VxBoxHit(relStart, invDir, lo, hi, maxT)) return true;

            vec3 stepLo = vec3(0.0, 0.5 - lo.y, 0.0);
            vec3 stepHi = vec3(1.0, 1.0 - lo.y, 1.0);

            if (stairShpe < 4) {
                if (side == 0) stepHi.z = 0.5;
                else if (side == 1) stepLo.x = 0.5;
                else if (side == 2) stepLo.z = 0.5;
                else stepHi.x = 0.5;

                return VxBoxHit(relStart, invDir, stepLo, stepHi, maxT);
            }

            bool goesSouth = stairShpe < 8 ? side < 2 : side >= 2;
            bool goesEast = stairShpe < 8 ? (side == 0 || side == 3) : (side == 1 || side == 2);

            vec3 zLo = stepLo;
            vec3 zHi = stepHi;
            vec3 xLo = stepLo;
            vec3 xHi = stepHi;

            if (goesSouth) zLo.z = 0.5;
            else zHi.z = 0.5;

            if (goesEast) xLo.x = 0.5;
            else xHi.x = 0.5;

            if (stairShpe >= 8) return VxBoxHit(relStart, invDir, max(zLo, xLo), min(zHi, xHi), maxT);

            return VxBoxHit(relStart, invDir, zLo, zHi, maxT) || VxBoxHit(relStart, invDir, xLo, xHi, maxT);
        }

        if (blockId == 402u || blockId == 412u) lo.z = 1.0 - thik;
        else if (blockId == 403u || blockId == 413u) hi.x = thik;
        else if (blockId == 404u || blockId == 414u) hi.z = thik;
        else if (blockId == 405u || blockId == 415u) lo.x = 1.0 - thik;
        else if (blockId == 410u) hi.y = thik;
        else if (blockId == 411u) lo.y = 1.0 - thik;
        else if (blockId == 407u) lo.y = 0.5;
        else if (blockId == 408u) hi.y = 0.5;
        else if (blockId == 409u) hi.y = 0.25;
        else hi.y = 0.0625;

        return VxBoxHit(relStart, invDir, lo, hi, maxT);
    }

    bool VxDdaOccluded(const in vec3 start, const in vec3 target, const in ivec3 lightVoxel, const in bool flatFace) {
        vec3 delta = target - start;
        float dirLen = length(delta);
        if (dirLen < 1.0e-4) return false;

        vec3 dir = delta / dirLen;

        vec3 safeDir = dir + vec3(equal(dir, vec3(0.0))) * 1.0e-6;
        vec3 invDir = 1.0 / safeDir;
        vec3 stepDir = sign(safeDir);

        ivec3 voxel = ivec3(floor(start));
        vec3 tMax = (vec3(voxel) + max(stepDir, 0.0) - start) * invDir;
        vec3 tDelta = abs(invDir);

        uint shapeId;

        if (voxel != lightVoxel) {
            int ownMode = VxBlokMode(voxel, shapeId);

            #ifdef IS_VXRT_FINE
                if (ownMode == blokShape && VxShapeHit(shapeId, start - vec3(voxel), invDir, dirLen)) return true;

                if (ownMode == blokBits && flatFace) {
                    float ownExit = min(min(tMax.x, tMax.y), tMax.z);
                    bvec3 outAxis = lessThanEqual(tMax, min(tMax.yzx, tMax.zxy));

                    if (ownExit < dirLen && (VxFineFlags(voxel) & VxSideFlags(outAxis, stepDir, true)) != 0u) return true;
                    if (VxFineSegmnt(start, dir, max(min(ownExit, dirLen) - 1.0e-4, 0.0))) return true;
                }
            #endif
        }

        for (int k = 0; k < VXRT_RT_STEPS; k++) {

            bvec3 axis = lessThanEqual(tMax, min(tMax.yzx, tMax.zxy));

            float tEnter = min(min(tMax.x, tMax.y), tMax.z);

            voxel += ivec3(axis) * ivec3(stepDir);
            tMax += vec3(axis) * tDelta;

            if (voxel == lightVoxel) return false;

            if (tEnter > dirLen) return false;

            int mode = VxBlokMode(voxel, shapeId);
            if (mode == blokEmpty) continue;

            #ifdef IS_VXRT_FINE
                if (mode == blokShape) {
                    if (VxShapeHit(shapeId, start - vec3(voxel), invDir, dirLen)) return true;
                    continue;
                }

                if (mode == blokBits) {
                    float tExit = min(min(tMax.x, tMax.y), tMax.z);
                    bvec3 outAxis = lessThanEqual(tMax, min(tMax.yzx, tMax.zxy));
                    uint sideBits = VxSideFlags(axis, stepDir, false);
                    if (tExit < dirLen) sideBits |= VxSideFlags(outAxis, stepDir, true);

                    if ((VxFineFlags(voxel) & sideBits) != 0u) return true;
                    if (VxFineSegmnt(start + (tEnter + 1.0e-4) * dir, dir, max(min(tExit, dirLen) - tEnter - 2.0e-4, 0.0))) return true;
                    continue;
                }
            #endif

            return true;
        }

        return false;
    }

    bool VxDdaFirstHit(const in vec3 start, const in vec3 dir, const in float maxDist, out ivec3 hitVoxel) {
        vec3 safeDir = dir + vec3(equal(dir, vec3(0.0))) * 1.0e-6;
        vec3 invDir = 1.0 / safeDir;
        vec3 stepDir = sign(safeDir);

        ivec3 voxel = ivec3(floor(start));
        vec3 tMax = (vec3(voxel) + max(stepDir, 0.0) - start) * invDir;
        vec3 tDelta = abs(invDir);

        hitVoxel = voxel;

        for (int k = 0; k < VXRT_DISCOVERY_STEPS; k++) {
            bvec3 axis = lessThanEqual(tMax, min(tMax.yzx, tMax.zxy));

            voxel += ivec3(axis) * ivec3(stepDir);
            tMax += vec3(axis) * tDelta;

            if (min(min(tMax.x, tMax.y), tMax.z) > maxDist) return false;
            if (clamp(voxel, ivec3(0), ivec3(VoxelSize3) - 1) != voxel) return false;

            uint blockId = imageLoad(imgVoxelMask, voxel).r;

            if (blockId != 0u) {
                uvec2 blockData = texelFetch(texBlockData, int(blockId % 2000u), 0).rg;

                bool emissive = unpackUnorm4x8(blockData.r).a * 255.0 >= 0.5;
                bool transmits = any(greaterThan(unpackUnorm4x8(blockData.g).rgb, vec3(0.0)));

                if (emissive || !transmits) {
                    hitVoxel = voxel;
                    return true;
                }
            }
        }

        return false;
    }

    vec3 VxRandomHemisphere(const in vec2 seed, const in vec3 normal, const in int frame) {
        vec2 s = seed + float(frame % 1024) * 0.6180339887;

        float azimuth = fract(sin(dot(s, vec2(12.9898, 78.233))) * 43758.5453) * 6.28318530718;
        float z = fract(sin(dot(s, vec2(39.3468, 11.1350))) * 24634.6345) * 2.0 - 1.0;
        float r = sqrt(max(0.0, 1.0 - z * z));

        vec3 dir = vec3(r * cos(azimuth), r * sin(azimuth), z);

        return dot(dir, normal) < 0.0 ? -dir : dir;
    }

    bool VxReachesTile(const in ivec3 coord, const in float lightRange) {
        if (cumulatedPos.w == 0) return false;

        vec3 lightPos = vec3(coord) + 0.5;
        vec3 closstPos = clamp(lightPos, vec3(tileMinPos) * 0.01, vec3(tileMaxPos) * 0.01);

        return length(lightPos - closstPos) < lightRange + 0.05;
    }

    bool VxClaimLight(const in ivec3 coord) {
        uint lightKey = (uint(coord.x) | (uint(coord.y) << 10) | (uint(coord.z) << 20)) + 1u;
        uint slot = (lightKey * 2654435769u) >> 22;

        for (int p = 0; p < lightSlotTotl; p++) {
            uint oldKey = atomicCompSwap(lightSlots[slot], 0u, lightKey);

            if (oldKey == 0u) return true;
            if (oldKey == lightKey) return false;

            slot = (slot + 1u) % uint(lightSlotTotl);
        }

        return false;
    }

    void TryRegisterLight(in ivec3 coord, const in vec3 referencePos, const in vec3 referenceNormal, const in float weightFloor, const in bool allowSnap) {
        vec3 thisColor;
        float thisRange;

        if (!GetVoxelLight(coord, thisColor, thisRange)) {
            if (!allowSnap) return;

            bool snapped = false;

            for (int k = 0; k < 6; k++) {
                ivec3 neighbour = coord + (k / 3 * 2 - 1) * ivec3(equal(ivec3(k % 3), ivec3(0, 1, 2)));

                if (GetVoxelLight(neighbour, thisColor, thisRange)) {
                    coord = neighbour;
                    snapped = true;
                    break;
                }
            }

            if (!snapped) return;
        }

        if (!VxReachesTile(coord, thisRange)) return;
        if (!VxClaimLight(coord)) return;

        int lightIndex = atomicAdd(lightCount, 1);

        if (lightIndex < VXRT_MAX_LIGHTS) {
            vec3 lightPos = vec3(coord) + 0.5;

            vec3 toRef = lightPos - referencePos;
            float refDist = length(toRef);

            float ndotl = dot(toRef / max(refDist, 1.0e-4), referenceNormal);
            float emission = thisRange * (1.0 / 15.0);

            lightCoords[lightIndex] = ivec4(coord, 0);
            lightPositions[lightIndex] = lightPos;
            lightColors[lightIndex] = thisColor;
            lightRanges[lightIndex] = thisRange;

            lightWeights[lightIndex] = max(weightFloor,
                length(thisColor) * ndotl * VxDistanceFalloff(refDist / max(thisRange, 1.0)) * emission);
        } else {

            atomicMin(lightCount, VXRT_MAX_LIGHTS);
        }
    }

    float VxDither(vec3 vxPos) {
        vec3 worldPos = vxPos + mod(floor(cameraPosition), 4096.0);
        vec3 cell = floor(worldPos * 8.0);

        return fract(sin(dot(cell, vec3(12.9898, 78.233, 37.719))) * 43758.5453);
    }

    uint VxMurmur(uint seed) {
        seed = (seed ^ (seed >> 16)) * 0x85ebca6bu;
        seed = (seed ^ (seed >> 13)) * 0xc2b2ae35u;
        return seed ^ (seed >> 16);
    }

    float VxStochasticDither(const in ivec2 coord, const in int frame) {
        uint seed = uint(frame * 382) + uint(coord.x) * 419u + uint(coord.y) * 353u;

        return float(VxMurmur(seed + 0x9e3779b9u)) * (1.0 / 4294967295.0);
    }
#endif

void main() {
    #ifdef IS_VXRT_BLOCKLIGHT
        ivec2 writeTexelCoord = ivec2(gl_GlobalInvocationID.xy);
        vec2 view = vec2(viewWidth, viewHeight);

        ivec2 readTexelCoord = writeTexelCoord * VXRT_RESOLUTION;

        int index = int(gl_LocalInvocationIndex);

        if (index == 0) {
            lightCount = 0;
            cumulatedPos = ivec4(0);
            cumulatedNormal = ivec4(0);
            tileMinPos = ivec3(1000000);
            tileMaxPos = ivec3(-1000000);
        }

        for (int h = index; h < lightSlotTotl; h += VXRT_TILE_THREADS) lightSlots[h] = 0u;

        barrier();
        memoryBarrierShared();

        ivec3 vxPosFrameOffset = -ivec3(floor(cameraPosition) - floor(previousCameraPosition));

        bool validData = all(lessThan(readTexelCoord, ivec2(view)));

        float depth = 1.0;
        vec3 vxPos = vec3(0.0);
        vec3 normal = vec3(0.0);
        vec3 playerPos = vec3(0.0);
        float viewDist = 0.0;

        if (validData) {
            depth = texelFetch(depthtex1, readTexelCoord, 0).x;
            validData = depth < 1.0;
        }

        if (validData) {
            vec2 texcoord = (vec2(readTexelCoord) + 0.5) / view;

            vec2 screenCord = texcoord / RENDER_SCALE;

            #ifdef TAA
                screenCord -= offsets[frameCounter % offsets.length()] * 0.5 / view;
            #endif

            vec3 viewPos = VxToScreenSpace(vec3(screenCord, depth));

            playerPos = mat3(gbufferModelViewInverse) * viewPos;
            viewDist = length(viewPos);

            vec4 specularData = texelFetch(colortex8, readTexelCoord, 0);
            vec4 unpacked0 = vec4(VxDecodeVec2(specularData.x), VxDecodeVec2(specularData.y));
            vec4 unpacked1 = vec4(VxDecodeVec2(specularData.z), VxDecodeVec2(specularData.w));
            vec3 rawNormal = vec3(unpacked0.yw, unpacked1.y) * 2.0 - 1.0;

            if (length(rawNormal) > 0.1) {
                normal = normalize(rawNormal);
                vxPos = GetVxPos(playerPos + gbufferModelViewInverse[3].xyz);
            } else {
                validData = false;
            }
        }

        if (validData) {
            if (VxInRange(vxPos)) {
                ivec4 discretized = ivec4(round(100.0 * vxPos), 1);
                ivec4 discretizedNormal = ivec4(round(100.0 * normal), 1);

                for (int i = 0; i < 4; i++) {
                    atomicAdd(cumulatedPos[i], discretized[i]);
                    atomicAdd(cumulatedNormal[i], discretizedNormal[i]);
                }

                for (int i = 0; i < 3; i++) {
                    atomicMin(tileMinPos[i], discretized[i]);
                    atomicMax(tileMaxPos[i], discretized[i]);
                }
            } else {
                validData = false;
            }
        }

        barrier();
        memoryBarrierShared();

        vec3 meanVxPos = cumulatedPos.w > 0
            ? vec3(cumulatedPos.xyz) / (100.0 * float(cumulatedPos.w))
            : vec3(VoxelSize3 / 2u);

        vec3 meanNormal = cumulatedNormal.w > 0
            ? vec3(cumulatedNormal.xyz) / (100.0 * float(cumulatedNormal.w))
            : vec3(0.0);

        if (validData) {
            ivec3 ownCoord = ivec3(floor(vxPos));

            for (int n = 0; n < 27; n++) {
                TryRegisterLight(ownCoord + ivec3(n % 3, (n / 3) % 3, n / 9) - 1, vxPos, normal, 0.0, false);
            }
        }

        if (validData) {
            vec3 rayOrigin = vxPos + 0.3 * normal;

            for (int r = 0; r < VXRT_DISCOVERY_RAYS; r++) {
                vec3 rayDir = VxRandomHemisphere(vec2(writeTexelCoord), normal, frameCounter * VXRT_DISCOVERY_RAYS + r);

                ivec3 hitVoxel;

                if (VxDdaFirstHit(rayOrigin, rayDir, VXRT_DISCOVERY_RANGE, hitVoxel)) {
                    TryRegisterLight(hitVoxel, vxPos, normal, 0.0, true);
                }
            }
        }

        {
            const int scanTotal = VXRT_SCAN_SIZE * VXRT_SCAN_SIZE * VXRT_SCAN_SIZE;

            for (int n = index; n < scanTotal; n += VXRT_TILE_THREADS) {
                ivec3 offset = ivec3(
                    n % VXRT_SCAN_SIZE,
                    (n / VXRT_SCAN_SIZE) % VXRT_SCAN_SIZE,
                    n / (VXRT_SCAN_SIZE * VXRT_SCAN_SIZE)
                ) - VXRT_SCAN_SIZE / 2;

                TryRegisterLight(ivec3(VoxelSize3 / 2u) + offset, meanVxPos, meanNormal, 0.0, true);
            }
        }

        ivec4 prevLight = imageLoad(imgVxLightSrc, writeTexelCoord);
        if (prevLight.w > 0) {
            TryRegisterLight(prevLight.xyz + vxPosFrameOffset, meanVxPos, meanNormal, 1.0e-4 * float(prevLight.w), true);
        }

        {
            ivec2 tileOffset = (1 + index % 8 / 4 * 3) * (index % 4 / 2 * 2 - 1) * ivec2(index % 2, (index + 1) % 2);
            int otherSlot = index / 8;

            ivec2 readCoord = (ivec2(gl_WorkGroupID.xy) + tileOffset) * ivec2(gl_WorkGroupSize.xy)
                            + ivec2(otherSlot % int(gl_WorkGroupSize.x), otherSlot / int(gl_WorkGroupSize.x));

            if (all(greaterThanEqual(readCoord, ivec2(0))) && all(lessThan(readCoord, ivec2(int(VXRT_LIGHT_TEX_SIZE))))) {
                ivec4 nearLight = imageLoad(imgVxLightSrc, readCoord);

                if (nearLight.w > 0) {
                    TryRegisterLight(nearLight.xyz + vxPosFrameOffset, meanVxPos, meanNormal,
                                     1.0e-4 / float(otherSlot * 2 + 1) * float(nearLight.w), true);
                }
            }
        }

        barrier();
        memoryBarrierShared();

        int lightTotal = min(lightCount, VXRT_MAX_LIGHTS);

        if (index < lightTotal) {
            float myWeight = lightWeights[index];

            int rank = 0;

            for (int j = 0; j < lightTotal; j++) {
                if (lightWeights[j] > myWeight || (lightWeights[j] == myWeight && j < index)) rank++;
            }

            sortedIndex[rank] = index;
        }

        barrier();
        memoryBarrierShared();

        ivec4 myCoord = ivec4(0);
        vec3 myPos = vec3(0.0);
        vec3 myColor = vec3(0.0);
        float myRange = 0.0;

        if (index < lightTotal) {
            int src = sortedIndex[index];

            myCoord = lightCoords[src];
            myPos = lightPositions[src];
            myColor = lightColors[src];
            myRange = lightRanges[src];
        }

        barrier();

        if (index < lightTotal) {

            lightCoords[index] = ivec4(myCoord.xyz, 0);
            lightPositions[index] = myPos;
            lightColors[index] = myColor;
            lightRanges[index] = myRange;
        }

        barrier();
        memoryBarrierShared();

        vec3 result = vec3(0.0);

        float debugVisibility = 0.0;

        if (validData) {
            #ifdef VXRT_STOCHASTIC_DITHER
                float dither = VxStochasticDither(writeTexelCoord, frameCounter);
            #else
                float dither = VxDither(vxPos);
            #endif

            vec3 traceNormal = normal;
            float ppSq = dot(playerPos, playerPos);

            if (ppSq > 1.0e-6) {
                traceNormal = normalize(normal - max(0.0, dot(normal, playerPos)) / ppSq * playerPos);
            }

            float bias = 0.05;
            vec3 biasedVxPos = vxPos + bias * traceNormal;

            for (int b = 0; b < 4 && VxIsSolid(ivec3(floor(biasedVxPos))); b++) {
                bias += 0.25;
                biasedVxPos = vxPos + bias * traceNormal;
            }

            float exactBais = bias;

            #ifdef IS_VXRT_FINE
                if (VxBlokInFine(ivec3(floor(vxPos)))) exactBais = 0.05;
            #endif

            const float dfValMargin = 0.01;

            for (int k = 0; k < 4; k++) {
                biasedVxPos = vxPos + bias * traceNormal;

                vec3 dfGrad = VxSdfGradient(biasedVxPos);
                if (dfGrad != vec3(0.0)) dfGrad = normalize(dfGrad);

                vec3 dfGradPerp = dfGrad - dot(traceNormal, dfGrad) * traceNormal;
                float perpLen = length(dfGradPerp);

                float dfVal = GetVxSdf(biasedVxPos);

                if (perpLen > 0.1) {
                    dfVal = min(dfVal, GetVxSdf(biasedVxPos - dfGradPerp / (2.0 * perpLen)));
                }

                if (dfVal > dfValMargin) break;

                bias += max(0.01, dfValMargin - dfVal);
            }

            #ifdef IS_VXRT_FINE
            {
                vec3 absNorml = abs(traceNormal);
                int mainAxs = absNorml.x > absNorml.y
                    ? (absNorml.x > absNorml.z ? 0 : 2)
                    : (absNorml.y > absNorml.z ? 1 : 2);

                if (VxBlokInFine(ivec3(floor(vxPos)))) {
                    if (absNorml[mainAxs] > 0.99) {
                        for (int n = 0; n < 2; n++) {
                            float insideDist = n == 0 ? 0.006 : 0.014;
                            float miniPos = fract(VxCoarseToFine(vxPos - insideDist * traceNormal)[mainAxs] * 4.0);
                            float miniLeft = traceNormal[mainAxs] > 0.0 ? 1.0 - miniPos : miniPos;
                            float clearBais = miniLeft / (miniScale * absNorml[mainAxs]) + 0.002;

                            bias = max(bias, clearBais);
                            exactBais = max(exactBais, clearBais);
                        }
                    } else {
                        exactBais = max(exactBais, (absNorml.x + absNorml.y + absNorml.z) / miniScale + 0.005);
                    }

                    vec3 startTry = vxPos + exactBais * traceNormal;
                    bool sameBlok = ivec3(floor(startTry)) == ivec3(floor(vxPos - 0.01 * traceNormal));

                    if (sameBlok && VxMiniFilled(startTry)) exactBais += 1.0 / miniScale;
                }
            }
            #endif

            biasedVxPos = vxPos + min(1.1, bias) * traceNormal;
            vec3 exactStart = vxPos + min(1.1, exactBais) * traceNormal;

            bool flatFace = max(max(abs(normal.x), abs(normal.y)), abs(normal.z)) > 0.8;

            int pickdLights[VXRT_MAX_TRACES];
            float pickdPower[VXRT_MAX_TRACES];
            int pickdTotal = 0;

            for (int i = 0; i < lightTotal; i++) {
                vec3 toLight = lightPositions[i] - vxPos;
                float lightDist = length(toLight);

                if (lightDist > lightRanges[i]) continue;

                float ndotl = dot(toLight / max(lightDist, 1.0e-4), traceNormal);
                if (ndotl <= 0.0) continue;

                float falloff = VxDistanceFalloff(lightDist / max(lightRanges[i], 1.0));
                float lightPower = length(lightColors[i]) * ndotl * falloff * lightRanges[i] * (1.0 / 15.0);

                if (lightPower < 0.002) continue;
                if (pickdTotal == VXRT_MAX_TRACES && lightPower <= pickdPower[VXRT_MAX_TRACES - 1]) continue;

                int spot = min(pickdTotal, VXRT_MAX_TRACES - 1);

                while (spot > 0 && pickdPower[spot - 1] < lightPower) {
                    pickdPower[spot] = pickdPower[spot - 1];
                    pickdLights[spot] = pickdLights[spot - 1];
                    spot--;
                }

                pickdPower[spot] = lightPower;
                pickdLights[spot] = i;
                pickdTotal = min(pickdTotal + 1, VXRT_MAX_TRACES);
            }

            for (int pick = 0; pick < pickdTotal; pick++) {
                int i = pickdLights[pick];
                vec3 lightPos = lightPositions[i];

                vec3 toLight = lightPos - vxPos;
                float lightDist = length(toLight);

                vec3 lightDir = toLight / max(lightDist, 1.0e-4);

                float ndotl = dot(lightDir, traceNormal);

                float falloff = VxDistanceFalloff(lightDist / max(lightRanges[i], 1.0));

                float emission = lightRanges[i] * (1.0 / 15.0);

                vec3 dirToLight = lightPos - biasedVxPos;
                float traceLen = length(dirToLight);
                vec3 lightDirN = dirToLight / max(traceLen, 1.0e-4);

                float lightHalfExtent = 0.5 / max(max(abs(lightDirN.x), abs(lightDirN.y)), abs(lightDirN.z));

                float lightSize = clamp(VXRT_LIGHT_SIZE * 0.01, 0.01, max(GetVxSdf(lightPos), 0.01));

                float coneAngle = lightSize / max(traceLen, 0.5);

                #if VXRT_DEBUG_MODE == 1
                    float visibility = 1.0;
                #else
                    float visibility = VxConeTraceVisibility(biasedVxPos, lightPos, coneAngle, dither, lightHalfExtent);

                    #ifdef VXRT_EXACT_SHADOWS

                        if (visibility > 0.01 && VxDdaOccluded(exactStart, lightPos, ivec3(floor(lightPos)), flatFace)) {
                            visibility = 0.0;
                        }
                    #endif

                    #if VXRT_DEBUG_MODE == 2
                        visibility = step(0.01, visibility);
                    #endif
                #endif

                if (visibility > 0.01) {
                    debugVisibility = max(debugVisibility, visibility);

                    vec3 contribution = lightColors[i] * (ndotl * visibility * falloff * emission);
                    result += contribution;

                    atomicMax(lightCoords[i].w, int(min(10000.5 * dot(contribution, vec3(1.0)), 32000.0)));
                }
            }

            result *= VXRT_BLOCKLIGHT_BRIGHTNESS * 0.01;

            float lResult = length(result);
            if (lResult > 0.01) result *= log(lResult + 1.0) / lResult;

            #if VXRT_DEBUG_MODE == 3

                result = vec3(debugVisibility);
            #endif
        }

        barrier();
        memoryBarrierShared();

        imageStore(imgVxLight, writeTexelCoord, vec4(result, validData ? viewDist : 0.0));

        if ((frameCounter % 2) == 0)
            imageStore(imgVxNormal1, writeTexelCoord, vec4(normal, validData ? 1.0 : 0.0));
        else
            imageStore(imgVxNormal2, writeTexelCoord, vec4(normal, validData ? 1.0 : 0.0));

        ivec4 lightSrcToStore = (index < lightTotal && lightCoords[index].w > 0)
            ? lightCoords[index]
            : ivec4(0);

        imageStore(imgVxLightSrc, writeTexelCoord, lightSrcToStore);
    #endif
}
