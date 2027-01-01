#define RENDER_DEFERRED

layout (local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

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
    #include "/lib/res_params.glsl"

    layout(rgba16f) uniform readonly image2D imgVxLight;
    layout(rgba16f) uniform image2D imgVxLight2;

    layout(rgba16f) uniform readonly image2D imgVxNormal1;
    layout(rgba16f) uniform readonly image2D imgVxNormal2;

    uniform int frameCounter;

    uniform vec3 cameraPosition;
    uniform vec3 previousCameraPosition;

    uniform mat4 gbufferModelViewInverse;
    uniform mat4 gbufferProjectionInverse;
    uniform mat4 gbufferPreviousModelView;
    uniform mat4 gbufferPreviousProjection;

    uniform sampler2D depthtex1;

    uniform float viewWidth;
    uniform float viewHeight;

    const int VXRT_RESOLUTION = rayRezolution;

    vec3 VxToScreenSpace(vec3 p) {
        vec4 iProjDiag = vec4(gbufferProjectionInverse[0].x, gbufferProjectionInverse[1].y, gbufferProjectionInverse[2].zw);
        vec3 p3 = p * 2.0 - 1.0;
        vec4 fragposition = iProjDiag * p3.xyzz + gbufferProjectionInverse[3];
        return fragposition.xyz / fragposition.w;
    }

    vec4 VxNormalThisFrame(const in ivec2 coord) {
        return (frameCounter % 2) == 0
            ? imageLoad(imgVxNormal1, coord)
            : imageLoad(imgVxNormal2, coord);
    }

    vec4 VxNormalPrevFrame(const in ivec2 coord) {
        return (frameCounter % 2) == 0
            ? imageLoad(imgVxNormal2, coord)
            : imageLoad(imgVxNormal1, coord);
    }
#endif

void main() {
    #ifdef IS_VXRT_BLOCKLIGHT
        ivec2 coord = ivec2(gl_GlobalInvocationID.xy);

        vec4 center = imageLoad(imgVxLight, coord);

        if (center.a <= 0.0) {
            imageStore(imgVxLight2, coord, center);
            return;
        }

        vec2 view = vec2(viewWidth, viewHeight);

        vec4 centerNormal = VxNormalThisFrame(coord);

        vec3 history = vec3(0.0);
        float totalWeight = 1.0;

        {
            ivec2 readTexelCoord = coord * VXRT_RESOLUTION;

            float depth = texelFetch(depthtex1, readTexelCoord, 0).x;
            vec2 texcoord = (vec2(readTexelCoord) + 0.5) / view;

            vec3 viewPos = VxToScreenSpace(vec3(texcoord / RENDER_SCALE, depth));
            vec3 playerPos = mat3(gbufferModelViewInverse) * viewPos + gbufferModelViewInverse[3].xyz;

            vec3 playerPosPrev = playerPos + (cameraPosition - previousCameraPosition);
            vec3 prevViewPos = mat3(gbufferPreviousModelView) * playerPosPrev + gbufferPreviousModelView[3].xyz;
            vec4 prevClip = gbufferPreviousProjection * vec4(prevViewPos, 1.0);

            bool historyValid = false;

            if (prevClip.w > 0.0) {
                vec2 prevUV = (prevClip.xy / prevClip.w) * 0.5 + 0.5;

                if (all(greaterThan(prevUV, vec2(0.0))) && all(lessThan(prevUV, vec2(1.0)))) {
                    ivec2 prevCoord = ivec2(floor((prevUV * view - 0.5) / float(VXRT_RESOLUTION) + 0.5));

                    vec4 prevNormal = VxNormalPrevFrame(prevCoord);

                    if (prevNormal.a > 0.0 && length(prevNormal.rgb - centerNormal.rgb) < 0.3) {
                        history = imageLoad(imgVxLight2, prevCoord).rgb;
                        historyValid = true;
                    }
                }
            }

            if (!historyValid) totalWeight = 1.0e-2;
        }

        vec3 sum = history * totalWeight;

        vec3 boundsMin = vec3(1.0e4);
        vec3 boundsMax = vec3(0.0);
        int validTaps = 0;

        for (int y = -VXRT_DENOISE_RADIUS; y <= VXRT_DENOISE_RADIUS; y++) {
            for (int x = -VXRT_DENOISE_RADIUS; x <= VXRT_DENOISE_RADIUS; x++) {
                ivec2 tapCoord = coord + ivec2(x, y);
                vec4 tap = imageLoad(imgVxLight, tapCoord);

                if (tap.a <= 0.0) continue;

                vec4 tapNormal = VxNormalThisFrame(tapCoord);

                float geom = abs(tap.a - center.a) / max(center.a, 1.0)
                           + length(tapNormal.rgb - centerNormal.rgb);

                float weight = max(1.0e-5, 1.0 - 5.0 * geom)
                             * exp(-0.35 * float(x * x + y * y));

                sum += tap.rgb * weight;
                totalWeight += weight;

                boundsMin = min(boundsMin, tap.rgb);
                boundsMax = max(boundsMax, tap.rgb);
                validTaps++;
            }
        }

        if (validTaps > 0) {
            sum = clamp(sum, totalWeight * boundsMin, totalWeight * boundsMax);
        }

        imageStore(imgVxLight2, coord, vec4(sum / max(totalWeight, 1.0e-4), center.a));
    #endif
}
