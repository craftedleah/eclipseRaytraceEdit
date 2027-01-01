#version 430 compatibility

#include "/lib/settings.glsl"

in DATA {
	vec2 texcoord;
	vec3 color;
	vec3 playerpos;
	float boltFlag;
};

uniform sampler2D gtexture;
uniform sampler2D noisetex;

uniform int renderStage;

float blueNoise(){
  return fract(texelFetch(noisetex, ivec2(gl_FragCoord.xy)%512, 0).a + 1.0/1.6180339887 );
}

void main() {

	vec4 shadowColor = vec4(texture(gtexture,texcoord.xy).rgb * color.rgb,  textureLod(gtexture, texcoord.xy, 0).a);

	gl_FragData[0] = shadowColor;


  	#ifdef Stochastic_Transparent_Shadows
		if(gl_FragData[0].a < blueNoise() && (renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT || renderStage == MC_RENDER_STAGE_ENTITIES || renderStage == MC_RENDER_STAGE_BLOCK_ENTITIES)) { discard; return;}
  	#endif
}
