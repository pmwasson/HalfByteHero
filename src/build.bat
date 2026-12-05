cd ..\build

::---------------------------------------------------------------------------
:: Convert images
::---------------------------------------------------------------------------
:: --id is each level's unique id (picks its event handler: levelHandlerLo/Hi in game.asm)
python3 ..\scripts\imageConvert.py --level --id 0 ..\images\level0.png level0.png >  ..\build\level0.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 1 ..\images\level_warp.png level_warp.png >  ..\build\level_warp.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 2 ..\images\level_blue_1.png level_blue_1.png >  ..\build\level_blue_1.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 3 ..\images\level_purple_1.png level_purple_1.png >  ..\build\level_purple_1.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 4 ..\images\level_green_1.png level_green_1.png >  ..\build\level_green_1.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 5 ..\images\level_green_2.png level_green_2.png >  ..\build\level_green_2.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 6 ..\images\level_yellow_1.png level_yellow_1.png >  ..\build\level_yellow_1.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 7 ..\images\level_green_boss.png level_green_boss.png >  ..\build\level_green_boss.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 8 ..\images\level_blue_2.png level_blue_2.png >  ..\build\level_blue_2.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 9 ..\images\level_blue_3.png level_blue_3.png >  ..\build\level_blue_3.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 10 ..\images\level_blue_boss.png level_blue_boss.png >  ..\build\level_blue_boss.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 11 ..\images\level_purple_2.png level_purple_2.png >  ..\build\level_purple_2.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 12 ..\images\level_yellow_boss.png level_yellow_boss.png >  ..\build\level_yellow_boss.asm  || exit
python3 ..\scripts\imageConvert.py --level --id 13 ..\images\level_green_3.png level_green_3.png >  ..\build\level_green_3.asm  || exit

:: Title animation frames (copies of level0 with the hole opening): --rect X Y W H
:: grabs the part that changed from the frame before (Y and H even) for copyRect
python3 ..\scripts\imageConvert.py --rect 75 26 21 22 --label titleHole1 ..\images\level0_hole1.png >  ..\build\titleHole1.asm  || exit
python3 ..\scripts\imageConvert.py --rect 73 20 26 28 --label titleHole2 ..\images\level0_hole2.png >  ..\build\titleHole2.asm  || exit
python3 ..\scripts\imageConvert.py --rect 73 20 26 28 --label titleHole3 ..\images\level0_hole3.png >  ..\build\titleHole3.asm  || exit

:: Yellow boss boulder: 8 frames of 8x8 side by side (drawn as a sprite)
python3 ..\scripts\imageConvert.py --rect 0 0 64 8 --label yellowBoulder ..\images\yellow_boss_sprite.png >  ..\build\yellowBoulder.asm  || exit

::---------------------------------------------------------------------------
:: Compile code
::   Assemble twice: 1 to generate listing, 2 to generate object
::---------------------------------------------------------------------------

:: Levels: raw data (levels.bin), packed (RLE) into levelsPacked.asm for game.asm
cl65 -I ..\src --asm-include-dir ..\build -t apple2 ..\src\levels.asm -o levels.bin -C ..\src\levels.cfg || exit
python3 ..\scripts\packLevels.py levels.bin >  ..\build\levelsPacked.asm  || exit

:: Half Byte Hero
ca65 -I ..\src -I ..\build -t apple2 ..\src\game.asm -l game.dis -o ..\build\game.o || exit
cl65 -I ..\src --asm-include-dir ..\build -t apple2 -u __EXEHDR__ ..\src\game.asm apple2.lib  -o hbh.apple2 -C ..\src\start2000.cfg || exit

::---------------------------------------------------------------------------
:: Build disk
::---------------------------------------------------------------------------

:: Start with a blank prodos disk
copy ..\disk\template_prodos.dsk hbh.dsk  || exit

ac-windows -as hbh.dsk hbh.system sys < hbh.apple2    || exit


:: Throw on basic
ac-windows -p   hbh.dsk basic.system sys < ..\disk\BASIC.SYSTEM  || exit

:: Copy results out of the build directory
copy hbh.dsk ..\disk || exit

::---------------------------------------------------------------------------
:: Test on emulator
::---------------------------------------------------------------------------

Applewin -no-printscreen-dlg -d1 hbh.dsk

