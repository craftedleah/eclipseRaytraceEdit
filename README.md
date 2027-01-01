# Raytraced Eclipse
by Leah

**I am aware Photonics exists, but I made this for versions that simply do not support Photonics**

(Chocapic13' Shaders edit)

ok so this is [Eclipse](https://github.com/Merlin1809/Eclipse-Shader) but the torches and lanterns and stuff are actually raytraced now. like they cast real shadows

and its the actual shape of the block too, so ladders, signs, fences, fence gates, trapdoors, stairs etc all get proper shadows insted of everything just being a big cube



## what it does
- raytraced shadows from torches, lanterns, lava, basicaly anything that glows
- colored light
- light goes through glass and water
- should work in the nether and end too, i mostly tested the overworld
- theres a whole raytracing menu with an on/off switch and a bunch of settings

its ONLY block lights btw. the sun and moon and sky and all that is just normal eclipse, it already looks really good so i left it alone

also yes the shadows are pure black, thats on purpose. its the absence of light. if you dont like it turn down **Raytraced Amount** in Raytracing > Look

## what you need
- [Iris](https://modrinth.com/mod/iris) and sodium. no optifine
- if your on minecraft 26.2 you also need [Iris Extension](https://modrinth.com/mod/iris-extension)
- a decent gpu, its raytracing lol
- no mac sorry, minecraft on mac doesnt have the stuff this needs

i made it on 26.2 with iris 1.11.2 and an rx 9070. my friend runs it on an rtx 3060 so nvidia works too. havent tried intel
**NO PROMISES IT WORKS ON ANY OTHER VERSION**

## how to install
1. on the right go to releases, download the latest zip (not the source code)
2. put the zip in your `shaderpacks` folder, you dont have to unzip it
3. video settings > shader packs > pick it
4. thats it

## if your fps is bad
go to shader settings > Raytracing and change **Quality Preset**

- **Fast** = most fps
- **Balanced** = in the middle
- **High** = looks better
- **Max** = most accurate, good luck
- **Custom** = uses your own settings. its on this one by default

if you wanna do it yourself **Ray Resolution** is the big one (its in Speed vs Quality). it has to be on Custom or the preset just overrides it

if its too bright turn down **Light Brightness**, i keep mine at 50

## stuff that might be weird
- real block shapes only go about 16 blocks out from you, past that its simpler shadows. you can change it with **Shape Distance** but 32 uses a LOT more vram
- i havent really tested modded blocks
- if the raytracing does nothing make sure **Colored Light Voxels (LPV)** is on, it needs it
- if your game crashes try turning off **Real Block Shapes** in Raytracing > Block Shapes. it happened to my friend once and then it just started working so idk

if somethings broken make an issue and put your gpu, your minecraft version and your `latest.log` in it. a screenshot helps too

## credits
i did NOT make the whole shader, i just added the raytracing. all of this is built on other peoples work

- [Eclipse](https://github.com/Merlin1809/Eclipse-Shader) by Merlin1809, the shader this is an edit of
- [Bliss](https://github.com/X0nk/Bliss-Shader) by Xonk, what eclipse is an edit of
- [Chocapic13's shaders](https://www.curseforge.com/minecraft/customization/chocapic13-shaders) by Chocapic13, what bliss is an edit of
- [Rethinking Voxels](https://github.com/gri573/rethinking-voxels) by gri573, the raytracing is based on how this one does it
- [Complementary](https://www.complementary.dev/) by EminGT, what rethinking voxels is an edit of
- Null, for the colored light voxels that the raytracing runs on top of

everyone else is in `CREDITS.txt`, go check them out

the licenses are in `LICENSE.md` (chocapic13) and `License.txt` (complementary / rethinking voxels)
