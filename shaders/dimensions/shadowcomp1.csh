#define RENDER_SHADOWCOMP

layout (local_size_x = 8, local_size_y = 8, local_size_z = 8) in;

#if   LPV_SIZE == 8
    const ivec3 workGroups = ivec3(32, 32, 32);
#elif LPV_SIZE == 7
    const ivec3 workGroups = ivec3(16, 16, 16);
#elif LPV_SIZE == 6
    const ivec3 workGroups = ivec3(8, 8, 8);
#endif

#ifdef IS_VXRT_ENABLED

    shared float sdfSharedData[10*10*10];

    const ivec3 sdfFlatten = ivec3(1, 10, 100);

    uniform int frameCounter;
    uniform vec3 cameraPosition;
    uniform vec3 previousCameraPosition;

    #include "/lib/voxel_common.glsl"
    #include "/lib/vx_sdf.glsl"

    #ifdef IS_VXRT_FINE
        #include "/lib/vx_fine.glsl"
    #endif

    #ifdef VXRT_TRANSPARENT_BLOCKS
        #include "/lib/lpv_blocks.glsl"
    #endif

    layout(r16f) uniform image3D imgVxSdf1;
    layout(r16f) uniform image3D imgVxSdf2;

    int getSharedIndex(const in ivec3 pos) {
        return pos.x + pos.y * 10 + pos.z * 100;
    }

    bool IsVoxelOccupied(const in ivec3 voxelPos) {
        if (clamp(voxelPos, ivec3(0), ivec3(VoxelSize3) - 1) != voxelPos) return false;

        uint blockId = imageLoad(imgVoxelMask, voxelPos).r;
        if (blockId == 0u) return false;

        #if defined IS_VXRT_FINE && defined VXRT_FINE_SOLID_REFINE
            if ((VxFineFlags(voxelPos) & flagNotFull) != 0u) return false;
        #endif

        #ifdef VXRT_TRANSPARENT_BLOCKS

            uvec2 blockData = imageLoad(imgBlockData, int(blockId % 2000u)).rg;

            vec3 tintColor = unpackUnorm4x8(blockData.g).rgb;
            if (any(greaterThan(tintColor, vec3(0.0)))) return false;

            if (unpackUnorm4x8(blockData.r).a * 255.0 >= 0.5) return false;
        #endif

        return true;
    }

    float GetPrevSdf(const in ivec3 texCoord) {
        if (clamp(texCoord, ivec3(0), ivec3(VoxelSize3) - 1) != texCoord) return VXRT_SDF_MAX;

        float prev = (frameCounter % 2) == 0
            ? imageLoad(imgVxSdf2, texCoord).r
            : imageLoad(imgVxSdf1, texCoord).r;

        if (isnan(prev)) return VXRT_SDF_MAX;

        return clamp(prev, -1.0, VXRT_SDF_MAX);
    }

    void PopulateSharedIndex(const in ivec3 imgCoordOffset, const in ivec3 workGroupOffset, const in int i) {
        ivec3 pos = workGroupOffset + (i / sdfFlatten) % 10;

        sdfSharedData[i] = IsVoxelOccupied(pos)
            ? -VXRT_INV_SQRT3
            : min(GetPrevSdf(pos + imgCoordOffset), VXRT_SDF_MAX);
    }
#endif

void main() {
    #ifdef IS_VXRT_ENABLED
        uvec3 chunkPos = gl_WorkGroupID * gl_WorkGroupSize;
        if (any(greaterThanEqual(chunkPos, VoxelSize3))) return;

        int i = int(gl_LocalInvocationIndex) * 2;
        if (i < 1000) {
            ivec3 imgCoordOffset = ivec3(floor(cameraPosition) - floor(previousCameraPosition));
            ivec3 workGroupOffset = ivec3(gl_WorkGroupID * gl_WorkGroupSize) - 1;

            PopulateSharedIndex(imgCoordOffset, workGroupOffset, i);
            PopulateSharedIndex(imgCoordOffset, workGroupOffset, i + 1);
        }

        barrier();

        ivec3 imgCoord = ivec3(gl_GlobalInvocationID);
        if (any(greaterThanEqual(imgCoord, ivec3(VoxelSize3)))) return;

        ivec3 localCoord = ivec3(gl_LocalInvocationID);

        float dist = IsVoxelOccupied(imgCoord) ? -VXRT_INV_SQRT3 : VXRT_SDF_MAX;

        for (int k = 0; k < 27; k++) {
            ivec3 offset = ivec3(k % 3, (k / 3) % 3, (k / 9) % 3) - 1;
            ivec3 sharedCoord = localCoord + offset + 1;

            float stepCost = max(length(vec3(offset)), 1.0);

            dist = min(dist, sdfSharedData[getSharedIndex(sharedCoord)] + stepCost);
        }

        dist = min(dist, VXRT_SDF_MAX);

        if ((frameCounter % 2) == 0)
            imageStore(imgVxSdf1, imgCoord, vec4(dist));
        else
            imageStore(imgVxSdf2, imgCoord, vec4(dist));
    #endif
}
