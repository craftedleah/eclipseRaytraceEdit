layout(triangles) in;
layout(triangle_strip, max_vertices = 3) out;

#ifndef vxNoRastr
	in DATA {
		vec2 texcoord;
		vec3 color;
		vec3 playerpos;
		float boltFlag;
	} dataIn[];

	out DATA {
		vec2 texcoord;
		vec3 color;
		vec3 playerpos;
		float boltFlag;
	} dataOut;
#endif

#ifdef IS_VXRT_FINE
	#define vxFillStag

	uniform vec3 cameraPosition;
	uniform sampler2D gtexture;

	#include "/lib/vx_fine.glsl"

	in vec3 vxTriPos[];
	in vec2 vxTriUv[];
	in vec3 vxTriNorml[];
	flat in vec3 vxTriMid[];
	flat in int vxTriKind[];
#endif

void main() {
	#ifdef IS_VXRT_FINE
		vec3 triPos[3] = vec3[3](vxTriPos[0], vxTriPos[1], vxTriPos[2]);
		vec2 triUv[3] = vec2[3](vxTriUv[0], vxTriUv[1], vxTriUv[2]);

		FillTriangl(triPos, triUv, vxTriNorml[0], vxTriMid[0], vxTriKind[0] | vxTriKind[1] | vxTriKind[2]);
	#endif

	#ifndef vxNoRastr
		for (int v = 0; v < 3; v++) {
			gl_Position = gl_in[v].gl_Position;
			dataOut.texcoord = dataIn[v].texcoord;
			dataOut.color = dataIn[v].color;
			dataOut.playerpos = dataIn[v].playerpos;
			dataOut.boltFlag = dataIn[v].boltFlag;
			EmitVertex();
		}

		EndPrimitive();
	#endif
}
